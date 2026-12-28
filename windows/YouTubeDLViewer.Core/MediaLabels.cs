namespace YouTubeDLViewer;

/// <summary>Names for what the server read from a file. They match the Mac app.</summary>
public static class MediaLabels
{
    private static readonly int[] Steps = [4320, 2160, 1440, 1080, 720, 480, 360, 240, 144];

    public static string Video(string? codec) => codec switch
    {
        null => "No video",
        "h264" => "H.264",
        "hevc" => "H.265",
        "av1" => "AV1",
        "vp9" => "VP9",
        "vp8" => "VP8",
        "mpeg4" => "MPEG-4",
        "mpeg2video" => "MPEG-2",
        "mpeg1video" => "MPEG-1",
        "unknown" => "Unknown",
        _ => codec.ToUpperInvariant(),
    };

    public static string Audio(string? codec) => codec switch
    {
        null => "No audio",
        "opus" => "Opus",
        "vorbis" => "Vorbis",
        "eac3" => "E-AC-3",
        "ac3" => "AC-3",
        "unknown" => "Unknown",
        _ => codec.ToUpperInvariant(),
    };

    /// <summary>
    /// The name YouTube would give this picture size. A wide film or a vertical video counts by its longer side,
    /// so 3840×1600 is 2160p and 1080×1920 is 1080p.
    /// </summary>
    public static string Resolution(int? width, int? height)
    {
        if (width is not > 0 || height is not > 0)
        {
            return "Unknown";
        }

        var lines = Math.Max(Math.Min(width.Value, height.Value), Math.Max(width.Value, height.Value) * 9 / 16.0);
        var step = Steps.FirstOrDefault(step => lines >= step * 0.95);
        return step == 0 ? "Below 144p" : $"{step}p";
    }

    /// <summary>The name and the exact size, such as "1080p (1920×1080)".</summary>
    public static string Picture(int? width, int? height) =>
        width == null || height == null ? "Unknown" : $"{Resolution(width, height)} ({width}×{height})";
}
