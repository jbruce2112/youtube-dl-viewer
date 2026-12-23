using Microsoft.Data.Sqlite;

namespace YouTubeDLViewer;

public sealed partial class LibraryStore
{
    public VideoDetail? Detail(long id)
    {
        DetailParts? parts = null;
        _database.ReadEach(
            """
            SELECT videos.id, videos.path, videos.filename, videos.relative_directory, videos.title,
                   videos.ext, videos.file_size, videos.file_mtime, videos.duration, videos.uploader,
                   videos.channel, videos.upload_date, videos.description, videos.video_id,
                   videos.webpage_url, videos.extractor, videos.tags, videos.playlist, videos.view_count,
                   videos.thumbnail_path, videos.has_info_json,
                   COALESCE(w.status, 'unwatched'), COALESCE(w.position, 0),
                   CASE WHEN f.video_id IS NULL THEN 0 ELSE 1 END
            FROM videos
            LEFT JOIN watch w ON w.video_id = videos.id
            LEFT JOIN favorite f ON f.video_id = videos.id
            WHERE videos.id = ?
            """,
            reader => parts = ReadDetail(reader, id),
            id);
        if (parts == null)
        {
            return null;
        }

        var storedTags = parts.StoredTags
            .Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        return new VideoDetail
        {
            Id = parts.Id,
            Path = parts.Path,
            Filename = parts.Filename,
            RelativeDirectory = parts.RelativeDirectory,
            Title = parts.Title,
            Ext = parts.Ext,
            FileSize = parts.FileSize,
            FileModified = FromUnixSeconds(parts.FileMTime),
            Duration = parts.Duration,
            Uploader = parts.Uploader,
            Channel = parts.Channel,
            UploadDate = parts.UploadDate,
            VideoDescription = parts.VideoDescription,
            VideoId = parts.VideoId,
            WebpageUrl = parts.WebpageUrl,
            Extractor = parts.Extractor,
            Tags = MergeTags(storedTags, DisplayTags(parts.Id)),
            Subjects = ModelSubjects(parts.Id),
            Playlist = parts.Playlist,
            ViewCount = parts.ViewCount,
            ThumbnailPath = parts.ThumbnailPath,
            HasInfoJson = parts.HasInfoJson,
            WatchStatus = parts.WatchStatus,
            WatchPosition = parts.WatchPosition,
            IsFavorite = parts.IsFavorite,
        };
    }

    public void SetWatch(long videoId, WatchProgress progress)
    {
        _database.Execute(
            """
            INSERT INTO watch (video_id, status, position, updated_at)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(video_id) DO UPDATE SET
                status = excluded.status,
                position = excluded.position,
                updated_at = excluded.updated_at
            """,
            videoId,
            progress.StatusToken,
            progress.Position,
            progress.UpdatedAt is DateTime at ? ToUnixSeconds(at) : null);
    }

    /// <summary>Stores progress for a library path. Returns false when that file is not in the index.</summary>
    public bool SetWatch(string path, WatchProgress progress)
    {
        var videoId = VideoId(LibraryPath.Normalize(path));
        if (videoId == null)
        {
            return false;
        }

        SetWatch(videoId.Value, progress);
        return true;
    }

    public void SetFavorite(long videoId, bool isFavorite)
    {
        if (isFavorite)
        {
            _database.Execute(
                """
                INSERT INTO favorite (video_id, updated_at)
                VALUES (?, ?)
                ON CONFLICT(video_id) DO UPDATE SET updated_at = excluded.updated_at
                """,
                videoId,
                ToUnixSeconds(DateTime.UtcNow));
        }
        else
        {
            _database.Execute("DELETE FROM favorite WHERE video_id = ?", videoId);
        }
    }

    /// <summary>Stores a favorite for a library path. Returns false when that file is not in the index.</summary>
    public bool SetFavorite(string path, bool isFavorite)
    {
        var videoId = VideoId(LibraryPath.Normalize(path));
        if (videoId == null)
        {
            return false;
        }

        SetFavorite(videoId.Value, isFavorite);
        return true;
    }

