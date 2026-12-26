namespace YouTubeDLViewer;

public sealed record VideoListRow(
    long Id,
    string Path,
    string Filename,
    string Title,
    string Uploader,
    string Channel,
    string? UploadDate,
    double FileMTime,
    double? Duration,
    long FileSize,
    string? VideoId,
    string? WebpageUrl,
    WatchStatus WatchStatus,
    double WatchPosition,
    bool IsFavorite,
    string? ThumbnailPath,
    double ViewedAt);

public sealed partial class LibraryStore : IDisposable
{
    private readonly IndexDatabase _database;
    private bool _disposed;

    public LibraryStore(string path)
    {
        var database = new IndexDatabase(path);
        try
        {
            Migrate(database);
        }
        catch
        {
            database.Dispose();
            throw;
        }

        _database = database;
    }

    public long UserVersion => _database.QueryInt64("PRAGMA user_version");

    public void Close() => Dispose();

    public int Count() => (int)_database.QueryInt64("SELECT COUNT(*) FROM videos");

    public int RecentCount() => (int)_database.QueryInt64("SELECT COUNT(*) FROM recent_view");

    public IReadOnlyList<VideoListRow> List(
        string matching,
        SearchScope scope,
        WatchFilter watch = WatchFilter.All,
        string? collection = null,
        bool favoritesOnly = false,
        bool recentOnly = false)
    {
        var match = SearchQuery.MatchExpression(matching, scope);
        var conditions = new List<string>();
        if (match != null)
        {
            conditions.Add("videos_fts MATCH ?");
        }

        switch (watch)
        {
            case WatchFilter.Unfinished:
                conditions.Add("COALESCE(w.status, 'unwatched') != 'watched'");
                break;
            case WatchFilter.InProgress:
                conditions.Add("COALESCE(w.status, 'unwatched') = 'inProgress'");
                break;
            case WatchFilter.Watched:
                conditions.Add("COALESCE(w.status, 'unwatched') = 'watched'");
                break;
        }

        if (favoritesOnly)
        {
            conditions.Add("f.video_id IS NOT NULL");
        }

        if (recentOnly)
        {
            conditions.Add("r.video_id IS NOT NULL");
        }

        if (collection != null)
        {
            conditions.Add("v.id IN (SELECT video_id FROM video_tag WHERE tag = ? AND source = 'model')");
        }

        var whereSql = conditions.Count == 0 ? "" : "WHERE " + string.Join(" AND ", conditions);
        const string joins = """
            LEFT JOIN watch w ON w.video_id = v.id
            LEFT JOIN favorite f ON f.video_id = v.id
            LEFT JOIN recent_view r ON r.video_id = v.id
            """;
        var from = match == null
            ? "FROM videos v\n" + joins
            : "FROM videos_fts\nJOIN videos v ON v.id = videos_fts.rowid\n" + joins;
        var order = recentOnly
            ? "ORDER BY r.viewed_at DESC, v.path"
            : match == null
                ? "ORDER BY v.file_mtime DESC, v.path"
                : "ORDER BY bm25(videos_fts), v.path";
        var sql = $"""
            SELECT {ListColumns}
            {from}
            {whereSql}
            {order}
            """;

        var parameters = new List<object?>();
        if (match != null)
        {
            parameters.Add(match);
        }

        if (collection != null)
        {
            parameters.Add(collection);
        }

        var rows = new List<VideoListRow>();
        _database.ReadEach(sql, reader => rows.Add(ReadListRow(reader)), parameters.ToArray());
        return rows;
    }

    /// <summary>Remembers that this video was played. The newest 100 stay.</summary>
    public void RecordView(long videoId, DateTime? at = null)
    {
        _database.Execute(
            """
            INSERT INTO recent_view (video_id, viewed_at)
            VALUES (?, ?)
            ON CONFLICT(video_id) DO UPDATE SET viewed_at = excluded.viewed_at
            """,
            videoId,
            ToUnixSeconds(at ?? DateTime.UtcNow));
        _database.Execute(
            """
            DELETE FROM recent_view
            WHERE video_id NOT IN (
                SELECT video_id FROM recent_view ORDER BY viewed_at DESC LIMIT 100
            )
            """);
    }

    /// <summary>Removes index rows whose files were not seen. Does not touch the files themselves.</summary>
    public int Prune(IEnumerable<string> keepingPaths)
    {
        _database.Execute("DROP TABLE IF EXISTS temp.seen_paths");
        _database.Execute("CREATE TEMP TABLE seen_paths (path TEXT PRIMARY KEY)");
        _database.Transaction(() =>
        {
            foreach (var path in keepingPaths)
            {
                _database.Execute("INSERT OR IGNORE INTO temp.seen_paths(path) VALUES (?)", path);
            }
        });
        var before = Count();
        _database.Execute("DELETE FROM videos WHERE path NOT IN (SELECT path FROM temp.seen_paths)");
        _database.Execute("DELETE FROM watch WHERE video_id NOT IN (SELECT id FROM videos)");
        _database.Execute("DELETE FROM favorite WHERE video_id NOT IN (SELECT id FROM videos)");
        _database.Execute("DELETE FROM recent_view WHERE video_id NOT IN (SELECT id FROM videos)");
        _database.Execute("DELETE FROM video_tag WHERE video_id NOT IN (SELECT id FROM videos)");
        _database.Execute("DELETE FROM tag_fetch WHERE video_id NOT IN (SELECT id FROM videos)");
        _database.Execute("DELETE FROM model_assignment WHERE video_id NOT IN (SELECT id FROM videos)");
        // comment_fetch and video_comment stay. They are keyed by YouTube id, not the file row.
        return before - Count();
    }

