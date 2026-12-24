using YouTubeDLViewer;

namespace YouTubeDLViewer.Tests;

public class AppDataStoreTests
{
    [Fact]
    public void DatabasePathLivesInsideTheChosenRoot()
    {
        var root = TempRoot();
        try
        {
            var path = AppDataStore.DatabasePath("/Volumes/media/videos", root, createRoot: true);
            Assert.EndsWith(
                Path.Combine("libraries", LibraryPath.DatabaseFileName("/Volumes/media/videos")),
                path);
            Assert.StartsWith(root, path);
        }
        finally
        {
            Delete(root);
        }
    }

    [Fact]
    public void MissingRootIsNotCreated()
    {
        var missing = Path.Combine(Path.GetTempPath(), "ytv-missing-" + Guid.NewGuid().ToString("N"));
        var error = Assert.Throws<StoreError>(() => AppDataStore.LibrariesDirectory(missing, createRoot: false));
        Assert.Equal(AppDataStore.UnavailableMessage, error.Message);
        Assert.False(Directory.Exists(missing));
    }

    [Fact]
    public void CopyKeepsAnIndexTheDestinationAlreadyHas()
    {
        var source = TempRoot();
        var destination = TempRoot();
        try
        {
            var sourceLibraries = AppDataStore.LibrariesDirectory(source, createRoot: true);
            var destinationLibraries = AppDataStore.LibrariesDirectory(destination, createRoot: true);
            File.WriteAllText(Path.Combine(sourceLibraries, "abc.sqlite"), "local");
            File.WriteAllText(Path.Combine(sourceLibraries, "abc.sqlite-wal"), "wal");
            File.WriteAllText(Path.Combine(destinationLibraries, "abc.sqlite"), "shared");
            File.WriteAllText(Path.Combine(sourceLibraries, "def.sqlite"), "other");

            var copy = AppDataStore.CopyMissingLibraries(source, destination);

            Assert.Equal(new AppDataCopy(1, 1), copy);
            Assert.Equal("shared", File.ReadAllText(Path.Combine(destinationLibraries, "abc.sqlite")));
            Assert.False(File.Exists(Path.Combine(destinationLibraries, "abc.sqlite-wal")));
            Assert.Equal("other", File.ReadAllText(Path.Combine(destinationLibraries, "def.sqlite")));
        }
        finally
        {
            Delete(source);
            Delete(destination);
        }
    }

    [Fact]
    public void CatalogRemembersTheArchiveAndLeavesANewerCatalogAlone()
    {
        var root = TempRoot();
        try
        {
            AppDataStore.Record("/Volumes/media/videos", root, createRoot: true);
            AppDataStore.Record("/tmp/other", root, createRoot: true);
            var file = Path.Combine(AppDataStore.LibrariesDirectory(root, createRoot: true), "catalog.json");
            var catalog = AppDataStore.LoadCatalog(root);
            Assert.NotNull(catalog);
            Assert.Equal(["/Volumes/media/videos", "/tmp/other"], catalog.Libraries.Select(entry => entry.ArchivePath));
            Assert.Null(catalog.Libraries[0].PlaybackURL);

            AppDataStore.Record(
                "/Volumes/media/videos",
                root,
                createRoot: true,
                playbackURL: "smb://server/share/videos",
                updatePlaybackURL: true);
            AppDataStore.Record("/Volumes/media/videos", root, createRoot: true);
            var kept = AppDataStore.LoadCatalog(root);
            Assert.Equal(
                "smb://server/share/videos",
                kept!.Libraries.First(entry => entry.ArchivePath == "/Volumes/media/videos").PlaybackURL);

            AppDataStore.Record(
                "/Volumes/media/videos",
                root,
                createRoot: true,
                playbackURL: null,
                updatePlaybackURL: true);
            var cleared = AppDataStore.LoadCatalog(root);
            Assert.Null(cleared!.Libraries.First(entry => entry.ArchivePath == "/Volumes/media/videos").PlaybackURL);

            const string newer = """{"version":2,"libraries":[]}""";
            File.WriteAllText(file, newer);
            AppDataStore.Record("/Volumes/media/videos", root, createRoot: true);
            Assert.Equal(newer, File.ReadAllText(file));
        }
        finally
        {
            Delete(root);
        }
    }

