namespace YouTubeDLViewer;

/// <summary>
/// Schema written by the Mac app. <c>user_version</c> stays at 6.
/// <c>recent_view</c>, <c>comment_fetch</c>, and <c>video_comment</c> are extra tables.
/// They are created on every open, including a database that is already version 6.
/// </summary>
internal static class LibrarySchema
{
    internal const string Tag = """
    CREATE TABLE IF NOT EXISTS video_tag (
        video_id INTEGER NOT NULL,
        tag TEXT NOT NULL,
        display TEXT NOT NULL,
        source TEXT NOT NULL,
        PRIMARY KEY (video_id, tag, source)
    );
    CREATE INDEX IF NOT EXISTS idx_video_tag_tag ON video_tag(tag);

    CREATE TABLE IF NOT EXISTS tag_fetch (
        video_id INTEGER PRIMARY KEY,
        fetched_at REAL NOT NULL,
        tag_count INTEGER NOT NULL DEFAULT 0
    );
    """;

    internal const string Model = """
    CREATE TABLE IF NOT EXISTS model_assignment (
        video_id INTEGER PRIMARY KEY,
        fingerprint TEXT NOT NULL,
        assigned_at REAL NOT NULL
    );
    """;

    internal const string MetadataVersionColumn = """
    ALTER TABLE videos ADD COLUMN metadata_version INTEGER NOT NULL DEFAULT 0;
    """;

    internal const string Favorite = """
    CREATE TABLE IF NOT EXISTS favorite (
        video_id INTEGER PRIMARY KEY,
        updated_at REAL
    );
    """;

    internal const string Recent = """
    CREATE TABLE IF NOT EXISTS recent_view (
        video_id INTEGER PRIMARY KEY,
        viewed_at REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_recent_view_at ON recent_view(viewed_at);
    """;

    /// <summary>Comments are keyed by YouTube id, so a rescan can drop the file row and leave the text.</summary>
    internal const string Comments = """
    CREATE TABLE IF NOT EXISTS comment_fetch (
        youtube_id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        channel TEXT NOT NULL,
        webpage_url TEXT NOT NULL,
        fetched_at REAL NOT NULL,
        comment_count INTEGER NOT NULL
    );

    CREATE TABLE IF NOT EXISTS video_comment (
        youtube_id TEXT NOT NULL,
        comment_id TEXT NOT NULL,
        author TEXT NOT NULL,
        text TEXT NOT NULL,
        like_count INTEGER NOT NULL,
        published_at REAL,
        position INTEGER NOT NULL,
        PRIMARY KEY (youtube_id, comment_id)
    );
    CREATE INDEX IF NOT EXISTS idx_video_comment_order ON video_comment(youtube_id, position);
    """;

    internal const string Watch = """
    CREATE TABLE IF NOT EXISTS watch (
        video_id INTEGER PRIMARY KEY,
        status TEXT NOT NULL DEFAULT 'unwatched',
        position REAL NOT NULL DEFAULT 0,
        updated_at REAL
    );
    """;

    internal const string Library = """
    CREATE TABLE videos (
        id INTEGER PRIMARY KEY,
        path TEXT NOT NULL UNIQUE,
        filename TEXT NOT NULL,
        relative_directory TEXT NOT NULL DEFAULT '',
        title TEXT NOT NULL,
        ext TEXT NOT NULL DEFAULT '',
        file_size INTEGER NOT NULL DEFAULT 0,
        file_mtime REAL NOT NULL DEFAULT 0,
        info_mtime REAL NOT NULL DEFAULT 0,
        info_size INTEGER NOT NULL DEFAULT 0,
        duration REAL,
        uploader TEXT NOT NULL DEFAULT '',
        channel TEXT NOT NULL DEFAULT '',
        upload_date TEXT,
        description TEXT NOT NULL DEFAULT '',
        video_id TEXT,
        webpage_url TEXT,
        extractor TEXT,
        tags TEXT NOT NULL DEFAULT '',
        playlist TEXT NOT NULL DEFAULT '',
        view_count INTEGER,
        thumbnail_path TEXT,
        has_info_json INTEGER NOT NULL DEFAULT 0,
        metadata_version INTEGER NOT NULL DEFAULT 0,
        indexed_at REAL NOT NULL
    );

    CREATE INDEX idx_videos_mtime ON videos(file_mtime);

    CREATE VIRTUAL TABLE videos_fts USING fts5(
        filename,
        title,
        uploader,
        channel,
        description,
        tags,
        video_id,
        playlist,
        upload_date,
        content='videos',
        content_rowid='id',
        tokenize = 'unicode61 remove_diacritics 2'
    );

    CREATE TRIGGER videos_ai AFTER INSERT ON videos BEGIN
        INSERT INTO videos_fts(
            rowid, filename, title, uploader, channel, description, tags, video_id, playlist, upload_date
        ) VALUES (
            new.id,
            COALESCE(new.filename, ''),
            COALESCE(new.title, ''),
            COALESCE(new.uploader, ''),
            COALESCE(new.channel, ''),
            COALESCE(new.description, ''),
            COALESCE(new.tags, ''),
            COALESCE(new.video_id, ''),
            COALESCE(new.playlist, ''),
            COALESCE(new.upload_date, '')
        );
    END;

    CREATE TRIGGER videos_ad AFTER DELETE ON videos BEGIN
        INSERT INTO videos_fts(
            videos_fts, rowid, filename, title, uploader, channel, description, tags, video_id, playlist, upload_date
        ) VALUES (
            'delete',
            old.id,
            COALESCE(old.filename, ''),
            COALESCE(old.title, ''),
            COALESCE(old.uploader, ''),
            COALESCE(old.channel, ''),
            COALESCE(old.description, ''),
            COALESCE(old.tags, ''),
            COALESCE(old.video_id, ''),
            COALESCE(old.playlist, ''),
            COALESCE(old.upload_date, '')
        );
    END;

    CREATE TRIGGER videos_au AFTER UPDATE ON videos BEGIN
        INSERT INTO videos_fts(
            videos_fts, rowid, filename, title, uploader, channel, description, tags, video_id, playlist, upload_date
        ) VALUES (
            'delete',
            old.id,
            COALESCE(old.filename, ''),
            COALESCE(old.title, ''),
            COALESCE(old.uploader, ''),
            COALESCE(old.channel, ''),
            COALESCE(old.description, ''),
            COALESCE(old.tags, ''),
            COALESCE(old.video_id, ''),
            COALESCE(old.playlist, ''),
            COALESCE(old.upload_date, '')
        );
        INSERT INTO videos_fts(
            rowid, filename, title, uploader, channel, description, tags, video_id, playlist, upload_date
        ) VALUES (
            new.id,
            COALESCE(new.filename, ''),
            COALESCE(new.title, ''),
            COALESCE(new.uploader, ''),
            COALESCE(new.channel, ''),
            COALESCE(new.description, ''),
            COALESCE(new.tags, ''),
            COALESCE(new.video_id, ''),
            COALESCE(new.playlist, ''),
            COALESCE(new.upload_date, '')
        );
    END;

    CREATE TABLE scan_state (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        root_path TEXT,
        finished_at REAL
    );
    INSERT INTO scan_state (id, root_path, finished_at) VALUES (1, NULL, NULL);
    """;
}
