using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace YouTubeDLViewer;

/// <summary>
/// Asks the index server for one library. This process does not open the database.
/// Every request is awaited, so the window keeps working while the server answers, and every failure is a <see cref="StoreError"/>.
/// </summary>
public sealed partial class RemoteIndex
{
    private readonly string _baseUrl;
    private readonly string _token;
    private readonly string _database;

    public RemoteIndex(string baseUrl, string token, string database)
    {
        _baseUrl = baseUrl;
        _token = token;
        _database = database;
    }

    public Task<IndexLibraryInfo> Info() => Get<IndexLibraryInfo>("info");

    public async Task<IReadOnlyList<VideoListRow>> List(
        string matching,
        SearchScope scope,
        WatchFilter watch = WatchFilter.All,
        string? collection = null,
        bool favoritesOnly = false,
        bool recentOnly = false)
    {
        var query = new List<string>
        {
            "q=" + Uri.EscapeDataString(matching),
            "scope=" + ScopeToken(scope),
            "watch=" + FilterToken(watch),
        };
        if (favoritesOnly)
        {
            query.Add("favorites=1");
        }

        if (recentOnly)
        {
            query.Add("recent=1");
        }

        if (!string.IsNullOrEmpty(collection))
        {
            query.Add("collection=" + Uri.EscapeDataString(collection));
        }

        var page = await Get<IndexListPage>("videos?" + string.Join("&", query)).ConfigureAwait(false);
        return page.Rows.Select(row => row.ToRow()).ToList();
    }

    public async Task<VideoDetail?> Detail(long id)
    {
        try
        {
            return await Get<VideoDetail>(Video(id)).ConfigureAwait(false);
        }
        catch (StoreError ex) when (ex.Message == "That video is not in the index.")
        {
            return null;
        }
    }

    /// <summary>What the server stored, or null from a server that does not say.</summary>
    public async Task<StoredWatch?> SetWatch(long videoId, WatchProgress progress)
    {
        var answer = await Send<IndexAck>(
            HttpMethod.Put,
            Video(videoId) + "/watch",
            new IndexWatchBody(
                progress.StatusToken,
                progress.Position,
                Unix(progress.UpdatedAt),
                // It can arrive long after the video was there. The server then keeps what another device stored since.
                progress.UpdatedAt is { } at ? Math.Max(0, (DateTime.UtcNow - at.ToUniversalTime()).TotalSeconds) : null)).ConfigureAwait(false);
        return answer.Watch;
    }

    public Task SetFavorite(long videoId, bool isFavorite) =>
        Send<IndexAck>(HttpMethod.Put, Video(videoId) + "/favorite", new IndexFavoriteBody(isFavorite));

    public Task RecordView(long videoId, DateTime at) =>
        Send<IndexAck>(HttpMethod.Post, Video(videoId) + "/view", new IndexViewBody(Unix(at) ?? 0));

    /// <summary>An address that plays this video. libVLC cannot send the token, so the ticket in the address stands in for it.</summary>
    public async Task<string> PlaybackUrl(long videoId)
    {
        var ticket = await Send<IndexMediaTicket>(HttpMethod.Post, Video(videoId) + "/ticket", null).ConfigureAwait(false);
        return NetworkPlayback.MediaUrl(_baseUrl, ticket.Ticket);
    }

    public Task<byte[]> Thumbnail(long videoId) =>
        IndexHttp.Send(_baseUrl, _token, HttpMethod.Get, Library(Video(videoId) + "/thumbnail"), null);

    public async Task<IReadOnlyList<VideoCollection>> SubjectCollections() =>
        await Get<List<VideoCollection>>("collections").ConfigureAwait(false);

    /// <summary>Null when nobody has asked YouTube for this video's comments yet.</summary>
    public async Task<IReadOnlyList<SavedComment>?> Comments(string youtubeId)
    {
        var page = await Get<IndexCommentPage>("comments?youtubeId=" + Uri.EscapeDataString(youtubeId)).ConfigureAwait(false);
        return page.Fetched ? page.Comments : null;
    }

