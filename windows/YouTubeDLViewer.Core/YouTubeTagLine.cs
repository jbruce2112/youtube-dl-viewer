using System.Text.Json;

namespace YouTubeDLViewer;

/// <summary>One line of <c>yt-dlp --print '%(id)s\t%(tags)j'</c>.</summary>
public static class YouTubeTagLine
{
    public readonly record struct Parsed(string Id, IReadOnlyList<string> Tags);

    public static Parsed? Parse(string line)
    {
        var tab = line.IndexOf('\t');
        if (tab < 0)
        {
            return null;
        }

        var id = line[..tab].Trim();
        if (id.Length == 0)
        {
            return null;
        }

        var raw = line[(tab + 1)..].Trim();
        if (raw.Length == 0 || raw == "NA" || raw == "null" || raw == "None")
        {
            return new Parsed(id, []);
        }

        try
        {
            using var document = JsonDocument.Parse(raw);
            var json = document.RootElement;
            if (json.ValueKind == JsonValueKind.Null)
            {
                return new Parsed(id, []);
            }

            if (json.ValueKind != JsonValueKind.Array)
            {
                return null;
            }

            var tags = new List<string>();
            foreach (var item in json.EnumerateArray())
            {
                if (item.ValueKind == JsonValueKind.String && item.GetString() is string text)
                {
                    tags.Add(text);
                }
            }

            return new Parsed(id, tags);
        }
        catch (JsonException)
        {
            return null;
        }
    }

    public static bool IsPermanentFailure(string stderr)
    {
        var text = stderr.ToLowerInvariant();
        string[] markers =
        [
            "video unavailable",
            "private video",
            "has been removed",
            "removed by the uploader",
            "has been terminated",
            "this video is unavailable",
        ];
        return markers.Any(marker => text.Contains(marker, StringComparison.Ordinal));
    }
}
