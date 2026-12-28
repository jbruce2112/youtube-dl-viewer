namespace YouTubeDLViewer;

public sealed class StoreError : Exception
{
    private const string Unavailable = "The index server isn't available.";

    public StoreError(string message) : base(message)
    {
    }

    /// <summary>The server could not be reached at all, as opposed to refusing one request.</summary>
    public bool IsServerUnavailable => Message == Unavailable;

    public static StoreError ServerUnavailable() => new(Unavailable);
}