    public long? VideoId(string path)
    {
        long? id = null;
        var found = false;
        _database.ReadEach(
            "SELECT id FROM videos WHERE path = ?",
            reader =>
            {
                found = true;
                id = reader.IsDBNull(0) ? null : reader.GetInt64(0);
            },
            LibraryPath.Normalize(path));
        return found ? id : null;
    }

    public int FavoriteCount() => (int)_database.QueryInt64("SELECT COUNT(*) FROM favorite");

    public ScanInfo ScanInfo()
    {
        string? root = null;
        double? finished = null;
        var found = false;
        _database.ReadEach(
            "SELECT root_path, finished_at FROM scan_state WHERE id = 1",
            reader =>
            {
                found = true;
                root = reader.IsDBNull(0) ? null : reader.GetString(0);
                finished = reader.IsDBNull(1) ? null : reader.GetDouble(1);
            });
        if (!found)
        {
            return new ScanInfo(null, null);
        }

        return new ScanInfo(root, finished is double at ? FromUnixSeconds(at) : null);
    }

    internal Dictionary<string, FileFingerprint> Fingerprints()
    {
        var result = new Dictionary<string, FileFingerprint>(StringComparer.Ordinal);
        _database.ReadEach(
            "SELECT path, file_size, file_mtime, info_mtime, info_size, metadata_version FROM videos",
            reader =>
            {
                if (reader.IsDBNull(0))
                {
                    return;
                }

                result[reader.GetString(0)] = new FileFingerprint(
                    reader.IsDBNull(1) ? 0 : reader.GetInt64(1),
                    reader.IsDBNull(2) ? 0 : reader.GetDouble(2),
                    reader.IsDBNull(3) ? 0 : reader.GetDouble(3),
                    reader.IsDBNull(4) ? 0 : reader.GetInt64(4),
                    reader.IsDBNull(5) ? 0 : (int)reader.GetInt64(5));
            });
        return result;
    }

    internal void UpdateRoot(string path)
    {
        _database.Execute("UPDATE scan_state SET root_path = ? WHERE id = 1", path);
    }

    internal void MarkFinished(string root, DateTime at)
    {
        _database.Execute(
            "UPDATE scan_state SET root_path = ?, finished_at = ? WHERE id = 1",
            root,
            ToUnixSeconds(at));
    }

    internal void Upsert(IReadOnlyList<IndexedFile> files)
    {
        if (files.Count == 0)
        {
            return;
        }

        const string sql = """
            INSERT INTO videos (
                path, filename, relative_directory, title, ext,
                file_size, file_mtime, info_mtime, info_size,
                duration, uploader, channel, upload_date, description,
                video_id, webpage_url, extractor, tags, playlist,
                view_count, thumbnail_path, has_info_json, metadata_version, indexed_at
            ) VALUES (
                ?, ?, ?, ?, ?,
                ?, ?, ?, ?,
                ?, ?, ?, ?, ?,
                ?, ?, ?, ?, ?,
                ?, ?, ?, ?, ?
            )
            ON CONFLICT(path) DO UPDATE SET
                filename = excluded.filename,
                relative_directory = excluded.relative_directory,
                title = excluded.title,
                ext = excluded.ext,
                file_size = excluded.file_size,
                file_mtime = excluded.file_mtime,
                info_mtime = excluded.info_mtime,
                info_size = excluded.info_size,
                duration = excluded.duration,
                uploader = excluded.uploader,
                channel = excluded.channel,
                upload_date = excluded.upload_date,
                description = excluded.description,
                video_id = excluded.video_id,
                webpage_url = excluded.webpage_url,
                extractor = excluded.extractor,
                tags = excluded.tags,
                playlist = excluded.playlist,
                view_count = excluded.view_count,
                thumbnail_path = excluded.thumbnail_path,
                has_info_json = excluded.has_info_json,
                metadata_version = excluded.metadata_version,
                indexed_at = excluded.indexed_at
            """;
        var now = ToUnixSeconds(DateTime.UtcNow);
        _database.Transaction(() =>
        {
            foreach (var file in files)
            {
                _database.Execute(
                    sql,
                    file.Path,
                    file.Filename,
                    file.RelativeDirectory,
                    file.Title,
                    file.Ext,
                    file.FileSize,
                    file.FileMTime,
                    file.InfoMTime,
                    file.InfoSize,
                    file.Duration,
                    file.Uploader,
                    file.Channel,
                    file.UploadDate,
                    file.VideoDescription,
                    file.VideoId,
                    file.WebpageUrl,
                    file.Extractor,
                    string.Join('\n', file.Tags),
                    file.Playlist,
                    file.ViewCount,
                    file.ThumbnailPath,
                    file.HasInfoJson ? 1L : 0L,
                    (long)file.MetadataVersion,
                    now);
            }
        });
    }

