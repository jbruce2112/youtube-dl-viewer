using System.Globalization;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace YouTubeDLViewer;

public sealed class ParsedMetadata
{
    public string? VideoId { get; set; }

    public string? Title { get; set; }

    public string VideoDescription { get; set; } = "";

    public string Uploader { get; set; } = "";

    public string Channel { get; set; } = "";

    public string? UploadDate { get; set; }

    public double? Duration { get; set; }

    public string? WebpageUrl { get; set; }

    public string? Extractor { get; set; }

    public List<string> Tags { get; set; } = [];

    public long? ViewCount { get; set; }

    public string Playlist { get; set; } = "";
}

public static partial class Metadata
{
    public const int MaxDescriptionCharacters = 200_000;

    public static ParsedMetadata? Parse(byte[] data)
    {
        var payload = data;
        if (payload.Length >= 3 && payload[0] == 0xEF && payload[1] == 0xBB && payload[2] == 0xBF)
        {
            payload = payload[3..];
        }

        try
        {
            using var document = JsonDocument.Parse(payload);
            if (document.RootElement.ValueKind != JsonValueKind.Object)
            {
                return null;
            }

            var objectValue = document.RootElement;
            var tags = StringArray(Property(objectValue, "tags"));
            foreach (var category in StringArray(Property(objectValue, "categories")))
            {
                if (!tags.Contains(category, StringComparer.Ordinal))
                {
                    tags.Add(category);
                }
            }

            if (tags.Count > 100)
            {
                tags = tags.GetRange(0, 100);
            }

            var description = Capped(AsString(Property(objectValue, "description")) ?? "", MaxDescriptionCharacters);
            var playlist = Capped(
                AsString(Property(objectValue, "playlist_title"))
                    ?? AsString(Property(objectValue, "playlist"))
                    ?? AsString(Property(objectValue, "album"))
                    ?? "",
                500);

            return new ParsedMetadata
            {
                VideoId = CleanId(AsString(Property(objectValue, "id"))),
                Title = CappedOptional(AsString(Property(objectValue, "title")) ?? AsString(Property(objectValue, "fulltitle")), 1000),
                VideoDescription = description,
                Uploader = Capped(AsString(Property(objectValue, "uploader")) ?? AsString(Property(objectValue, "creator")) ?? "", 300),
                Channel = Capped(AsString(Property(objectValue, "channel")) ?? "", 300),
                UploadDate = NormalizeUploadDate(AsString(Property(objectValue, "upload_date"))),
                Duration = FiniteNonNegative(Property(objectValue, "duration")),
                WebpageUrl = Webpage(AsString(Property(objectValue, "webpage_url")) ?? AsString(Property(objectValue, "original_url"))),
                Extractor = CappedOptional(AsString(Property(objectValue, "extractor_key")) ?? AsString(Property(objectValue, "extractor")), 80),
                Tags = tags,
                ViewCount = NonNegativeInt(Property(objectValue, "view_count")),
                Playlist = playlist,
            };
        }
        catch (JsonException)
        {
            return null;
        }
    }

    public static string? VideoId(string filename)
    {
        var baseName = Path.GetFileNameWithoutExtension(filename);
        var match = IdPattern().Match(baseName);
        return match.Success ? match.Groups[1].Value : null;
    }

    public static string TitleFromFilename(string filename)
    {
        var baseName = Path.GetFileNameWithoutExtension(filename);
        var id = VideoId(filename);
        if (id != null)
        {
            var suffix = " [" + id + "]";
            if (baseName.EndsWith(suffix, StringComparison.Ordinal))
            {
                baseName = baseName[..^suffix.Length];
            }
        }

        var trimmed = baseName.Trim();
        return trimmed.Length == 0 ? filename : trimmed;
    }

    public static bool IsYouTubeExtractor(string? extractor)
    {
        if (string.IsNullOrEmpty(extractor))
        {
            return true;
        }

        return string.Compare(
            extractor,
            "youtube",
            CultureInfo.InvariantCulture,
            CompareOptions.IgnoreCase | CompareOptions.IgnoreNonSpace) == 0;
    }