    [Fact]
    public void LoadCatalogMatchesTheFolderName()
    {
        var root = TempRoot();
        try
        {
            Assert.Null(AppDataStore.LoadCatalog(root));
            AppDataStore.Record("/Volumes/media/videos/youtube-dl", root, createRoot: true);
            AppDataStore.Record("/tmp/other", root, createRoot: true);
            var catalog = AppDataStore.LoadCatalog(root);
            Assert.NotNull(catalog);
            Assert.Equal(
                ["/Volumes/media/videos/youtube-dl"],
                AppDataStore.Archives("YouTube-DL", catalog).Select(entry => entry.ArchivePath));
            Assert.Empty(AppDataStore.Archives("videos", catalog));
        }
        finally
        {
            Delete(root);
        }
    }

    private static string TempRoot() =>
        Path.Combine(Path.GetTempPath(), "ytv-" + Guid.NewGuid().ToString("N"));

    private static void Delete(string path)
    {
        if (Directory.Exists(path))
        {
            Directory.Delete(path, recursive: true);
        }
    }
}

public class IndexDatabaseTests
{
    [Fact]
    public void LocalIndexUsesWriteAheadLogging()
    {
        var path = TempDatabase();
        try
        {
            using var database = new IndexDatabase(path);
            Assert.Equal("wal", database.QueryString("PRAGMA journal_mode"));
        }
        finally
        {
            DeleteDatabase(path);
        }
    }

    [Fact]
    public void RollbackConversionKeepsRowsAndDropsTheWalHeader()
    {
        var path = TempDatabase();
        try
        {
            using (var database = new IndexDatabase(path))
            {
                database.Execute("CREATE TABLE t(id INTEGER)");
                database.Execute("INSERT INTO t VALUES (7)");
            }

            Assert.Equal(2, HeaderWriteVersion(path));

            IndexDatabase.ConvertToRollbackJournalIfNeeded(path);

            Assert.Equal(1, HeaderWriteVersion(path));
            Assert.False(File.Exists(path + "-wal"));
            Assert.False(File.Exists(path + "-shm"));
            using var reopened = new IndexDatabase(path);
            Assert.Equal(7, reopened.QueryInt64("SELECT id FROM t"));
        }
        finally
        {
            DeleteDatabase(path);
        }
    }

    private static string TempDatabase() =>
        Path.Combine(Path.GetTempPath(), "ytv-" + Guid.NewGuid().ToString("N") + ".sqlite");

    private static int HeaderWriteVersion(string path)
    {
        var data = File.ReadAllBytes(path);
        return data[18];
    }

    private static void DeleteDatabase(string path)
    {
        foreach (var suffix in new[] { "", "-wal", "-shm" })
        {
            var side = path + suffix;
            if (File.Exists(side))
            {
                File.Delete(side);
            }
        }
    }
}

public class LibraryStoreTests
{
    [Fact]
    public void VersionFiveGainsFavoriteAndLandsOnVersionSix()
    {
        var path = TempDatabase();
        try
        {
            using (var database = new IndexDatabase(path))
            {
                database.Execute(
                    """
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
                    INSERT INTO videos (path, filename, title, indexed_at) VALUES ('/tmp/a.mp4', 'a.mp4', 'Alpha', 1);
                    CREATE TABLE watch (
                        video_id INTEGER PRIMARY KEY,
                        status TEXT NOT NULL DEFAULT 'unwatched',
                        position REAL NOT NULL DEFAULT 0,
                        updated_at REAL
                    );
                    CREATE TABLE video_tag (
                        video_id INTEGER NOT NULL,
                        tag TEXT NOT NULL,
                        display TEXT NOT NULL,
                        source TEXT NOT NULL,
                        PRIMARY KEY (video_id, tag, source)
                    );
                    CREATE TABLE tag_fetch (
                        video_id INTEGER PRIMARY KEY,
                        fetched_at REAL NOT NULL,
                        tag_count INTEGER NOT NULL DEFAULT 0
                    );
                    CREATE TABLE model_assignment (
                        video_id INTEGER PRIMARY KEY,
                        fingerprint TEXT NOT NULL,
                        assigned_at REAL NOT NULL
                    );
                    PRAGMA user_version = 5;
                    """);
            }

            using (var store = new LibraryStore(path))
            {
                Assert.Equal(6, store.UserVersion);
                var rows = store.List("", SearchScope.All);
                Assert.Equal(["Alpha"], rows.Select(row => row.Title));
                Assert.False(rows[0].IsFavorite);
            }

            using var check = new IndexDatabase(path);
            Assert.Equal(6, check.QueryInt64("PRAGMA user_version"));
            Assert.Equal(1, check.QueryInt64("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'favorite'"));
            Assert.Equal(1, check.QueryInt64("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'recent_view'"));
        }
        finally
        {
            DeleteDatabase(path);
        }
    }

