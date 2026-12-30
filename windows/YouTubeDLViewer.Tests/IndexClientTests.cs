using System.Net;
using System.Text;

namespace YouTubeDLViewer.Tests;

public class IndexClientTests
{
    /// <summary>Answers each request with what <paramref name="answer"/> returns for "METHOD /path".</summary>
    private static (string Url, List<string> Asked, HttpListener Listener) Serve(Func<string, (int Status, string Body)> answer)
    {
        for (var attempt = 0; ; attempt++)
        {
            var url = $"http://127.0.0.1:{Random.Shared.Next(20000, 60000)}";
            var listener = new HttpListener();
            listener.Prefixes.Add(url + "/");
            try
            {
                listener.Start();
            }
            catch (HttpListenerException) when (attempt < 20)
            {
                continue;
            }

            var asked = new List<string>();
            _ = Task.Run(async () =>
            {
                while (listener.IsListening)
                {
                    var context = await listener.GetContextAsync();
                    using var reader = new StreamReader(context.Request.InputStream);
                    var request = context.Request.HttpMethod + " " + context.Request.RawUrl;
                    asked.Add((request + " " + await reader.ReadToEndAsync()).Trim());
                    var (status, body) = answer(request);
                    context.Response.StatusCode = status;
                    context.Response.Close(Encoding.UTF8.GetBytes(body), willBlock: true);
                }
            });
            return (url, asked, listener);
        }
    }

    [Theory]
    [InlineData("""{"videos":3}""", null, null)]
    [InlineData("""{"videos":3,"backup":{"overdue":false}}""", "No backup yet", null)]
    [InlineData("""{"videos":3,"backup":{"overdue":false,"lastCopy":1800000000}}""", "Last backup: ", null)]
    [InlineData("""{"videos":3,"backup":{"overdue":true,"lastCopy":1800000000}}""", "Last backup: ", "The daily backup is late.")]
    [InlineData("""{"videos":3,"backup":{"overdue":false,"lastCopy":1800000000,"failedAt":1800086400,"failure":"The disk is full."}}""",
        "Last backup: ", "failed. The disk is full. The server will try again.")]
    public async Task StatusTellsAboutTheBackupsAServerReports(string body, string? line, string? warning)
    {
        var (url, _, listener) = Serve(_ => (200, body));
        using (listener)
        {
            var stats = await new RemoteIndex(url, "token", "a.sqlite").Stats();
            Assert.Equal(3, stats.Videos);
            Assert.Equal(line == null, stats.Backup == null);
            Assert.StartsWith(line ?? "", stats.Backup?.Line ?? "");
            Assert.Equal(warning == null, stats.Backup?.Warning == null);
            Assert.Contains(warning ?? "", stats.Backup?.Warning ?? "");
        }
    }

    [Fact]
    public async Task DetailsWithoutADateOrDurationStillLoad()
    {
        // The server leaves out what it does not know.
        const string body = """
            {"channel":"","ext":"mkv","fileModified":1798402241.5,"fileSize":10,"filename":"a.mkv","hasInfoJSON":false,
             "id":7,"isFavorite":false,"path":"/archive/a.mkv","playlist":"","readable":true,"relativeDirectory":"",
             "subjects":[],"tags":[],"title":"A","uploader":"","videoDescription":"","watchPosition":0,"watchStatus":"unwatched"}
            """;
        var (url, _, listener) = Serve(_ => (200, body));
        using (listener)
        {
            var detail = await new RemoteIndex(url, "token", "a.sqlite").Detail(7);
            Assert.NotNull(detail);
            Assert.Equal("A", detail.Title);
            Assert.Null(detail.Duration);
            Assert.Null(detail.UploadDate);
            Assert.Null(detail.ThumbnailPath);
        }
    }

    [Fact]
    public async Task PlaybackAsksForAnAddressAndWatchIsStoredById()
    {
        var answer = """{"ok":true,"watch":{"before":50.5,"after":100}}""";
        var (url, asked, listener) = Serve(request => (200, request.EndsWith("/ticket") ? """{"ticket":"abc"}""" : answer));
        using (listener)
        {
            var index = new RemoteIndex(url, "token", "a.sqlite");
            Assert.Equal(url + "/v1/media/abc", await index.PlaybackUrl(7));
            var progress = new WatchProgress(WatchStatus.InProgress, 42.5, DateTime.UnixEpoch.AddSeconds(100));
            Assert.Equal(new StoredWatch(50.5, 100), await index.SetWatch(7, progress));
            Assert.Equal("POST /v1/libraries/a.sqlite/videos/7/ticket", asked[0]);
            Assert.StartsWith(
                """PUT /v1/libraries/a.sqlite/videos/7/watch {"status":"inProgress","position":42.5,"updatedAt":100,"age":""",
                asked[1]);
            // 1970 is a long time ago.
            Assert.True(double.Parse(asked[1].Split("\"age\":")[1].TrimEnd('}'), System.Globalization.CultureInfo.InvariantCulture) > 1e9);
            // An older server.
            answer = """{"ok":true}""";
            Assert.Null(await index.SetWatch(7, progress));
        }
    }

