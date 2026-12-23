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