    public void Dispose()
    {
        if (_disposed)
        {
            return;
        }

        _disposed = true;
        try
        {
            _database.Execute("PRAGMA wal_checkpoint(TRUNCATE)");
        }
        catch (StoreError)
        {
        }

        _database.Dispose();
    }

    private static void Migrate(IndexDatabase database)
    {
        var version = database.QueryInt64("PRAGMA user_version");
        if (version == 0)
        {
            database.Transaction(() =>
            {
                database.Execute(LibrarySchema.Library);
                database.Execute(LibrarySchema.Watch);
                database.Execute(LibrarySchema.Tag);
                database.Execute(LibrarySchema.Model);
                database.Execute(LibrarySchema.Favorite);
                database.Execute("PRAGMA user_version = 6");
            });
        }
        else if (version == 1)
        {
            database.Transaction(() =>
            {
                database.Execute(LibrarySchema.Watch);
                database.Execute(LibrarySchema.MetadataVersionColumn);
                database.Execute("PRAGMA user_version = 3");
            });
        }
        else if (version == 2)
        {
            database.Transaction(() =>
            {
                database.Execute(LibrarySchema.MetadataVersionColumn);
                database.Execute("PRAGMA user_version = 3");
            });
        }
        else if (version > 6)
        {
            throw new StoreError("This index was written by a newer version of the app.");
        }

        if (database.QueryInt64("PRAGMA user_version") == 3)
        {
            database.Transaction(() =>
            {
                database.Execute(LibrarySchema.Tag);
                database.Execute("PRAGMA user_version = 4");
            });
        }

        if (database.QueryInt64("PRAGMA user_version") == 4)
        {
            database.Transaction(() =>
            {
                database.Execute(LibrarySchema.Model);
                database.Execute("PRAGMA user_version = 5");
            });
        }

        if (database.QueryInt64("PRAGMA user_version") == 5)
        {
            database.Transaction(() =>
            {
                database.Execute(LibrarySchema.Favorite);
                database.Execute("PRAGMA user_version = 6");
            });
        }

        database.Execute(LibrarySchema.Recent);
        database.Execute(LibrarySchema.Comments);
    }

    /// <summary>One small read used to decide whether the startup snapshot is still the whole list.</summary>
    public IndexRevision IndexRevision()
    {
        IndexRevision? revision = null;
        _database.ReadEach(
            """
            SELECT
                (SELECT COUNT(*) FROM videos),
                (SELECT COUNT(*) FROM favorite),
                (SELECT COUNT(*) FROM recent_view),
                (SELECT COALESCE(MAX(indexed_at), 0) FROM videos),
                (SELECT COALESCE(MAX(updated_at), 0) FROM watch),
                (SELECT COALESCE(MAX(updated_at), 0) FROM favorite),
                (SELECT COALESCE(MAX(viewed_at), 0) FROM recent_view),
                (SELECT COALESCE(MAX(assigned_at), 0) FROM model_assignment),
                (SELECT COALESCE(MAX(fetched_at), 0) FROM tag_fetch),
                (SELECT COALESCE(MAX(fetched_at), 0) FROM comment_fetch),
                (SELECT COUNT(*) FROM video_comment)
            """,
            reader => revision = new IndexRevision(
                VideoCount: reader.IsDBNull(0) ? 0 : (int)reader.GetInt64(0),
                FavoriteCount: reader.IsDBNull(1) ? 0 : (int)reader.GetInt64(1),
                RecentCount: reader.IsDBNull(2) ? 0 : (int)reader.GetInt64(2),
                NewestIndexedAt: reader.IsDBNull(3) ? 0 : reader.GetDouble(3),
                NewestWatchUpdate: reader.IsDBNull(4) ? 0 : reader.GetDouble(4),
                NewestFavoriteUpdate: reader.IsDBNull(5) ? 0 : reader.GetDouble(5),
                NewestRecentView: reader.IsDBNull(6) ? 0 : reader.GetDouble(6),
                NewestAssignment: reader.IsDBNull(7) ? 0 : reader.GetDouble(7),
                NewestTagFetch: reader.IsDBNull(8) ? 0 : reader.GetDouble(8),
                NewestCommentFetch: reader.IsDBNull(9) ? 0 : reader.GetDouble(9),
                CommentCount: reader.IsDBNull(10) ? 0 : (int)reader.GetInt64(10)));
        return revision ?? new IndexRevision(0, 0, 0, 0, 0, 0, 0, 0, 0);
    }

