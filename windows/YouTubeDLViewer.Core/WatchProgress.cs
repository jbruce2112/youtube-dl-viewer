namespace YouTubeDLViewer;

public enum WatchStatus
{
    Unwatched,
    InProgress,
    Watched,
}

public enum WatchFilter
{
    All,
    Unfinished,
    InProgress,
    Watched,
}

public sealed record WatchProgress(WatchStatus Status, double Position, DateTime? UpdatedAt)
{
    public static WatchProgress Unwatched { get; } = new(WatchStatus.Unwatched, 0, null);

    /// <summary>Where Play should start. A finished video, or one that barely started, starts over.</summary>
    public double ResumePosition =>
        Status == WatchStatus.InProgress && Position >= WatchRules.MinimumProgress ? Position : 0;

    public string StatusToken => Status switch
    {
        WatchStatus.Unwatched => "unwatched",
        WatchStatus.InProgress => "inProgress",
        WatchStatus.Watched => "watched",
        _ => "unwatched",
    };

    public static WatchStatus ParseStatus(string? token) => token switch
    {
        "inProgress" => WatchStatus.InProgress,
        "watched" => WatchStatus.Watched,
        _ => WatchStatus.Unwatched,
    };
}

/// <summary>A mark made on the video that is in the player. Its later readings must not undo the mark.</summary>
/// <param name="AtEnd">The place it was marked at already counts as watched.</param>
public sealed record HeldMark(long Id, bool AtEnd)
{
    /// <summary>Playing on to the end still counts as watching it.</summary>
    public bool Drops(long id, WatchProgress reading) => id == Id && (AtEnd || reading.Status != WatchStatus.Watched);
}

public static class WatchRules
{
    /// <summary>Opening a file and quitting at once stays below this, so a finished video stays finished.</summary>
    public const double MinimumProgress = 8;

    /// <summary>Long videos also count as watched in the last few seconds, once that point is past 95%.</summary>
    public const double EndingWindow = 15;

    public const double EndingFraction = 0.95;

    /// <summary>
    /// Turns a player reading into stored progress.
    /// Returns null when the playhead is still in the opening seconds.
    /// </summary>
    public static WatchProgress? Record(double position, double? duration, DateTime? now = null)
    {
        if (!double.IsFinite(position) || position < MinimumProgress)
        {
            return null;
        }

        var at = now ?? DateTime.UtcNow;
        if (Finished(position, duration))
        {
            return new WatchProgress(WatchStatus.Watched, 0, at);
        }

        return new WatchProgress(WatchStatus.InProgress, position, at);
    }

    public static WatchProgress MarkWatched(DateTime? now = null) =>
        new(WatchStatus.Watched, 0, now ?? DateTime.UtcNow);

    public static WatchProgress MarkUnwatched(DateTime? now = null) =>
        new(WatchStatus.Unwatched, 0, now ?? DateTime.UtcNow);

    /// <summary>
    /// Whether a player that says it reached the end really did. It says the same when the server goes away mid-video.
    /// The last reading can be a few seconds old, so a short video gets more room than <see cref="Finished"/> gives it.
    /// </summary>
    public static bool ReachedEnd(double position, double? duration) =>
        duration is double length && double.IsFinite(length) && length > 0
            ? Finished(position, duration) || position >= length - 5
            : position > 0;

    public static bool Finished(double position, double? duration)
    {
        if (duration is not double length || !double.IsFinite(length) || length <= 1 || !double.IsFinite(position))
        {
            return false;
        }

        var threshold = Math.Max(length * EndingFraction, length - EndingWindow);
        return position >= threshold;
    }
}
