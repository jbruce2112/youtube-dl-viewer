using System.Text.Json;

namespace YouTubeDLViewer;

/// <summary>Where VLC is in a file, from the <c>status.json</c> of its web interface.</summary>
public sealed record VlcStatus(string Filename, double Position, double? Duration)
{
    /// <summary>Null while VLC has no file open, or when the answer is something else.</summary>
    public static VlcStatus? Parse(byte[] json)
    {
        try
        {
            using var document = JsonDocument.Parse(json);
            var root = document.RootElement;
            if (Member(Member(Member(root, "information"), "category"), "meta") is not { } meta
                || Member(meta, "filename") is not { ValueKind: JsonValueKind.String } filename
                || Member(root, "time") is not { ValueKind: JsonValueKind.Number } time)
            {
                return null;
            }

            var length = Member(root, "length") is { ValueKind: JsonValueKind.Number } value ? value.GetDouble() : 0;
            return new VlcStatus(filename.GetString() ?? "", time.GetDouble(), length > 0 ? length : null);
        }
        catch (JsonException)
        {
            return null;
        }
    }

    // VLC writes an empty object as an empty list.
    private static JsonElement? Member(JsonElement? element, string name) =>
        element is { ValueKind: JsonValueKind.Object } value && value.TryGetProperty(name, out var member) ? member : null;
}
