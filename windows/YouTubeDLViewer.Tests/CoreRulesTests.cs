using YouTubeDLViewer;

namespace YouTubeDLViewer.Tests;

public class LibraryPathTests
{
    [Fact]
    public void AMarkOnThePlayingVideoIsKept()
    {
        var playing = new WatchProgress(WatchStatus.InProgress, 50, null);
        var finished = WatchRules.MarkWatched();
        Assert.True(new HeldMark(7, AtEnd: false).Drops(7, playing));
        Assert.False(new HeldMark(7, AtEnd: false).Drops(7, finished));
        Assert.True(new HeldMark(7, AtEnd: true).Drops(7, finished));
        Assert.False(new HeldMark(7, AtEnd: true).Drops(8, playing));
    }

    [Fact]
    public void NormalizeDropsWhatDoesNotMatter()
    {
        Assert.Equal(
            LibraryPath.Normalize("/private/var/folders/abc"),
            LibraryPath.Normalize("/var/folders/abc"));
        Assert.Equal("/Volumes/Media/youtube", LibraryPath.Normalize("/Volumes/Media/youtube/"));
        Assert.Equal("youtube", LibraryPath.FolderName("/Volumes/Media/youtube/"));
    }

    [Fact]
    public void AServerPathMapsOntoTheVideoFolder()
    {
        const string stored = "/Volumes/media/videos/youtube-dl/Music/Live.webm";
        Assert.Equal(
            "/var/mobile/Containers/X/youtube-dl/Music/Live.webm",
            LibraryPath.LocalPath(stored, "/Volumes/media/videos/youtube-dl/", "/private/var/mobile/Containers/X/youtube-dl"));
        Assert.Null(LibraryPath.LocalPath("/other/a.mkv", "/Volumes/media/videos/youtube-dl", "/tmp"));
        Assert.Null(LibraryPath.LocalPath("/Volumes/media/videos/youtube-dl-extra/a.mkv", "/Volumes/media/videos/youtube-dl", "/tmp"));
        if (OperatingSystem.IsWindows())
        {
            Assert.Equal(
                @"\\server\media\videos\youtube-dl\Music\Live.webm",
                LibraryPath.LocalPath(stored, "/Volumes/media/videos/youtube-dl/", @"\\server\media\videos\youtube-dl"));
            Assert.Equal(
                @"D:\videos\Music\Live.webm",
                LibraryPath.LocalPath(stored, "/volumes/media/videos/youtube-dl", @"D:\videos\"));
        }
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