    public Task<IndexGroupStatus> StartGrouping() => Send<IndexGroupStatus>(HttpMethod.Post, "group", null);

    /// <summary>Pauses for 7 days. Only the end of the pause or <see cref="ResumeGrouping"/> starts it again.</summary>
    public Task<IndexGroupStatus> PauseGrouping() => ChangeGroupingPause("group/pause");

    public Task<IndexGroupStatus> ResumeGrouping() => ChangeGroupingPause("group/resume");

    public Task<IndexGroupStatus> GroupingStatus() => Get<IndexGroupStatus>("group");

    public Task<YouTubeStatus> YouTubeStatus() => YouTube(HttpMethod.Get, "youtube");

    /// <summary>Also ends a pause early.</summary>
    public Task<YouTubeStatus> StartYouTube() => YouTube(HttpMethod.Post, "youtube/start");

    /// <summary>Pauses for 7 days. An older server stops until it restarts.</summary>
    public Task<YouTubeStatus> PauseYouTube() => YouTube(HttpMethod.Post, "youtube/stop");

    /// <summary>Asks YouTube about this video before the others that are waiting.</summary>
    public Task<YouTubeStatus> FetchFirst(string youtubeId) => YouTube(HttpMethod.Post, "youtube/first", new IndexYouTubeId(youtubeId));

    /// <param name="confirmedRemovals">The number of missing videos someone agreed to remove, from <see cref="ScanSummary.Withheld"/>.</param>
    public Task<IndexScanStatus> StartRescan(int? confirmedRemovals = null) =>
        Send<IndexScanStatus>(HttpMethod.Post, "rescan", new IndexRescanBody(true, confirmedRemovals));

    public Task<IndexScanStatus> StopRescan() => Send<IndexScanStatus>(HttpMethod.Post, "rescan/stop", null);

    public Task<IndexScanStatus> RescanStatus() => Get<IndexScanStatus>("rescan");

    public async Task<LibraryStats> Stats()
    {
        try
        {
            return await Get<LibraryStats>("stats").ConfigureAwait(false);
        }
        catch (StoreError ex) when (ex.Message == "That index request is not available.")
        {
            throw new StoreError("This index server is older than the app. Update it to see the library status.");
        }
    }

    /// <summary>How far the server is with the thumbnails it makes itself, and the ones it made after a moment.</summary>
    /// <param name="after">The <see cref="FrameStatus.Newest"/> of the last answer, or zero for all of them.</param>
    public Task<FrameStatus> Frames(double after) =>
        Get<FrameStatus>("thumbnails/frames?after=" + after.ToString("R", System.Globalization.CultureInfo.InvariantCulture));

    private async Task<IndexGroupStatus> ChangeGroupingPause(string suffix)
    {
        try
        {
            return await Send<IndexGroupStatus>(HttpMethod.Post, suffix, null).ConfigureAwait(false);
        }
        catch (StoreError ex) when (ex.Message == "That index request is not available.")
        {
            throw new StoreError("This index server is older than the app. Update it to pause grouping.");
        }
    }

    private async Task<YouTubeStatus> YouTube(HttpMethod method, string suffix, object? body = null)
    {
        try
        {
            return await Send<YouTubeStatus>(method, suffix, body).ConfigureAwait(false);
        }
        catch (StoreError ex) when (ex.Message == "That index request is not available.")
        {
            throw new StoreError("This index server is older than the app. Update it to fetch tags and comments.");
        }
    }

    private static string Video(long id) => "videos/" + id.ToString(System.Globalization.CultureInfo.InvariantCulture);

    private string Library(string suffix) => "/v1/libraries/" + Uri.EscapeDataString(_database) + "/" + suffix;

    private Task<T> Get<T>(string suffix) => Send<T>(HttpMethod.Get, suffix, null);