    public static string PreferredChannel(string channel, string uploader) =>
        channel.Length > 0 ? channel : uploader;

    [GeneratedRegex(@"\[([0-9A-Za-z_-]{11})\]$", RegexOptions.CultureInvariant)]
    private static partial Regex IdPattern();

    private static JsonElement? Property(JsonElement objectValue, string name)
    {
        if (!objectValue.TryGetProperty(name, out var value) || value.ValueKind == JsonValueKind.Null)
        {
            return null;
        }

        return value;
    }

    private static string? AsString(JsonElement? value)
    {
        if (value is not JsonElement element)
        {
            return null;
        }

        switch (element.ValueKind)
        {
            case JsonValueKind.String:
                var text = element.GetString()?.Trim();
                return string.IsNullOrEmpty(text) ? null : text;
            case JsonValueKind.Number:
                if (element.TryGetInt64(out var integer))
                {
                    return integer.ToString(CultureInfo.InvariantCulture);
                }

                if (element.TryGetDouble(out var number) && double.IsFinite(number))
                {
                    if (number == Math.Round(number) && number >= long.MinValue && number <= long.MaxValue)
                    {
                        return ((long)number).ToString(CultureInfo.InvariantCulture);
                    }

                    return number.ToString(CultureInfo.InvariantCulture);
                }

                return null;
            default:
                return null;
        }
    }

    private static List<string> StringArray(JsonElement? value)
    {
        var result = new List<string>();
        if (value is not JsonElement element || element.ValueKind != JsonValueKind.Array)
        {
            return result;
        }

        foreach (var item in element.EnumerateArray())
        {
            var text = AsString(item);
            if (text == null || result.Contains(text, StringComparer.Ordinal))
            {
                continue;
            }

            result.Add(text);
        }

        return result;
    }

    private static double? FiniteNonNegative(JsonElement? value)
    {
        if (value is not JsonElement element)
        {
            return null;
        }

        double? number = element.ValueKind switch
        {
            JsonValueKind.Number when element.TryGetDouble(out var duration) => duration,
            JsonValueKind.String when double.TryParse(element.GetString(), NumberStyles.Float, CultureInfo.InvariantCulture, out var duration) => duration,
            _ => null,
        };
        if (number is not double parsed || !double.IsFinite(parsed) || parsed < 0)
        {
            return null;
        }

        return parsed;
    }

    private static long? NonNegativeInt(JsonElement? value)
    {
        if (value is not JsonElement element)
        {
            return null;
        }

        long? number = element.ValueKind switch
        {
            JsonValueKind.Number when element.TryGetInt64(out var count) => count,
            JsonValueKind.Number when element.TryGetDouble(out var count) && double.IsFinite(count) && count >= long.MinValue && count <= long.MaxValue => (long)count,
            JsonValueKind.String when long.TryParse(element.GetString(), NumberStyles.Integer, CultureInfo.InvariantCulture, out var count) => count,
            _ => null,
        };
        if (number is not long parsed || parsed < 0)
        {
            return null;
        }

        return parsed;
    }

    private static string? NormalizeUploadDate(string? raw)
    {
        if (raw == null)
        {
            return null;
        }

        var digits = new string(raw.Where(char.IsDigit).ToArray());
        return digits.Length == 8 ? digits : null;
    }

    private static string? Webpage(string? raw)
    {
        if (raw == null || !raw.Contains("://", StringComparison.Ordinal))
        {
            return null;
        }

        return raw;
    }

    private static string? CleanId(string? raw)
    {
        if (raw == null)
        {
            return null;
        }

        var trimmed = raw.Trim();
        if (trimmed.Length == 0 || trimmed.Length > 64 || trimmed.Any(char.IsWhiteSpace))
        {
            return null;
        }

        return trimmed;
    }

    private static string Capped(string text, int limit) => text.Length <= limit ? text : text[..limit];

    private static string? CappedOptional(string? text, int limit)
    {
        if (text == null)
        {
            return null;
        }

        var capped = Capped(text, limit);
        return capped.Length == 0 ? null : capped;
    }
}
