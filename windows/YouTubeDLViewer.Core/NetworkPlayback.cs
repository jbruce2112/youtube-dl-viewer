namespace YouTubeDLViewer;

/// <summary>How the app plays a video that the index server streams.</summary>
public static class NetworkPlayback
{
    /// <summary>One second. That is libVLC's usual network buffer.</summary>
    public const string NetworkCachingOption = ":network-caching=1000";

    public static string MediaUrl(string baseUrl, string ticket) => baseUrl.TrimEnd('/') + "/v1/media/" + ticket;

    /// <summary>libVLC opens the video here, so it does not load the beginning first.</summary>
    public static string StartOption(double seconds) =>
        ":start-time=" + seconds.ToString("0.###", System.Globalization.CultureInfo.InvariantCulture);
}