    [Fact]
    public void VersionSixCreatesRecentViewWithoutBumpingTheSchema()
    {
        var path = TempDatabase();
        try
        {
            using (var created = new LibraryStore(path))
            {
                Assert.Equal(6, created.UserVersion);
            }

            using (var database = new IndexDatabase(path))
            {
                database.Execute("DROP TABLE recent_view");
                Assert.Equal(6, database.QueryInt64("PRAGMA user_version"));
            }

            using (var reopened = new LibraryStore(path))
            {
                Assert.Equal(6, reopened.UserVersion);
            }

            using var check = new IndexDatabase(path);
            Assert.Equal(1, check.QueryInt64("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'recent_view'"));
            Assert.Equal(1, check.QueryInt64("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'comment_fetch'"));
            Assert.Equal(1, check.QueryInt64("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'video_comment'"));
            Assert.Equal(6, check.QueryInt64("PRAGMA user_version"));
        }
        finally
        {
            DeleteDatabase(path);
        }
    }

    [Fact]
    public void VersionSevenIsRefused()
    {
        var path = TempDatabase();
        try
        {
            using (var database = new IndexDatabase(path))
            {
                database.Execute("PRAGMA user_version = 7");
            }

            var error = Assert.Throws<StoreError>(() => new LibraryStore(path));
            Assert.Equal("This index was written by a newer version of the app.", error.Message);
        }
        finally
        {
            DeleteDatabase(path);
        }
    }

    [Fact]
    public void RecentViewsStayNewestFirstAndDropRemovedFiles()
    {
        var path = TempDatabase();
        try
        {
            using var store = new LibraryStore(path);
            using (var database = new IndexDatabase(path))
            {
                database.Execute(
                    """
                    INSERT INTO videos (path, filename, title, indexed_at) VALUES
                    ('/tmp/older.mp4', 'older.mp4', 'Older', 1),
                    ('/tmp/newer.mp4', 'newer.mp4', 'Newer', 2)
                    """);
            }

            var rows = store.List("", SearchScope.All);
            var older = rows.First(row => row.Title == "Older");
            var newer = rows.First(row => row.Title == "Newer");
            store.RecordView(older.Id, DateTime.UnixEpoch.AddSeconds(1_000));
            store.RecordView(newer.Id, DateTime.UnixEpoch.AddSeconds(2_000));

            var recent = store.List("", SearchScope.All, recentOnly: true);
            Assert.Equal([newer.Id, older.Id], recent.Select(row => row.Id));
            Assert.Equal(2_000, recent[0].ViewedAt, precision: 3);
            Assert.Equal(2, store.RecentCount());

            store.RecordView(older.Id, DateTime.UnixEpoch.AddSeconds(3_000));
            var again = store.List("", SearchScope.All, recentOnly: true);
            Assert.Equal([older.Id, newer.Id], again.Select(row => row.Id));

            var removed = store.Prune([older.Path]);
            Assert.Equal(1, removed);
            Assert.Equal(1, store.RecentCount());
            Assert.Equal(["Older"], store.List("", SearchScope.All, recentOnly: true).Select(row => row.Title));
        }
        finally
        {
            DeleteDatabase(path);
        }
    }

