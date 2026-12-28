using YouTubeDLViewer;

namespace YouTubeDLViewer.Tests;

public class LibraryPathTests
{
    [Fact]
    public void PrivatePrefixesShareAnIdentity()
    {
        Assert.Equal(
            LibraryPath.Normalize("/private/var/folders/abc"),
            LibraryPath.Normalize("/var/folders/abc"));
        Assert.Equal(
            LibraryPath.DatabaseFileName("/private/tmp/archive"),
            LibraryPath.DatabaseFileName("/tmp/archive"));
        Assert.Equal(
            "80fa8e4be842ee8878d6f6c5e95e1df31d14bd2956fc34a8f59bbbb01222be8a.sqlite",
            LibraryPath.DatabaseFileName("/private/tmp/archive"));
        Assert.Equal("/Volumes/Media/youtube", LibraryPath.Normalize("/Volumes/Media/youtube/"));
    }

    [Fact]
    public void RelativeDirectory()
    {
        Assert.Equal("", LibraryPath.RelativeDirectory("/Volumes/Media/youtube/a.mp4", "/Volumes/Media/youtube"));
        Assert.Equal(
            "Music",
            LibraryPath.RelativeDirectory("/Volumes/Media/youtube/Music/a.mp4", "/Volumes/Media/youtube"));
    }

    [Fact]
    public void IndexedPathKeepsTheSharedArchivePrefix()
    {
        var stored = LibraryPath.IndexedPath(
            "/private/var/mobile/Containers/X/youtube-dl/Music/Live.webm",
            "/var/mobile/Containers/X/youtube-dl",
            "/Volumes/media/videos/youtube-dl");
        Assert.Equal("/Volumes/media/videos/youtube-dl/Music/Live.webm", stored);
        var local = LibraryPath.LocalPath(
            "/Volumes/media/videos/youtube-dl/Music/Live.webm",
            "/Volumes/media/videos/youtube-dl/",
            "/private/var/mobile/Containers/X/youtube-dl");
        Assert.Equal("/var/mobile/Containers/X/youtube-dl/Music/Live.webm", local);
        Assert.Null(LibraryPath.RelativePath("/other/a.mkv", "/Volumes/media/videos/youtube-dl"));
    }

    [Fact]
    public void WindowsRootMapsOntoTheStoredMacRoot()
    {
        var stored = LibraryPath.IndexedPath(
            @"D:\Videos\YouTube-DL\Music\Live.webm",
            @"d:\videos\youtube-dl",
            "/Volumes/media/videos/youtube-dl");
        Assert.Equal("/Volumes/media/videos/youtube-dl/Music/Live.webm", stored);

        var mixed = LibraryPath.IndexedPath(
            "D:/videos/youtube-dl/Music/Live.webm",
            @"D:\videos\youtube-dl\",
            "/Volumes/media/videos/youtube-dl/");
        Assert.Equal("/Volumes/media/videos/youtube-dl/Music/Live.webm", mixed);

        var local = LibraryPath.LocalPath(
            "/Volumes/media/videos/youtube-dl/Music/Live.webm",
            "/Volumes/media/videos/youtube-dl/",
            @"\\server\media\videos\youtube-dl");
        Assert.Equal(@"\\server\media\videos\youtube-dl\Music\Live.webm", local);

        Assert.Null(LibraryPath.RelativePath(
            @"D:\videos\youtube-dl-extra\a.mp4",
            @"D:\videos\youtube-dl"));
        Assert.NotEqual(
            LibraryPath.DatabaseFileName(@"D:\videos\youtube-dl"),
            LibraryPath.DatabaseFileName("/Volumes/media/videos/youtube-dl"));
    }
}

public class NetworkPlaybackTests
{
    [Fact]
    public void AddressAndStartOption()
    {
        Assert.Equal("http://server:8765/v1/media/abc", NetworkPlayback.MediaUrl("http://server:8765/", "abc"));
        Assert.Equal(":start-time=83.25", NetworkPlayback.StartOption(83.25));
    }
}