    /// <summary>Rebuilds title, description, and sidecar tags. Model subjects and tag_fetch rows stay.</summary>
    public void RefreshLocalTags()
    {
        var rows = new List<(long Id, string Title, string Description, string Tags)>();
        _database.Transaction(() =>
        {
            _database.Execute("DELETE FROM video_tag WHERE source IN ('derived', 'indexed')");
            _database.ReadEach(
                "SELECT id, title, description, tags FROM videos",
                reader => rows.Add((
                    reader.IsDBNull(0) ? 0 : reader.GetInt64(0),
                    reader.IsDBNull(1) ? "" : reader.GetString(1),
                    reader.IsDBNull(2) ? "" : reader.GetString(2),
                    reader.IsDBNull(3) ? "" : reader.GetString(3))));
            foreach (var row in rows)
            {
                foreach (var tag in TopicTags.Derived(row.Title, row.Description))
                {
                    InsertTag(row.Id, tag, "derived");
                }

                foreach (var tag in TopicTags.StoredTags(row.Tags))
                {
                    InsertTag(row.Id, tag, "indexed");
                }
            }
        });
    }

    public IReadOnlyList<VideoCollection> Collections(int minimumSize = TopicTags.MinimumCollectionSize)
    {
        var total = Count();
        var maximum = Math.Max(minimumSize, (int)Math.Floor(total * TopicTags.MaximumFraction));
        var rows = new List<VideoCollection>();
        _database.ReadEach(
            """
            SELECT tag, MIN(display), COUNT(DISTINCT video_id)
            FROM video_tag
            GROUP BY tag
            HAVING COUNT(DISTINCT video_id) >= ? AND COUNT(DISTINCT video_id) <= ?
            ORDER BY COUNT(DISTINCT video_id) DESC, MIN(display)
            LIMIT 800
            """,
            reader => rows.Add(new VideoCollection(
                reader.IsDBNull(0) ? "" : reader.GetString(0),
                reader.IsDBNull(1) ? "" : reader.GetString(1),
                reader.IsDBNull(2) ? 0 : (int)reader.GetInt64(2))),
            minimumSize,
            maximum);
        return WithoutCoveredWords(rows).Take(300).ToList();
    }

    /// <summary>Videos with no sidecar tags and no completed fetch. A transient failure stays in this queue.</summary>
    public IReadOnlyList<TagFetchTarget> TagFetchQueue()
    {
        var targets = new List<TagFetchTarget>();
        _database.ReadEach(
            """
            SELECT v.id, COALESCE(v.video_id, ''), COALESCE(v.webpage_url, '')
            FROM videos v
            WHERE trim(COALESCE(v.tags, '')) = ''
              AND NOT EXISTS (SELECT 1 FROM tag_fetch f WHERE f.video_id = v.id)
              AND (
                trim(COALESCE(v.webpage_url, '')) != ''
                OR trim(COALESCE(v.video_id, '')) != ''
              )
            ORDER BY v.id
            """,
            reader => targets.Add(new TagFetchTarget(
                reader.IsDBNull(0) ? 0 : reader.GetInt64(0),
                reader.IsDBNull(1) ? "" : reader.GetString(1),
                reader.IsDBNull(2) ? "" : reader.GetString(2))));
        return targets;
    }