    [Fact]
    public async Task ARescanIncludesSubfoldersAndTheConfirmedNumber()
    {
        var (url, asked, listener) = Serve(_ => (200, """
              {"running":false,"summary":{"videosFound":5,"updated":0,"unchanged":5,"removed":0,"ioErrors":0,
               "pruned":false,"cancelled":false,"withheld":12}}
              """));
        using (listener)
        {
            var index = new RemoteIndex(url, "token", "a.sqlite");
            var status = await index.StartRescan();
            Assert.True(status.Summary?.CanConfirmRemoval);
            await index.StartRescan(status.Summary?.Withheld);
            Assert.Equal("""POST /v1/libraries/a.sqlite/rescan {"includeSubfolders":true}""", asked[0]);
            Assert.Equal("""POST /v1/libraries/a.sqlite/rescan {"includeSubfolders":true,"confirmedRemovals":12}""", asked[1]);
        }
    }

    [Fact]
    public async Task APauseSaysWhenItEnds()
    {
        const string youTube = """
            {"running":false,"completed":3,"total":9,"note":"x","needsAttention":true,"pausedUntil":1798977600.5,
             "finished":[{"youtubeID":"abc","at":5.5,"thumbnails":[{"id":1,"thumbnailPath":"a.jpg"}]}]}
            """;
        const string group = """{"running":false,"assigned":1,"total":2,"keyConfigured":true,"pausedUntil":1798977600}""";
        var (url, asked, listener) = Serve(request => (200, request.Contains("youtube") ? youTube : group));
        using (listener)
        {
            var index = new RemoteIndex(url, "token", "a.sqlite");
            Assert.Equal(1798977600, (await index.PauseGrouping()).PausedUntil);
            await index.ResumeGrouping();
            var status = await index.PauseYouTube();
            Assert.Equal(1798977600.5, status.PausedUntil);
            Assert.Null(status.Current);
            var finished = Assert.Single(status.Finished!);
            Assert.Equal(("abc", 5.5), (finished.YoutubeId, finished.At));
            Assert.Equal(new ThumbnailReady(1, "a.jpg"), Assert.Single(finished.Thumbnails!));
            await index.StartYouTube();
            await index.FetchFirst("abc");
            Assert.Equal(
                ["group/pause", "group/resume", "youtube/stop", "youtube/start", "youtube/first {\"youtubeID\":\"abc\"}"],
                asked.Select(line => line.Replace("POST /v1/libraries/a.sqlite/", "")));
        }
    }

    [Fact]
    public void WorkThatWentWellNeedsNoAttention()
    {
        var group = new IndexGroupStatus(false, 5, 5, "Subjects saved. 1 video is waiting for tags.", null, true);
        Assert.True(group.IsSettled);
        Assert.False((group with { Note = "xAI didn't answer." }).IsSettled);
        var frames = new FrameStatus(false, 0, 0, 1, 0, null, null);
        Assert.False(frames.HasProblem);
        Assert.Equal("The server made 1 thumbnail from video files.", frames.IdleNote);
        Assert.Null((frames with { Made = 0 }).IdleNote);
        Assert.True((frames with { Failed = 2 }).HasProblem);
    }

    [Fact]
    public async Task AServerFromBeforeThePauseSaysSo()
    {
        var (url, _, listener) = Serve(request => request.Contains("pause")
            ? (404, """{"error":"That index request is not available."}""")
            : (200, """{"running":true,"assigned":1,"total":2,"keyConfigured":true}"""));
        using (listener)
        {
            var index = new RemoteIndex(url, "token", "a.sqlite");
            Assert.Null((await index.GroupingStatus()).PausedUntil);
            Assert.Contains("older than the app", (await Assert.ThrowsAsync<StoreError>(index.PauseGrouping)).Message);
        }
    }

    [Fact]
    public async Task EveryFailureIsAStoreError()
    {
        var answers = new Queue<(int, string)>([(401, """{"error":"The token is wrong."}"""), (500, "oops"), (200, "not json")]);
        var (url, _, listener) = Serve(_ => answers.Dequeue());
        var index = new RemoteIndex(url, "token", "a.sqlite");
        using (listener)
        {
            Assert.Equal("The token is wrong.", (await Assert.ThrowsAsync<StoreError>(index.Info)).Message);
            Assert.Equal("The index server returned 500.", (await Assert.ThrowsAsync<StoreError>(index.Info)).Message);
            Assert.False((await Assert.ThrowsAsync<StoreError>(index.Info)).IsServerUnavailable);
        }

        Assert.True((await Assert.ThrowsAsync<StoreError>(index.Info)).IsServerUnavailable);
        Assert.False((await Assert.ThrowsAsync<StoreError>(new RemoteIndex("server", "token", "a").Info)).IsServerUnavailable);
        Assert.False((await Assert.ThrowsAsync<StoreError>(new RemoteIndex(url, "to\nken", "a").Info)).IsServerUnavailable);
    }

    [Fact]
    public void AnEndBeforeTheEndIsNotAFinishedVideo()
    {
        Assert.False(WatchRules.ReachedEnd(300, 1200));
        Assert.True(WatchRules.ReachedEnd(1195, 1200));
        Assert.True(WatchRules.ReachedEnd(16, 20));
        Assert.True(WatchRules.ReachedEnd(3, null));
        Assert.False(WatchRules.ReachedEnd(0, null));
    }
}
