using System.Net;
using System.Text;

namespace YouTubeDLViewer.Tests;

public class DuplicatesTests
{
    private const string Report = """
        {"groups":[
          {"kind":"sameVideo","suggestionReason":"Higher resolution","noneStays":false,"copies":[
            {"id":5,"path":"/archive/a.mkv","title":"A","channel":"C","youtubeID":"abc","uploadDate":"20240102","duration":100,
             "fileSize":25000000,"fileMTime":1.5,"readable":true,"videoCodec":"av1","audioCodec":"opus","width":3840,"height":1600,
             "goneFromYouTube":true,"hasInfoJSON":true,"hasThumbnail":true,"watchStatus":"inProgress","watchPosition":61,
             "isFavorite":true,"isMarked":false},
            {"id":4,"path":"/archive/a.mp4","title":"A","channel":"","youtubeID":"abc","fileSize":1000000,"fileMTime":1,
             "hasInfoJSON":false,"hasThumbnail":false,"watchStatus":"unwatched","watchPosition":0,"isFavorite":false,"isMarked":false}]},
          {"kind":"likely","suggestionReason":"Larger file","caution":"Look first.","noneStays":true,"copies":[
            {"id":4,"path":"/archive/a.mp4","title":"A","channel":"","youtubeID":"abc","fileSize":1000000,"fileMTime":1,
             "hasInfoJSON":false,"hasThumbnail":false,"watchStatus":"watched","watchPosition":0,"isFavorite":false,"isMarked":true},
            {"id":9,"path":"/archive/b.mp4","title":"A.","channel":"","youtubeID":"","duration":10,"fileSize":100000,"fileMTime":1,
             "readable":false,"hasInfoJSON":false,"hasThumbnail":false,"watchStatus":"watched","watchPosition":0,"isFavorite":false,"isMarked":true}]}
        ]}
        """;

    /// <summary>Answers one request and returns what was asked.</summary>
    private static async Task<(T Answer, string Asked)> Ask<T>(string body, Func<RemoteIndex, Task<T>> ask, int status = 200)
    {
        for (var attempt = 0; ; attempt++)
        {
            var url = $"http://127.0.0.1:{Random.Shared.Next(20000, 60000)}";
            using var listener = new HttpListener();
            listener.Prefixes.Add(url + "/");
            try
            {
                listener.Start();
            }
            catch (HttpListenerException) when (attempt < 20)
            {
                continue;
            }

            var serving = Task.Run(async () =>
            {
                var context = await listener.GetContextAsync();
                using var reader = new StreamReader(context.Request.InputStream);
                var asked = $"{context.Request.HttpMethod} {context.Request.RawUrl} {await reader.ReadToEndAsync()}".Trim();
                context.Response.StatusCode = status;
                context.Response.Close(Encoding.UTF8.GetBytes(body), willBlock: true);
                return asked;
            });
            var answer = await ask(new RemoteIndex(url, "token", "a.sqlite"));
            return (answer, await serving);
        }
    }

    [Fact]
    public async Task TheReportIsReadWithWhatTheServerKnows()
    {
        var (report, asked) = await Ask(Report, index => index.Duplicates());
        Assert.Equal("GET /v1/libraries/a.sqlite/duplicates", asked);
        var group = report.Groups[0];
        Assert.True(group.IsSameVideo);
        Assert.Equal("sameVideo 4", group.Key);
        var best = group.Copies[0];
        Assert.Equal("2160p (3840×1600)", best.ResolutionLabel);
        Assert.Equal("AV1", best.VideoLabel);
        Assert.Equal("Opus", best.AudioLabel);
        Assert.Equal("2.0 Mbps", best.BitrateLabel);
        Assert.Equal("Up to 1:01", best.WatchedLabel);
        Assert.True(best.GoneFromYouTube);
        Assert.True(best.HasInfoJSON);
        var other = group.Copies[1];
        Assert.Equal("Not read yet", other.ResolutionLabel);
        Assert.Equal("Unknown", other.BitrateLabel);
        Assert.Null(other.GoneFromYouTube);
        Assert.Equal("Couldn't be read", report.Groups[1].Copies[1].VideoLabel);
        Assert.Equal("80 kbps", report.Groups[1].Copies[1].BitrateLabel);
        Assert.True(report.Groups[1].NoneStays);
    }