    private Task<T> Send<T>(HttpMethod method, string suffix, object? body) =>
        IndexHttp.Value<T>(_baseUrl, _token, method, Library(suffix), body);

    private static string ScopeToken(SearchScope scope) => scope switch
    {
        SearchScope.Filename => "filename",
        SearchScope.Metadata => "metadata",
        _ => "all",
    };

    private static string FilterToken(WatchFilter watch) => watch switch
    {
        WatchFilter.Unfinished => "unfinished",
        WatchFilter.InProgress => "inProgress",
        WatchFilter.Watched => "watched",
        _ => "all",
    };

    private static double? Unix(DateTime? at)
    {
        if (at == null)
        {
            return null;
        }

        var utc = at.Value.Kind switch
        {
            DateTimeKind.Local => at.Value.ToUniversalTime(),
            DateTimeKind.Utc => at.Value,
            _ => DateTime.SpecifyKind(at.Value, DateTimeKind.Utc),
        };
        return (utc - DateTime.UnixEpoch).TotalSeconds;
    }
}

public static class IndexDirectory
{
    public static Task<AppDataCatalog> Catalog(string baseUrl, string token) =>
        IndexHttp.Value<AppDataCatalog>(baseUrl, token, HttpMethod.Get, "/v1/catalog", null);

    public static string SnapshotKey(string baseUrl, string database) =>
        "index://" + baseUrl.Trim() + " " + database;
}

public sealed record IndexLibraryInfo(
    string ArchivePath,
    string Database,
    string? PlaybackURL,
    IndexRevision Revision,
    ScanInfo Scan,
    bool KeyConfigured);

public sealed record IndexGroupStatus(
    bool Running,
    int Assigned,
    int Total,
    string? Note,
    string? Detail,
    bool KeyConfigured,
    double? PausedUntil = null)
{
    /// <summary>The server's note only says that everything went well.</summary>
    public bool IsSettled => Note?.StartsWith("Subjects saved.", StringComparison.Ordinal) == true;
}

public sealed record IndexScanStatus(bool Running, ScanProgress? Progress, ScanSummary? Summary, string? Error);

/// <summary>The thumbnails that the server makes from video files, and the files it found with sound and no picture.</summary>
/// <param name="Failed">Files that could not be read since the server started.</param>
/// <param name="Ready">The thumbnails made since the moment that was asked about.</param>
/// <param name="Newest">When the newest thumbnail was made.</param>
public sealed record FrameStatus(
    bool Running,
    int Completed,
    int Total,
    int Made,
    int Failed,
    string? Note,
    IReadOnlyList<long>? SoundOnly,
    IReadOnlyList<ThumbnailReady>? Ready = null,
    double Newest = 0)
{
    public bool HasProblem => Note != null || Failed > 0;

    /// <summary>One line for when the server is idle. Null when it made nothing and nothing went wrong.</summary>
    public string? IdleNote
    {
        get
        {
            if (Note != null)
            {
                return Note;
            }

            var made = Made > 0 ? $"The server made {Made} {(Made == 1 ? "thumbnail" : "thumbnails")} from video files." : "";
            var failed = Failed > 0 ? $"{Failed} {(Failed == 1 ? "video" : "videos")} could not be read." : "";
            return (made + " " + failed).Trim() is { Length: > 0 } note ? note : null;
        }
    }
}

/// <summary>How far the server is with the tags, comments and thumbnails it gets from YouTube.</summary>
/// <param name="Current">The YouTube id being asked about now.</param>
/// <param name="PausedUntil">When a pause ends, in seconds since 1970. Null when fetching is not paused.</param>
/// <param name="Finished">The latest videos, oldest first.</param>
public sealed record YouTubeStatus(
    bool Running,
    int Completed,
    int Total,
    string? Current,
    string? Note,
    bool NeedsAttention,
    double? PausedUntil,
    IReadOnlyList<YouTubeFinished>? Finished);