    public void SaveFetchedTags(long videoId, IReadOnlyList<string> tags)
    {
        var seen = new HashSet<string>(StringComparer.Ordinal);
        var normalized = new List<TopicTag>();
        foreach (var raw in tags)
        {
            var tag = TopicTags.Normalize(raw);
            if (tag == null || !seen.Add(tag.Key))
            {
                continue;
            }

            normalized.Add(tag);
        }

        _database.Transaction(() =>
        {
            _database.Execute("DELETE FROM video_tag WHERE video_id = ? AND source = 'youtube'", videoId);
            foreach (var tag in normalized)
            {
                InsertTag(videoId, tag, "youtube");
            }

            _database.Execute(
                "INSERT OR REPLACE INTO tag_fetch (video_id, fetched_at, tag_count) VALUES (?, ?, ?)",
                videoId,
                ToUnixSeconds(DateTime.UtcNow),
                (long)normalized.Count);
        });
    }

    /// <summary>
    /// Videos whose YouTube tags are already known, and whose title or tags have not been grouped yet.
    /// A video still waiting on yt-dlp stays out, so it is sent once with its tags rather than twice.
    /// </summary>
    public IReadOnlyList<SubjectCandidate> SubjectQueue(int limit)
    {
        if (limit <= 0)
        {
            return [];
        }

        var pending = new List<(long Id, string Title, string Stored)>();
        _database.ReadEach(
            """
            SELECT v.id, v.title, COALESCE(a.fingerprint, '')
            FROM videos v
            LEFT JOIN model_assignment a ON a.video_id = v.id
            WHERE EXISTS (SELECT 1 FROM tag_fetch f WHERE f.video_id = v.id)
               OR length(trim(COALESCE(v.tags, ''))) > 0
               OR (
                    length(trim(COALESCE(v.webpage_url, ''))) = 0
                    AND length(trim(COALESCE(v.video_id, ''))) = 0
                  )
            ORDER BY v.id
            """,
            reader => pending.Add((
                reader.IsDBNull(0) ? 0 : reader.GetInt64(0),
                reader.IsDBNull(1) ? "" : reader.GetString(1),
                reader.IsDBNull(2) ? "" : reader.GetString(2))));
        var tags = TagsByVideo();
        var queue = new List<SubjectCandidate>();
        foreach (var row in pending)
        {
            var names = tags.TryGetValue(row.Id, out var stored) ? stored : [];
            var fingerprint = SubjectGrouping.Fingerprint(row.Title, names);
            if (fingerprint == row.Stored)
            {
                continue;
            }

            queue.Add(new SubjectCandidate(row.Id, row.Title, names, fingerprint));
            if (queue.Count == limit)
            {
                break;
            }
        }

        return queue;
    }

    public IReadOnlyList<string> KnownSubjectNames(int limit)
    {
        if (limit <= 0)
        {
            return [];
        }

        var names = new List<string>();
        _database.ReadEach(
            """
            SELECT MIN(display)
            FROM video_tag
            WHERE source = 'model'
            GROUP BY tag
            ORDER BY COUNT(DISTINCT video_id) DESC, MIN(display)
            LIMIT ?
            """,
            reader =>
            {
                if (!reader.IsDBNull(0) && reader.GetString(0) is string name && name.Length > 0)
                {
                    names.Add(name);
                }
            },
            limit);
        return names;
    }

    public void SaveSubjectAssignments(IReadOnlyList<SubjectAssignment> assignments, IReadOnlyList<SubjectCandidate> candidates)
    {
        var byId = new Dictionary<long, SubjectCandidate>();
        foreach (var candidate in candidates)
        {
            byId.TryAdd(candidate.Id, candidate);
        }

        var now = ToUnixSeconds(DateTime.UtcNow);
        _database.Transaction(() =>
        {
            foreach (var assignment in assignments)
            {
                if (!byId.TryGetValue(assignment.Id, out var candidate))
                {
                    continue;
                }

                _database.Execute("DELETE FROM video_tag WHERE video_id = ? AND source = 'model'", assignment.Id);
                var seen = new HashSet<string>(StringComparer.Ordinal);
                var saved = 0;
                foreach (var raw in assignment.Subjects)
                {
                    if (saved >= 3)
                    {
                        break;
                    }

                    var tag = SubjectGrouping.Subject(raw);
                    if (tag == null || !seen.Add(tag.Key))
                    {
                        continue;
                    }

                    InsertTag(assignment.Id, tag, "model");
                    saved++;
                }

                _database.Execute(
                    "INSERT OR REPLACE INTO model_assignment (video_id, fingerprint, assigned_at) VALUES (?, ?, ?)",
                    assignment.Id,
                    candidate.Fingerprint,
                    now);
            }
        });
    }