    [Fact]
    public void RecentViewKeepsTheNewestHundredWithoutBumpingTheSchema()
    {
        var path = TempDatabase();
        try
        {
            using (new LibraryStore(path))
            {
            }

            var values = string.Join(
                ",",
                Enumerable.Range(1, 101).Select(i => $"('/tmp/{i}.mp4', '{i}.mp4', 'Video {i}', {i})"));
            using (var database = new IndexDatabase(path))
            {
                database.Execute($"INSERT INTO videos (path, filename, title, indexed_at) VALUES {values}");
            }

            using var store = new LibraryStore(path);
            var ordered = store.List("", SearchScope.All).OrderBy(row => row.Id).ToList();
            Assert.Equal(101, ordered.Count);
            var baseTime = DateTime.UnixEpoch.AddSeconds(10_000);
            for (var offset = 0; offset < ordered.Count; offset++)
            {
                store.RecordView(ordered[offset].Id, baseTime.AddSeconds(offset));
            }

            Assert.Equal(100, store.RecentCount());
            var recent = store.List("", SearchScope.All, recentOnly: true);
            Assert.Equal(100, recent.Count);
            Assert.Equal(ordered[^1].Id, recent[0].Id);
            Assert.DoesNotContain(recent, row => row.Id == ordered[0].Id);
            Assert.Equal(6, store.UserVersion);
        }
        finally
        {
            DeleteDatabase(path);
        }
    }

    [Fact]
    public void VersionSixCreatesCommentTablesAgainWithoutBumpingTheSchema()
    {
        var path = TempDatabase();
        try
        {
            using (new LibraryStore(path))
            {
            }

            using (var database = new IndexDatabase(path))
            {
                database.Execute("DROP TABLE video_comment");
                database.Execute("DROP TABLE comment_fetch");
                Assert.Equal(6, database.QueryInt64("PRAGMA user_version"));
            }

            using (var reopened = new LibraryStore(path))
            {
                Assert.Equal(6, reopened.UserVersion);
                Assert.Null(reopened.Comments("   "));
                Assert.Null(reopened.Comments("never"));
            }

            using var check = new IndexDatabase(path);
            Assert.Equal(6, check.QueryInt64("PRAGMA user_version"));
            Assert.Equal(1, check.QueryInt64("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'comment_fetch'"));
            Assert.Equal(1, check.QueryInt64("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'video_comment'"));
        }
        finally
        {
            DeleteDatabase(path);
        }
    }

    [Fact]
    public void SavedCommentsSurvivePruneAndStayOnSchemaSix()
    {
        var path = TempDatabase();
        try
        {
            using var store = new LibraryStore(path);
            using (var database = new IndexDatabase(path))
            {
                database.Execute(
                    """
                    INSERT INTO videos (path, filename, title, video_id, indexed_at) VALUES
                    ('/tmp/gone.mp4', 'gone.mp4', 'Gone', 'gone', 1),
                    ('/tmp/stay.mp4', 'stay.mp4', 'Stay', 'stay', 2);
                    INSERT INTO comment_fetch (youtube_id, title, channel, webpage_url, fetched_at, comment_count) VALUES
                    ('gone', 'Zebra', 'Old Channel', 'https://www.youtube.com/watch?v=gone', 10, 2),
                    ('stay', 'Stay', 'Still Here', 'https://youtu.be/stay', 11, 1),
                    ('empty', 'Empty', '', 'https://example.com/empty', 12, 0);
                    INSERT INTO video_comment (youtube_id, comment_id, author, text, like_count, published_at, position) VALUES
                    ('gone', 'second', '', 'Later', 2, NULL, 1),
                    ('gone', 'first', 'Ada', 'Hello', 1, 1700000000, 0),
                    ('stay', 'only', 'Bea', 'Here', 0, NULL, 0);
                    """);
            }

            Assert.Equal(6, store.UserVersion);
            var comments = store.Comments(" gone ");
            Assert.NotNull(comments);
            Assert.Equal(["first", "second"], comments.Select(comment => comment.Id));
            Assert.Equal("Ada", comments[0].Author);
            Assert.Equal("Hello", comments[0].Text);
            Assert.Equal(1, comments[0].LikeCount);
            Assert.Equal(1700000000, comments[0].PublishedAt);
            Assert.Equal("", comments[1].Author);
            Assert.Null(comments[1].PublishedAt);
            Assert.Null(store.Comments("missing"));

            var removed = store.Prune(["/tmp/stay.mp4"]);
            Assert.Equal(1, removed);
            Assert.Equal(["Stay"], store.List("", SearchScope.All).Select(row => row.Title));
            var archived = store.ArchivedComments();
            Assert.Equal(["gone"], archived.Select(entry => entry.Id));
            Assert.Equal("Zebra", archived[0].Title);
            Assert.Equal("Old Channel", archived[0].Channel);
            Assert.Equal(2, archived[0].CommentCount);
            Assert.Equal(["first", "second"], store.Comments("gone")!.Select(comment => comment.Id));
            Assert.Equal(["only"], store.Comments("stay")!.Select(comment => comment.Id));
            Assert.Equal(6, store.UserVersion);
        }
        finally
        {
            DeleteDatabase(path);
        }
    }

