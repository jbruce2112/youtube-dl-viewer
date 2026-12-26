using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace YouTubeDLViewer;

/// <summary>
/// Talks to the index server. This process does not open the database.
/// </summary>
public sealed class RemoteIndex : IDisposable
{
    private readonly string _baseUrl;
    private readonly string _token;
    private readonly string _database;

    public RemoteIndex(string baseUrl, string token, string database)
    {
        _baseUrl = baseUrl.TrimEnd('/');
        _token = token;
        _database = database;
    }

    public void Dispose()
    {
    }

    public void Close()
    {
    }

    public IndexLibraryInfo Info() => Get<IndexLibraryInfo>(Library("info"));

    public IndexRevision IndexRevision() => Info().Revision;

    public IReadOnlyList<VideoListRow> List(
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

        var page = Get<IndexListPage>(Library("videos") + "?" + string.Join("&", query));
        return page.Rows.Select(row => row.ToRow()).ToList();
    }

    public VideoDetail? Detail(long id)
    {
        try
        {
            return Get<VideoDetail>(Library("videos/" + id.ToString(System.Globalization.CultureInfo.InvariantCulture)));
        }
        catch (StoreError ex) when (ex.Message == "That video is not in the index.")
        {
            return null;
        }
    }

    public void SetWatch(long videoId, WatchProgress progress)
    {
        Send(
            HttpMethod.Put,
            Library("videos/" + videoId.ToString(System.Globalization.CultureInfo.InvariantCulture) + "/watch"),
            new IndexWatchBody(progress.StatusToken, progress.Position, Unix(progress.UpdatedAt)));
    }

    public bool SetWatch(string path, WatchProgress progress)
    {
        var updated = Send<IndexUpdated>(
            HttpMethod.Put,
            Library("watch"),
            new IndexPathWatchBody(path, progress.StatusToken, progress.Position, Unix(progress.UpdatedAt)));
        return updated.Updated;
    }

    public void SetFavorite(long videoId, bool isFavorite)
    {
        Send(
            HttpMethod.Put,
            Library("videos/" + videoId.ToString(System.Globalization.CultureInfo.InvariantCulture) + "/favorite"),
            new IndexFavoriteBody(isFavorite));
    }

    public void RecordView(long videoId, DateTime? at = null)
    {
        Send(
            HttpMethod.Post,
            Library("videos/" + videoId.ToString(System.Globalization.CultureInfo.InvariantCulture) + "/view"),
            new IndexViewBody(Unix(at ?? DateTime.UtcNow) ?? 0));
    }

    public int Count() => Get<IndexCount>(Library("count")).Count;

    public int FavoriteCount() => Get<IndexCount>(Library("favorite-count")).Count;

    public int RecentCount() => Get<IndexCount>(Library("recent-count")).Count;

    public ScanInfo ScanInfo() => Info().Scan;

    public void RefreshLocalTags() => Send(HttpMethod.Post, Library("tags/refresh"), null);

    public IReadOnlyList<VideoCollection> SubjectCollections(int minimumSize = 0)
    {
        _ = minimumSize;
        return Get<List<VideoCollection>>(Library("collections"));
    }

    public IReadOnlyList<SavedComment>? Comments(string youtubeId)
    {
        var page = Get<IndexCommentPage>(Library("comments") + "?youtubeId=" + Uri.EscapeDataString(youtubeId));
        return page.Fetched ? page.Comments : null;
    }

    public IReadOnlyList<CommentArchiveEntry> ArchivedComments() =>
        Get<List<CommentArchiveEntry>>(Library("comments/archived"));

    public IndexGroupStatus StartGrouping() => Send<IndexGroupStatus>(HttpMethod.Post, Library("group"), null);

    public IndexGroupStatus StopGrouping() => Send<IndexGroupStatus>(HttpMethod.Post, Library("group/stop"), null);

    public IndexGroupStatus GroupingStatus() => Get<IndexGroupStatus>(Library("group"));

    public IndexScanStatus StartRescan(bool includeSubfolders) =>
        Send<IndexScanStatus>(HttpMethod.Post, Library("rescan"), new IndexRescanBody(includeSubfolders));

    public IndexScanStatus StopRescan() => Send<IndexScanStatus>(HttpMethod.Post, Library("rescan/stop"), null);

    public IndexScanStatus RescanStatus() => Get<IndexScanStatus>(Library("rescan"));

    private string Library(string suffix) => "/v1/libraries/" + Uri.EscapeDataString(_database) + "/" + suffix;

    private T Get<T>(string path) => Send<T>(HttpMethod.Get, path, null);

    private void Send(HttpMethod method, string path, object? body) => Send<IndexAck>(method, path, body);

    private T Send<T>(HttpMethod method, string path, object? body)
    {
        using var request = new HttpRequestMessage(method, _baseUrl + path);
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", _token);
        request.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
        if (body != null)
        {
            request.Content = new StringContent(JsonSerializer.Serialize(body, IndexJson.Options), Encoding.UTF8, "application/json");
        }

        try
        {
            using var response = IndexJson.Http.Send(request);
            var payload = response.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult();
            if (!response.IsSuccessStatusCode)
            {
                var message = "The index server returned " + (int)response.StatusCode + ".";
                try
                {
                    var error = JsonSerializer.Deserialize<IndexErrorBody>(payload, IndexJson.Options);
                    if (!string.IsNullOrWhiteSpace(error?.Error))
                    {
                        message = error.Error;
                    }
                }
                catch (JsonException)
                {
                }

                throw new StoreError(message);
            }

            if (typeof(T) == typeof(IndexAck) && payload.Length == 0)
            {
                return (T)(object)new IndexAck(true);
            }

            return JsonSerializer.Deserialize<T>(payload, IndexJson.Options)
                ?? throw new StoreError("The index server sent a response that could not be read.");
        }
        catch (StoreError)
        {
            throw;
        }
        catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException or IOException)
        {
            throw new StoreError("The index server isn't available.");
        }
    }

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
    public static AppDataCatalog Catalog(string baseUrl, string token)
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, baseUrl.TrimEnd('/') + "/v1/catalog");
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
        request.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
        try
        {
            using var response = IndexJson.Http.Send(request);
            var payload = response.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult();
            if (!response.IsSuccessStatusCode)
            {
                throw new StoreError("The index server returned " + (int)response.StatusCode + ".");
            }

            return JsonSerializer.Deserialize<AppDataCatalog>(payload, IndexJson.Options)
                ?? new AppDataCatalog();
        }
        catch (StoreError)
        {
            throw;
        }
        catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException or IOException)
        {
            throw new StoreError("The index server isn't available.");
        }
    }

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
    bool KeyConfigured);

public sealed record IndexScanStatus(bool Running, ScanProgress? Progress, ScanSummary? Summary, string? Error);

file sealed record IndexAck(bool Ok);

file sealed record IndexErrorBody(string Error);

file sealed record IndexCount(int Count);

file sealed record IndexUpdated(bool Updated);

file sealed record IndexFavoriteBody(bool IsFavorite);

file sealed record IndexViewBody(double ViewedAt);

file sealed record IndexWatchBody(string Status, double Position, double? UpdatedAt);

file sealed record IndexPathWatchBody(string Path, string Status, double Position, double? UpdatedAt);

file sealed record IndexRescanBody(bool IncludeSubfolders);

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

file static class IndexJson
{
    public static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(180) };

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
