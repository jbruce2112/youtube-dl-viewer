using System.Text;

namespace YouTubeDLViewer.Tests;

public class ScreensTests
{
    [Theory]
    [InlineData(0, 10, "0%")]
    [InlineData(1, 1000, "<1%")]
    [InlineData(999, 1000, "99%")]
    [InlineData(1000, 1000, "100%")]
    [InlineData(1, 0, "0%")]
    public void PercentNeverRoundsAwayAFewVideos(double part, double whole, string expected) =>
        Assert.Equal(expected, LibraryStats.Percent(part, whole));

    [Theory]
    [InlineData(60, "1 minute")]
    [InlineData(1800, "30 minutes")]
    [InlineData(3600, "1 hour")]
    [InlineData(7300, "2 hours")]
    public void LongTotalsAreInHours(double seconds, string expected) => Assert.Equal(expected, LibraryStats.Hours(seconds));

    [Theory]
    [InlineData(3840, 1600, "2160p")]
    [InlineData(1080, 1920, "1080p")]
    [InlineData(1920, 1080, "1080p")]
    [InlineData(100, 60, "Below 144p")]
    [InlineData(null, null, "Unknown")]
    public void ResolutionCountsTheLongerSide(int? width, int? height, string expected) =>
        Assert.Equal(expected, MediaLabels.Resolution(width, height));

    [Fact]
    public void CodecIsShownOnlyOnceTheServerReadTheFile()
    {
        Assert.Null(Detail([], []).CodecLabel);
        Assert.Null(Detail([], []).ResolutionLabel);
        Assert.Equal("Couldn't be read", (Detail([], []) with { Readable = false }).CodecLabel);
        Assert.Equal("Opus (sound only)", (Detail([], []) with { Readable = true, AudioCodec = "opus" }).CodecLabel);
        var video = Detail([], []) with { Readable = true, VideoCodec = "av1", Width = 1920, Height = 1080 };
        Assert.Equal("AV1", video.CodecLabel);
        Assert.Equal("1080p (1920×1080)", video.ResolutionLabel);
    }

    [Fact]
    public void DownloadDayIsShownWhenTheServerKnowsIt()
    {
        // Noon here, so the day is the same in every time zone.
        var day = new DateTime(2026, 12, 16, 12, 0, 0, DateTimeKind.Local).ToUniversalTime();
        Assert.Null(Detail([], []).DownloadedLabel);
        Assert.Equal("2026-12-16", (Detail([], []) with { DownloadedAt = day }).DownloadedLabel);
        Assert.Equal("2026-12-16 or earlier", (Detail([], []) with { DownloadedBy = day }).DownloadedLabel);
    }

    [Fact]
    public void TagsOpenTheirCollectionAndDoNotRepeatASubject()
    {
        var key = TopicTags.Normalize("Woodworking")!.Key;
        var capsules = TagCapsule.For(
            Detail([new DetailSubject(key, "Woodworking")], ["woodworking", "Café", "Other"]),
            [new VideoCollection(key, "Woodworking", 3), new VideoCollection("subject-cafe", "cafe", 2)]);
        Assert.Equal(
            [new TagCapsule("Woodworking", key), new TagCapsule("Café", "subject-cafe"), new TagCapsule("Other", null)],
            capsules);
    }

    [Fact]
    public void VlcStatusNamesTheFileAndThePlace()
    {
        var playing = """{"time":95,"length":600,"state":"playing","information":{"category":{"meta":{"filename":"A b.mkv"}}}}""";
        Assert.Equal(new VlcStatus("A b.mkv", 95, 600), VlcStatus.Parse(Encoding.UTF8.GetBytes(playing)));
        Assert.Null(VlcStatus.Parse(Encoding.UTF8.GetBytes("""{"time":0,"length":0,"state":"stopped","information":[]}""")));
        Assert.Null(VlcStatus.Parse(Encoding.UTF8.GetBytes("<html>")));
    }

    private static VideoDetail Detail(IReadOnlyList<DetailSubject> subjects, IReadOnlyList<string> tags) => new()
    {
        Id = 1, Path = "/a/b.mp4", Filename = "b.mp4", RelativeDirectory = "", Title = "b", Ext = "mp4", FileSize = 1,
        FileModified = DateTime.UnixEpoch, Uploader = "", Channel = "", VideoDescription = "", Tags = tags,
        Subjects = subjects, Playlist = "", HasInfoJson = false,
    };
}