    [Fact]
    public void IndexRevisionChangesAfterFavoriteWatchAndRecent()
    {
        var path = TempDatabase();
        try
        {
            using var store = new LibraryStore(path);
            using (var database = new IndexDatabase(path))
            {
                database.Execute(
                    "INSERT INTO videos (path, filename, title, indexed_at) VALUES ('/tmp/alpha.mp4', 'alpha.mp4', 'Alpha', 5)");
            }

            var before = store.IndexRevision();
            Assert.Equal(1, before.VideoCount);
            Assert.Equal(0, before.FavoriteCount);
            Assert.Equal(0, before.RecentCount);
            Assert.Equal(5, before.NewestIndexedAt);

            var id = store.List("", SearchScope.All)[0].Id;
            store.SetFavorite(id, true);
            var favorited = store.IndexRevision();
            Assert.Equal(1, favorited.FavoriteCount);
            Assert.True(favorited.NewestFavoriteUpdate > before.NewestFavoriteUpdate);

            store.SetWatch(id, WatchRules.MarkWatched(DateTime.UnixEpoch.AddSeconds(50_000)));
            var watched = store.IndexRevision();
            Assert.Equal(50_000, watched.NewestWatchUpdate, precision: 3);

            store.RecordView(id, DateTime.UnixEpoch.AddSeconds(60_000));
            var recent = store.IndexRevision();
            Assert.Equal(1, recent.RecentCount);
            Assert.Equal(60_000, recent.NewestRecentView, precision: 3);
            Assert.NotEqual(before, recent);
        }
        finally
        {
            DeleteDatabase(path);
        }
    }

    private static string TempDatabase() =>
        Path.Combine(Path.GetTempPath(), "ytv-" + Guid.NewGuid().ToString("N") + ".sqlite");

    private static void DeleteDatabase(string path)
    {
        foreach (var suffix in new[] { "", "-wal", "-shm" })
        {
            var side = path + suffix;
            if (File.Exists(side))
            {
                File.Delete(side);
            }
        }
    }
}

public class StartupCacheTests
{
    [Fact]
    public void SnapshotRoundTripsAndFiltersWithoutTheIndex()
    {
        var root = Path.Combine(Path.GetTempPath(), "ytv-cache-" + Guid.NewGuid().ToString("N"));
        var cache = Path.Combine(root, "startup");
        var database = Path.Combine(root, "libraries", "sample.sqlite");
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(database)!);
            File.WriteAllBytes(database, [1, 2, 3, 4]);
            var playing = new VideoListRow(
                1, "/tmp/a.mp4", "a.mp4", "Alpha", "", "Channel", null, 10, 20, 30,
                "abc", "https://www.youtube.com/watch?v=abc", WatchStatus.InProgress, 12, true, null, 50);
            var fresh = new VideoListRow(
                2, "/tmp/b.mp4", "b.mp4", "Beta", "", "Other", null, 9, 20, 30,
                null, null, WatchStatus.Watched, 0, false, null, 0);
            var snapshot = new StartupSnapshot
            {
                Revision = new IndexRevision(2, 1, 1, 10, 11, 12, 13, 14, 15),
                DatabaseSize = new FileInfo(database).Length,
                Rows = [playing, fresh],
                Collections = [new VideoCollection("music", "Music", 3)],
                Scan = new ScanInfo("/tmp/archive", DateTime.UnixEpoch.AddSeconds(20)),
            };