public sealed record YouTubeFinished(
    [property: JsonPropertyName("youtubeID")] string YoutubeId,
    double At,
    IReadOnlyList<ThumbnailReady>? Thumbnails = null);

/// <summary>A video that has a thumbnail now.</summary>
public sealed record ThumbnailReady(long Id, string ThumbnailPath);

/// <summary>The line that takes the place of a job's progress while it is paused, with the day where this PC is.</summary>
public static class PauseNote
{
    public static string Grouping(double until) => "Grouping paused until " + Day(until);

    public static string YouTube(double until) => "YouTube fetch paused until " + Day(until);

    private static string Day(double until) =>
        DateTime.UnixEpoch.AddSeconds(until).ToLocalTime().ToString("MMM d", System.Globalization.CultureInfo.CurrentCulture);
}

file sealed record IndexYouTubeId([property: JsonPropertyName("youtubeID")] string YoutubeId);

file sealed record IndexAck(bool Ok, StoredWatch? Watch = null);

file sealed record IndexErrorBody(string Error);

file sealed record IndexMediaTicket(string Ticket);

file sealed record IndexFavoriteBody(bool IsFavorite);

file sealed record IndexViewBody(double ViewedAt);

/// <param name="Age">How many seconds ago the video was there, because the clocks of this PC and the server can differ.</param>
file sealed record IndexWatchBody(string Status, double Position, double? UpdatedAt, double? Age);

/// <summary>A rescan always includes subfolders. Older servers refuse a request that does not say so.</summary>
file sealed record IndexRescanBody(
    bool IncludeSubfolders,
    [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] int? ConfirmedRemovals);

file sealed class IndexCommentPage
{
    public bool Fetched { get; set; }

    public List<SavedComment> Comments { get; set; } = [];
}

file sealed class IndexListPage
{
    public List<IndexListRow> Rows { get; set; } = [];
}

file sealed class IndexListRow
{
    public long Id { get; set; }
    public string Path { get; set; } = "";
    public string Filename { get; set; } = "";
    public string Title { get; set; } = "";
    public string Channel { get; set; } = "";
    public double DateSort { get; set; }
    public double DurationSort { get; set; }
    public long SizeSort { get; set; }
    public string? VideoId { get; set; }
    public string? WebpageUrl { get; set; }
    public string WatchStatus { get; set; } = "";
    public double WatchPosition { get; set; }
    public bool IsFavorite { get; set; }
    public string? ThumbnailPath { get; set; }
    public double ViewedSort { get; set; }

    public VideoListRow ToRow() => new(
        Id,
        Path,
        Filename,
        Title,
        "",
        Channel,
        null,
        DateSort,
        DurationSort >= 0 ? DurationSort : null,
        SizeSort,
        VideoId,
        WebpageUrl,
        WatchProgress.ParseStatus(WatchStatus),
        WatchPosition,
        IsFavorite,
        ThumbnailPath,
        ViewedSort);
}