public class SearchQueryTests
{
    [Fact]
    public void EmptyAndPrefixes()
    {
        Assert.Null(SearchQuery.MatchExpression("   ", SearchScope.All));
        Assert.Equal("\"rick\"* AND \"astley\"*", SearchQuery.MatchExpression("rick  astley", SearchScope.All));
        Assert.Equal("filename : \"zebra\"*", SearchQuery.MatchExpression("zebra", SearchScope.Filename));
    }

    [Fact]
    public void MetadataScopeOmitsFilename()
    {
        Assert.Equal(
            "(title : \"parrot\"* OR uploader : \"parrot\"* OR channel : \"parrot\"* OR description : \"parrot\"* OR tags : \"parrot\"* OR video_id : \"parrot\"* OR playlist : \"parrot\"* OR upload_date : \"parrot\"*)",
            SearchQuery.MatchExpression("parrot", SearchScope.Metadata));
    }

    [Fact]
    public void PhrasesQuotesAndYouTubeUrls()
    {
        Assert.Equal("\"quantum bananas\"", SearchQuery.MatchExpression("\"quantum bananas\"", SearchScope.All));
        Assert.Equal("\"say\"* AND \"hello\"", SearchQuery.MatchExpression("say \"hello\"", SearchScope.All));
        Assert.Equal(
            "\"dQw4w9WgXcQ\"",
            SearchQuery.MatchExpression("https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=abc", SearchScope.Filename));
        Assert.Equal(
            "\"dQw4w9WgXcQ\"",
            SearchQuery.MatchExpression("https://youtu.be/dQw4w9WgXcQ", SearchScope.Metadata));
        Assert.Equal(
            "\"dQw4w9WgXcQ\"",
            SearchQuery.MatchExpression("https://www.youtube.com/shorts/dQw4w9WgXcQ", SearchScope.All));
        Assert.Equal("\"dQw4w9WgXcQ\"", SearchQuery.MatchExpression("dQw4w9WgXcQ", SearchScope.All));
    }
}

public class WatchProgressTests
{
    private static readonly DateTime Now = DateTime.UnixEpoch.AddSeconds(1_700_000_000);

    [Fact]
    public void IgnoresTheOpeningSeconds()
    {
        Assert.Null(WatchRules.Record(7.9, 100, Now));
        Assert.Null(WatchRules.Record(0, null, Now));
    }

    [Fact]
    public void RecordsTheMiddleAsInProgress()
    {
        var progress = WatchRules.Record(50, 100, Now);
        Assert.Equal(new WatchProgress(WatchStatus.InProgress, 50, Now), progress);
        Assert.Equal(50, progress!.ResumePosition);
    }

    [Fact]
    public void ShortVideoFinishesAtNinetyFivePercent()
    {
        Assert.Equal(WatchStatus.InProgress, WatchRules.Record(94, 100, Now)!.Status);
        var done = WatchRules.Record(95, 100, Now);
        Assert.Equal(WatchStatus.Watched, done!.Status);
        Assert.Equal(0, done.Position);
        Assert.Equal(0, done.ResumePosition);
    }

    [Fact]
    public void LongVideoFinishesInTheLastFifteenSeconds()
    {
        Assert.Equal(WatchStatus.InProgress, WatchRules.Record(7184, 7200, Now)!.Status);
        Assert.Equal(WatchStatus.Watched, WatchRules.Record(7185, 7200, Now)!.Status);
    }

    [Fact]
    public void MissingDurationStaysInProgress()
    {
        var progress = WatchRules.Record(1000, null, Now);
        Assert.Equal(WatchStatus.InProgress, progress!.Status);
        Assert.Equal(1000, progress.Position);
    }

    [Fact]
    public void MarkWatchedAndUnwatchedStorePositionZero()
    {
        var watched = WatchRules.MarkWatched(Now);
        Assert.Equal(WatchStatus.Watched, watched.Status);
        Assert.Equal(0, watched.Position);
        Assert.Equal(0, watched.ResumePosition);
        Assert.Equal(Now, watched.UpdatedAt);

        var unwatched = WatchRules.MarkUnwatched(Now);
        Assert.Equal(WatchStatus.Unwatched, unwatched.Status);
        Assert.Equal(0, unwatched.Position);
        Assert.Equal(0, unwatched.ResumePosition);

        var barely = new WatchProgress(WatchStatus.InProgress, 7, Now);
        Assert.Equal(0, barely.ResumePosition);
    }
}