    public IReadOnlyList<VideoCollection> SubjectCollections(int minimumSize = TopicTags.MinimumCollectionSize)
    {
        var total = Count();
        var maximum = Math.Max(minimumSize, (int)Math.Floor(total * TopicTags.MaximumFraction));
        var rows = new List<VideoCollection>();
        _database.ReadEach(
            """
            SELECT tag, MIN(display), COUNT(DISTINCT video_id)
            FROM video_tag
            WHERE source = 'model'
            GROUP BY tag
            HAVING COUNT(DISTINCT video_id) >= ? AND COUNT(DISTINCT video_id) <= ?
            ORDER BY COUNT(DISTINCT video_id) DESC, MIN(display)
            LIMIT 300
            """,
            reader => rows.Add(new VideoCollection(
                reader.IsDBNull(0) ? "" : reader.GetString(0),
                reader.IsDBNull(1) ? "" : reader.GetString(1),
                reader.IsDBNull(2) ? 0 : (int)reader.GetInt64(2))),
            minimumSize,
            maximum);
        return rows;
    }

    public SubjectProgress SubjectProgress() => new(
        (int)_database.QueryInt64("SELECT COUNT(*) FROM model_assignment"),
        (int)_database.QueryInt64("SELECT COUNT(*) FROM videos"));

    /// <summary>"Pumpkins" is not its own collection when "Smashing Pumpkins" already covers those videos.</summary>
    private static List<VideoCollection> WithoutCoveredWords(IReadOnlyList<VideoCollection> rows)
    {
        var phrases = rows.Where(row => row.Tag.Contains(' ', StringComparison.Ordinal)).ToList();
        var kept = new List<VideoCollection>();
        foreach (var row in rows)
        {
            var words = row.Tag.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            if (words.Length != 1)
            {
                kept.Add(row);
                continue;
            }

            var word = words[0];
            var covered = phrases.Any(phrase =>
                phrase.Tag.Split(' ', StringSplitOptions.RemoveEmptyEntries).Contains(word, StringComparer.Ordinal)
                && (long)phrase.Count * 10 >= (long)row.Count * 7);
            if (!covered)
            {
                kept.Add(row);
            }
        }

        return kept;
    }

    private Dictionary<long, List<string>> TagsByVideo()
    {
        var tags = new Dictionary<long, List<string>>();
        _database.ReadEach(
            """
            SELECT video_id, display FROM video_tag
            WHERE source IN ('indexed', 'youtube')
            ORDER BY video_id, rowid
            """,
            reader =>
            {
                var id = reader.IsDBNull(0) ? 0 : reader.GetInt64(0);
                var name = reader.IsDBNull(1) ? "" : reader.GetString(1);
                if (name.Length == 0)
                {
                    return;
                }

                if (!tags.TryGetValue(id, out var list))
                {
                    list = [];
                    tags[id] = list;
                }

                list.Add(name);
            });
        return tags;
    }

    private List<DetailSubject> ModelSubjects(long videoId)
    {
        var subjects = new List<DetailSubject>();
        _database.ReadEach(
            """
            SELECT tag, MIN(display) FROM video_tag
            WHERE video_id = ? AND source = 'model'
            GROUP BY tag
            ORDER BY MIN(display)
            """,
            reader =>
            {
                if (reader.IsDBNull(0))
                {
                    return;
                }

                var tag = reader.GetString(0);
                if (tag.Length == 0)
                {
                    return;
                }

                var name = reader.IsDBNull(1) ? "" : reader.GetString(1);
                subjects.Add(new DetailSubject(tag, name.Length == 0 ? tag : name));
            },
            videoId);
        return subjects;
    }