file static class IndexHttp
{
    // A machine that is switched off never answers, and Windows would wait 21 seconds to say so.
    private static readonly HttpClient Http = new(new SocketsHttpHandler { ConnectTimeout = TimeSpan.FromSeconds(8) })
    {
        Timeout = TimeSpan.FromSeconds(180),
    };

    public static async Task<T> Value<T>(string baseUrl, string token, HttpMethod method, string path, object? body)
    {
        var payload = await Send(baseUrl, token, method, path, body).ConfigureAwait(false);
        try
        {
            return JsonSerializer.Deserialize<T>(payload, IndexJson.Options) ?? throw new JsonException();
        }
        catch (JsonException)
        {
            throw new StoreError("The index server sent a response that could not be read.");
        }
    }

    public static async Task<byte[]> Send(string baseUrl, string token, HttpMethod method, string path, object? body)
    {
        if (!Uri.TryCreate(baseUrl.TrimEnd('/') + path, UriKind.Absolute, out var url)
            || (url.Scheme != Uri.UriSchemeHttp && url.Scheme != Uri.UriSchemeHttps))
        {
            throw new StoreError("The index server address is not a URL.");
        }

        using var request = new HttpRequestMessage(method, url);
        request.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
        if (body != null)
        {
            request.Content = new StringContent(JsonSerializer.Serialize(body, IndexJson.Options), Encoding.UTF8, "application/json");
        }

        try
        {
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
            using var response = await Http.SendAsync(request).ConfigureAwait(false);
            var payload = await response.Content.ReadAsByteArrayAsync().ConfigureAwait(false);
            return response.IsSuccessStatusCode ? payload : throw new StoreError(Problem(payload, (int)response.StatusCode));
        }
        catch (FormatException)
        {
            throw new StoreError("The access token has characters that can't be sent.");
        }
        catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException or IOException)
        {
            throw StoreError.ServerUnavailable();
        }
    }

    private static string Problem(byte[] payload, int status)
    {
        try
        {
            var error = JsonSerializer.Deserialize<IndexErrorBody>(payload, IndexJson.Options)?.Error;
            if (!string.IsNullOrWhiteSpace(error))
            {
                return error;
            }
        }
        catch (JsonException)
        {
        }

        return "The index server returned " + status + ".";
    }
}

file static class IndexJson
{
    public static readonly JsonSerializerOptions Options = Create();

    private static JsonSerializerOptions Create()
    {
        var options = new JsonSerializerOptions
        {
            PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
            PropertyNameCaseInsensitive = true,
        };
        options.Converters.Add(new UnixDateTimeConverter());
        options.Converters.Add(new UnixNullableDateTimeConverter());
        options.Converters.Add(new WatchStatusConverter());
        return options;
    }
}

file sealed class WatchStatusConverter : JsonConverter<WatchStatus>
{
    public override WatchStatus Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        if (reader.TokenType == JsonTokenType.String)
        {
            return WatchProgress.ParseStatus(reader.GetString());
        }

        return WatchStatus.Unwatched;
    }

    public override void Write(Utf8JsonWriter writer, WatchStatus value, JsonSerializerOptions options)
    {
        writer.WriteStringValue(new WatchProgress(value, 0, null).StatusToken);
    }
}

file sealed class UnixDateTimeConverter : JsonConverter<DateTime>
{
    public override DateTime Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        if (reader.TokenType == JsonTokenType.Number && reader.TryGetDouble(out var seconds))
        {
            return DateTime.UnixEpoch.AddSeconds(seconds);
        }

        if (reader.TokenType == JsonTokenType.String && reader.GetString() is string text && double.TryParse(text, out var parsed))
        {
            return DateTime.UnixEpoch.AddSeconds(parsed);
        }

        return DateTime.UnixEpoch;
    }

    public override void Write(Utf8JsonWriter writer, DateTime value, JsonSerializerOptions options)
    {
        var utc = value.Kind == DateTimeKind.Local ? value.ToUniversalTime() : value;
        writer.WriteNumberValue((utc - DateTime.UnixEpoch).TotalSeconds);
    }
}

file sealed class UnixNullableDateTimeConverter : JsonConverter<DateTime?>
{
    public override DateTime? Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        if (reader.TokenType == JsonTokenType.Null)
        {
            return null;
        }

        if (reader.TokenType == JsonTokenType.Number && reader.TryGetDouble(out var seconds))
        {
            return DateTime.UnixEpoch.AddSeconds(seconds);
        }

        return null;
    }

    public override void Write(Utf8JsonWriter writer, DateTime? value, JsonSerializerOptions options)
    {
        if (value == null)
        {
            writer.WriteNullValue();
            return;
        }

        var utc = value.Value.Kind == DateTimeKind.Local ? value.Value.ToUniversalTime() : value.Value;
        writer.WriteNumberValue((utc - DateTime.UnixEpoch).TotalSeconds);
    }
}
