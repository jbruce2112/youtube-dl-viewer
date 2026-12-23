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
