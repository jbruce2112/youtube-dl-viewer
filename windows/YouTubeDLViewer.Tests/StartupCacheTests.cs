namespace YouTubeDLViewer.Tests;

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