    [Fact]
    public void OnlyClearCasesAreSuggested()
    {
        static DuplicateGroup Group(string kind, string? caution, params (long Id, bool Marked)[] copies) => new()
        {
            Kind = kind,
            Caution = caution,
            Copies = copies.Select(copy => new DuplicateCopy { Id = copy.Id, IsMarked = copy.Marked }).ToList(),
        };
        var report = new DuplicateReport
        {
            Groups =
            [
                Group("sameVideo", null, (1, false), (2, false), (3, false)),
                Group("sameVideo", "The lengths differ.", (4, false), (5, false)),
                Group("sameVideo", null, (6, true), (7, false)),
                Group("likely", null, (6, true), (8, false)),
            ],
        };
        Assert.Equal([2, 3], report.SuggestedExtras());
        Assert.Equal([6], report.MarkedCopies().Select(copy => copy.Id));
    }

    [Fact]
    public async Task MarksAndTheFolderGoToTheServer()
    {
        var (_, marks) = await Ask(Report, index => index.MarkDuplicates([4, 9], marked: true));
        Assert.Equal("""PUT /v1/libraries/a.sqlite/duplicates/marks {"ids":[4,9],"marked":true}""", marks);

        const string files = """{"serverFolder":"/archive","videos":1,"files":2,"bytes":30,"paths":"/a\n/b\n","commands":"rm -v -- '/a'\n","losing":["A"],"skipped":[]}""";
        var (list, folder) = await Ask(files, index => index.SetArchiveFolder("/srv/videos"));
        Assert.Equal("""PUT /v1/libraries/a.sqlite/duplicates/folder {"folder":"/srv/videos"}""", folder);
        Assert.Null(list.ArchiveFolder);
        Assert.False(list.CanCopy);
        Assert.Equal(["A"], list.Losing);
        list.ArchiveFolder = "/srv/videos";
        Assert.True(list.CanCopy);
    }

    [Fact]
    public async Task DismissedGroupsAreKeptApart()
    {
        const string body = """
            {"comparing":3,"groups":[
              {"kind":"sameVideo","suggestionReason":"","noneStays":false,"copies":[{"id":1},{"id":2}]},
              {"kind":"likely","match":"soundOnly","suggestionReason":"","noneStays":false,"copies":[{"id":3},{"id":4}]},
              {"kind":"likely","match":"waiting","suggestionReason":"","noneStays":false,"copies":[{"id":5},{"id":6}]}],
             "dismissed":[{"kind":"likely","dismissed":true,"suggestionReason":"","noneStays":false,"copies":[{"id":5},{"id":7}]}]}
            """;
        var (report, asked) = await Ask(body, index => index.DismissDuplicates([7], [5, 7], dismissed: true));
        Assert.Equal("""PUT /v1/libraries/a.sqlite/duplicates/different {"ids":[7],"others":[5,7],"dismissed":true}""", asked);
        Assert.Equal(3, report.Comparing);
        Assert.Equal(
            ["Same YouTube video: sameVideo 1", "Likely the same video: likely 5", "Same sound, different picture: likely 3", "Not duplicates: dismissed 5"],
            report.Sections().Select(section => section.Title + ": " + string.Join(", ", section.Groups.Select(group => group.Key))));

        var (older, _) = await Ask(Report, index => index.Duplicates());
        Assert.Null(older.Dismissed);
        Assert.Equal(0, older.Comparing);
        Assert.Equal(["Same YouTube video", "Likely the same video"], older.Sections().Select(section => section.Title));
        Assert.False(older.IsEmpty);
        Assert.False(new DuplicateReport { Dismissed = report.Dismissed }.IsEmpty);
        Assert.True(new DuplicateReport { Dismissed = [] }.IsEmpty);
    }

    [Fact]
    public async Task AnOlderServerIsNamed()
    {
        var error = await Assert.ThrowsAsync<StoreError>(
            () => Ask("""{"error":"That index request is not available."}""", index => index.Duplicates(), 404));
        Assert.Contains("older than the app", error.Message);
    }
}