    private List<string> DisplayTags(long videoId)
    {
        var names = new List<string>();
        _database.ReadEach(
            """
            SELECT MIN(display) FROM video_tag
            WHERE video_id = ? AND source IN ('indexed', 'youtube')
            GROUP BY tag
            ORDER BY MIN(display)
            """,
            reader =>
            {
                if (!reader.IsDBNull(0) && reader.GetString(0) is string name && name.Length > 0)
                {
                    names.Add(name);
                }
            },
            videoId);
        return names;
    }

    private static List<string> MergeTags(IReadOnlyList<string> stored, IReadOnlyList<string> extra)
    {
        var merged = new List<string>(stored);
        var seen = new HashSet<string>(stored.Select(name => name.ToLowerInvariant()), StringComparer.Ordinal);
        foreach (var name in extra)
        {
            if (seen.Add(name.ToLowerInvariant()))
            {
                merged.Add(name);
            }
        }

        return merged;
    }

    private void InsertTag(long videoId, TopicTag tag, string source)
    {
        _database.Execute(
            "INSERT OR IGNORE INTO video_tag (video_id, tag, display, source) VALUES (?, ?, ?, ?)",
            videoId,
            tag.Key,
            tag.Name,
            source);
    }

    private static DetailParts ReadDetail(SqliteDataReader reader, long id)
    {
        return new DetailParts(
            reader.IsDBNull(0) ? id : reader.GetInt64(0),
            reader.IsDBNull(1) ? "" : reader.GetString(1),
            reader.IsDBNull(2) ? "" : reader.GetString(2),
            reader.IsDBNull(3) ? "" : reader.GetString(3),
            reader.IsDBNull(4) ? "" : reader.GetString(4),
            reader.IsDBNull(5) ? "" : reader.GetString(5),
            reader.IsDBNull(6) ? 0 : reader.GetInt64(6),
            reader.IsDBNull(7) ? 0 : reader.GetDouble(7),
            reader.IsDBNull(8) ? null : reader.GetDouble(8),
            reader.IsDBNull(9) ? "" : reader.GetString(9),
            reader.IsDBNull(10) ? "" : reader.GetString(10),
            reader.IsDBNull(11) ? null : reader.GetString(11),
            reader.IsDBNull(12) ? "" : reader.GetString(12),
            reader.IsDBNull(13) ? null : reader.GetString(13),
            reader.IsDBNull(14) ? null : reader.GetString(14),
            reader.IsDBNull(15) ? null : reader.GetString(15),
            reader.IsDBNull(16) ? "" : reader.GetString(16),
            reader.IsDBNull(17) ? "" : reader.GetString(17),
            reader.IsDBNull(18) ? null : reader.GetInt64(18),
            reader.IsDBNull(19) ? null : reader.GetString(19),
            !reader.IsDBNull(20) && reader.GetInt64(20) != 0,
            WatchProgress.ParseStatus(reader.IsDBNull(21) ? null : reader.GetString(21)),
            reader.IsDBNull(22) ? 0 : reader.GetDouble(22),
            !reader.IsDBNull(23) && reader.GetInt64(23) != 0);
    }

    private sealed record DetailParts(
        long Id,
        string Path,
        string Filename,
        string RelativeDirectory,
        string Title,
        string Ext,
        long FileSize,
        double FileMTime,
        double? Duration,
        string Uploader,
        string Channel,
        string? UploadDate,
        string VideoDescription,
        string? VideoId,
        string? WebpageUrl,
        string? Extractor,
        string StoredTags,
        string Playlist,
        long? ViewCount,
        string? ThumbnailPath,
        bool HasInfoJson,
        WatchStatus WatchStatus,
        double WatchPosition,
        bool IsFavorite);

    private static DateTime FromUnixSeconds(double seconds) => DateTime.UnixEpoch.AddSeconds(seconds);
}