    /// <summary>Null when this YouTube id has never been fetched. The id is trimmed. An empty id returns null.</summary>
    public IReadOnlyList<SavedComment>? Comments(string youtubeId)
    {
        var id = youtubeId.Trim();
        if (id.Length == 0)
        {
            return null;
        }

        var fetched = false;
        _database.ReadEach(
            "SELECT 1 FROM comment_fetch WHERE youtube_id = ? LIMIT 1",
            _ => fetched = true,
            id);
        if (!fetched)
        {
            return null;
        }

        var comments = new List<SavedComment>();
        _database.ReadEach(
            """
            SELECT comment_id, author, text, like_count, published_at
            FROM video_comment
            WHERE youtube_id = ?
            ORDER BY position
            """,
            reader => comments.Add(new SavedComment(
                Id: reader.IsDBNull(0) ? "" : reader.GetString(0),
                Author: reader.IsDBNull(1) ? "" : reader.GetString(1),
                Text: reader.IsDBNull(2) ? "" : reader.GetString(2),
                LikeCount: reader.IsDBNull(3) ? 0 : (int)reader.GetInt64(3),
                PublishedAt: reader.IsDBNull(4) ? null : reader.GetDouble(4))),
            id);
        return comments;
    }

    /// <summary>Fetches whose video file is gone and that actually saved comment text.</summary>
    public IReadOnlyList<CommentArchiveEntry> ArchivedComments()
    {
        var entries = new List<CommentArchiveEntry>();
        _database.ReadEach(
            """
            SELECT c.youtube_id, c.title, c.channel, c.webpage_url, c.comment_count
            FROM comment_fetch c
            WHERE c.comment_count > 0
              AND c.youtube_id NOT IN (
                SELECT trim(video_id) FROM videos
                WHERE trim(COALESCE(video_id, '')) != ''
              )
            ORDER BY c.title COLLATE NOCASE
            """,
            reader => entries.Add(new CommentArchiveEntry(
                Id: reader.IsDBNull(0) ? "" : reader.GetString(0),
                Title: reader.IsDBNull(1) ? "" : reader.GetString(1),
                Channel: reader.IsDBNull(2) ? "" : reader.GetString(2),
                WebpageUrl: reader.IsDBNull(3) ? "" : reader.GetString(3),
                CommentCount: reader.IsDBNull(4) ? 0 : (int)reader.GetInt64(4))));
        return entries;
    }

    private const string ListColumns = """
        v.id, v.path, v.filename, v.title, v.uploader, v.channel, v.upload_date,
        v.file_mtime, v.duration, v.file_size, v.video_id, v.webpage_url,
        COALESCE(w.status, 'unwatched'), COALESCE(w.position, 0),
        CASE WHEN f.video_id IS NULL THEN 0 ELSE 1 END, v.thumbnail_path, r.viewed_at
        """;

    private static VideoListRow ReadListRow(Microsoft.Data.Sqlite.SqliteDataReader reader)
    {
        return new VideoListRow(
            Id: reader.IsDBNull(0) ? 0 : reader.GetInt64(0),
            Path: reader.IsDBNull(1) ? "" : reader.GetString(1),
            Filename: reader.IsDBNull(2) ? "" : reader.GetString(2),
            Title: reader.IsDBNull(3) ? "" : reader.GetString(3),
            Uploader: reader.IsDBNull(4) ? "" : reader.GetString(4),
            Channel: reader.IsDBNull(5) ? "" : reader.GetString(5),
            UploadDate: reader.IsDBNull(6) ? null : reader.GetString(6),
            FileMTime: reader.IsDBNull(7) ? 0 : reader.GetDouble(7),
            Duration: reader.IsDBNull(8) ? null : reader.GetDouble(8),
            FileSize: reader.IsDBNull(9) ? 0 : reader.GetInt64(9),
            VideoId: reader.IsDBNull(10) ? null : reader.GetString(10),
            WebpageUrl: reader.IsDBNull(11) ? null : reader.GetString(11),
            WatchStatus: WatchProgress.ParseStatus(reader.IsDBNull(12) ? null : reader.GetString(12)),
            WatchPosition: reader.IsDBNull(13) ? 0 : reader.GetDouble(13),
            IsFavorite: !reader.IsDBNull(14) && reader.GetInt64(14) != 0,
            ThumbnailPath: reader.IsDBNull(15) ? null : reader.GetString(15),
            ViewedAt: reader.IsDBNull(16) ? 0 : reader.GetDouble(16));
    }

    private static double ToUnixSeconds(DateTime at)
    {
        var utc = at.Kind switch
        {
            DateTimeKind.Local => at.ToUniversalTime(),
            DateTimeKind.Utc => at,
            _ => DateTime.SpecifyKind(at, DateTimeKind.Utc),
        };
        return (utc - DateTime.UnixEpoch).TotalSeconds;
    }
}
