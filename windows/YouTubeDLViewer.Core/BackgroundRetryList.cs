using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace YouTubeDLViewer;

/// <summary>
/// Local reminder of grouping work that failed for a reason that will not change on the next launch.
/// The file lives on this PC. It is not written into the shared index.
/// </summary>
public sealed class BackgroundRetryList
{
    public const double Week = 7 * 24 * 60 * 60;
    public const double Day = 24 * 60 * 60;

    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
    };

    private readonly object _gate = new();

    [JsonPropertyName("nextRetryByKey")]
    public Dictionary<string, double> NextRetryByKey { get; set; } = [];

    public static string DefaultPath => Path.Combine(AppDataStore.DefaultRoot(), "grouping-retry.json");

    public static BackgroundRetryList Load(string path)
    {
        try
        {
            if (!File.Exists(path))
            {
                return new BackgroundRetryList();
            }

            var list = JsonSerializer.Deserialize<BackgroundRetryList>(File.ReadAllBytes(path), JsonOptions)
                ?? new BackgroundRetryList();
            list.NextRetryByKey ??= [];
            return list;
        }
        catch (Exception ex) when (ex is IOException or JsonException or UnauthorizedAccessException)
        {
            return new BackgroundRetryList();
        }
    }

    public void Write(string path)
    {
        Dictionary<string, double> ordered;
        lock (_gate)
        {
            ordered = NextRetryByKey
                .OrderBy(pair => pair.Key, StringComparer.Ordinal)
                .ToDictionary(pair => pair.Key, pair => pair.Value, StringComparer.Ordinal);
        }

        var directory = Path.GetDirectoryName(path);
        if (string.IsNullOrEmpty(directory))
        {
            return;
        }

        try
        {
            Directory.CreateDirectory(directory);
            var temporary = path + ".tmp";
            var payload = new BackgroundRetryList { NextRetryByKey = ordered };
            File.WriteAllBytes(temporary, JsonSerializer.SerializeToUtf8Bytes(payload, JsonOptions));
            File.Move(temporary, path, overwrite: true);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException)
        {
            try
            {
                if (File.Exists(path + ".tmp"))
                {
                    File.Delete(path + ".tmp");
                }
            }
            catch (IOException)
            {
            }
        }
    }

    public bool IsWaiting(string key, DateTime? now = null)
    {
        lock (_gate)
        {
            return NextRetryByKey.TryGetValue(key, out var until) && until > Unix(now ?? DateTime.UtcNow);
        }
    }

    public HashSet<string> DueKeys(DateTime? now = null)
    {
        var instant = Unix(now ?? DateTime.UtcNow);
        lock (_gate)
        {
            return NextRetryByKey
                .Where(pair => pair.Value <= instant)
                .Select(pair => pair.Key)
                .ToHashSet(StringComparer.Ordinal);
        }
    }

    /// <summary>Seconds until the soonest parked key. Null when the list is empty. Zero when a key is already due.</summary>
    public double? WaitSeconds(DateTime? now = null)
    {
        lock (_gate)
        {
            if (NextRetryByKey.Count == 0)
            {
                return null;
            }

            var soonest = NextRetryByKey.Values.Min();
            return Math.Max(0, soonest - Unix(now ?? DateTime.UtcNow));
        }
    }

    public void Park(string key, DateTime? now = null, double interval = Week)
    {
        lock (_gate)
        {
            NextRetryByKey[key] = Unix(now ?? DateTime.UtcNow) + interval;
        }
    }

    public void Clear(string key)
    {
        lock (_gate)
        {
            NextRetryByKey.Remove(key);
        }
    }

    private static double Unix(DateTime at)
    {
        var utc = at.Kind switch
        {
            DateTimeKind.Local => at.ToUniversalTime(),
            DateTimeKind.Utc => at,
            _ => DateTime.SpecifyKind(at, DateTimeKind.Utc),
        };
        return (utc - DateTime.UnixEpoch).TotalSeconds;
    }
}