            StartupCache.Write(snapshot, database, cache);
            var loaded = StartupCache.Load(database, cache);
            Assert.NotNull(loaded);
            Assert.True(loaded.Matches(snapshot.Revision, snapshot.DatabaseSize));
            Assert.Equal(LibraryPath.Sha256Hex(LibraryPath.Normalize(database)), Directory.GetDirectories(cache).Select(Path.GetFileName).Single());
            Assert.Equal(["Alpha", "Beta"], loaded.DisplayedRows(WatchFilter.All, false, false, false, null)!.Select(row => row.Title));
            Assert.Equal(["Alpha"], loaded.DisplayedRows(WatchFilter.Unfinished, false, false, false, null)!.Select(row => row.Title));
            Assert.Equal(["Alpha"], loaded.DisplayedRows(WatchFilter.All, true, false, false, null)!.Select(row => row.Title));
            Assert.Equal(["Alpha"], loaded.DisplayedRows(WatchFilter.All, false, true, false, null)!.Select(row => row.Title));
            Assert.Equal(["Beta"], loaded.DisplayedRows(WatchFilter.Watched, false, false, false, null)!.Select(row => row.Title));
            Assert.Null(loaded.DisplayedRows(WatchFilter.All, false, false, searching: true, collection: null));
            Assert.Null(loaded.DisplayedRows(WatchFilter.All, false, false, searching: false, collection: "music"));
            Assert.Equal("Music", loaded.Collections[0].Name);
            Assert.Equal("/tmp/archive", loaded.Scan.RootPath);
            Assert.Equal(4, StartupCache.ByteSize(database));
            Assert.True(StartupCache.DirectoryIsReachable(database));
            Assert.False(StartupCache.DirectoryIsReachable(Path.Combine(root, "missing", "no.sqlite")));
            File.WriteAllText(Path.Combine(cache, LibraryPath.Sha256Hex(LibraryPath.Normalize(database)), "snapshot.json"), "{");
            Assert.Null(StartupCache.Load(database, cache));
        }
        finally
        {
            if (Directory.Exists(root))
            {
                Directory.Delete(root, recursive: true);
            }
        }
    }
}

public class BackgroundRetryListTests
{
    [Fact]
    public void ParkWaitsAWeekThenBecomesDue()
    {
        var root = Path.Combine(Path.GetTempPath(), "ytv-retry-" + Guid.NewGuid().ToString("N"));
        var path = Path.Combine(root, "grouping-retry.json");
        try
        {
            var now = DateTime.UnixEpoch.AddSeconds(1_700_000_000);
            var list = new BackgroundRetryList();
            Assert.Null(list.WaitSeconds(now));
            list.Park("42", now);
            list.Write(path);
            var text = File.ReadAllText(path);
            Assert.Contains("\"nextRetryByKey\"", text);
            var loaded = BackgroundRetryList.Load(path);
            Assert.True(loaded.IsWaiting("42", now.AddSeconds(10)));
            Assert.False(loaded.IsWaiting("42", now.AddSeconds(BackgroundRetryList.Week)));
            Assert.Equal(BackgroundRetryList.Week, loaded.WaitSeconds(now));
            Assert.Equal(0, loaded.WaitSeconds(now.AddSeconds(BackgroundRetryList.Week)));
            Assert.Empty(loaded.DueKeys(now));
            Assert.Equal(["42"], loaded.DueKeys(now.AddSeconds(BackgroundRetryList.Week)).OrderBy(key => key));
            loaded.Clear("42");
            Assert.Empty(loaded.DueKeys(now.AddSeconds(BackgroundRetryList.Week)));
            Assert.Null(loaded.WaitSeconds(now));
            File.WriteAllText(path, "not json");
            Assert.Empty(BackgroundRetryList.Load(path).DueKeys(now));
        }
        finally
        {
            if (Directory.Exists(root))
            {
                Directory.Delete(root, recursive: true);
            }
        }
    }
}
