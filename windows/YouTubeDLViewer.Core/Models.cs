namespace YouTubeDLViewer;

public sealed record VideoListRow(
    long Id,
    string Path,
    string Filename,
    string Title,
    string Uploader,
    string Channel,
    string? UploadDate,
    double FileMTime,
    double? Duration,
    long FileSize,
    string? VideoId,
    string? WebpageUrl,
    WatchStatus WatchStatus,
    double WatchPosition,
    bool IsFavorite,
    string? ThumbnailPath,
    double ViewedAt);

public sealed record ScanProgress(
    int SeenEntries,
    int VideosFound,
    int Updated,
    int Unchanged,
    string CurrentFile,
    bool WroteRows)
{
    public static ScanProgress Empty { get; } = new(0, 0, 0, 0, "", false);
}

public sealed record ScanSummary(
    int VideosFound,
    int Updated,
    int Unchanged,
    int Removed,
    int IoErrors,
    bool Pruned,
    bool Cancelled);

public sealed record ScanInfo(string? RootPath, DateTime? FinishedAt);

/// <summary>One cheap read of the library on the server. Startup compares it with the snapshot and skips the full list when nothing changed.</summary>
public sealed record IndexRevision(
    int VideoCount,
    int FavoriteCount,
    int RecentCount,
    double NewestIndexedAt,
    double NewestWatchUpdate,
    double NewestFavoriteUpdate,
    double NewestRecentView,
    double NewestAssignment,
    double NewestTagFetch,
    double NewestCommentFetch = 0,
    int CommentCount = 0,
    double NewestThumbnailFetch = 0)
{
    /// <summary>Stable across launches. Clients store it where they used to store the database file size.</summary>
    public long Stamp
    {
        get
        {
            ulong hash = 0xcbf29ce484222325UL;
            void Mix(ulong value)
            {
                hash ^= value;
                hash *= 0x100000001b3UL;
            }

            Mix((ulong)VideoCount);
            Mix((ulong)FavoriteCount);
            Mix((ulong)RecentCount);
            Mix(BitConverter.DoubleToUInt64Bits(NewestIndexedAt));
            Mix(BitConverter.DoubleToUInt64Bits(NewestWatchUpdate));
            Mix(BitConverter.DoubleToUInt64Bits(NewestFavoriteUpdate));
            Mix(BitConverter.DoubleToUInt64Bits(NewestRecentView));
            Mix(BitConverter.DoubleToUInt64Bits(NewestAssignment));
            Mix(BitConverter.DoubleToUInt64Bits(NewestTagFetch));
            Mix(BitConverter.DoubleToUInt64Bits(NewestCommentFetch));
            Mix((ulong)CommentCount);
            Mix(BitConverter.DoubleToUInt64Bits(NewestThumbnailFetch));
            return unchecked((long)hash);
        }
    }
}

public sealed record SavedComment(string Id, string Author, string Text, int LikeCount, double? PublishedAt);

public sealed record CommentArchiveEntry(string Id, string Title, string Channel, string WebpageUrl, int CommentCount);

public sealed record DetailSubject(string Tag, string Name);

/// <summary>One video. The server leaves out what it does not know, so those members are not required.</summary>
public sealed record VideoDetail
{
    public required long Id { get; init; }

    public required string Path { get; init; }

    public required string Filename { get; init; }

    public required string RelativeDirectory { get; init; }

    public required string Title { get; init; }

    public required string Ext { get; init; }

    public required long FileSize { get; init; }

    public required DateTime FileModified { get; init; }

    public double? Duration { get; init; }

    public required string Uploader { get; init; }

    public required string Channel { get; init; }

    public string? UploadDate { get; init; }

    public required string VideoDescription { get; init; }

    public string? VideoId { get; init; }

    public string? WebpageUrl { get; init; }

    public string? Extractor { get; init; }

    public required IReadOnlyList<string> Tags { get; init; }

    /// <summary>Model subjects for this video. A capsule opens the collection when that subject is listed.</summary>
    public required IReadOnlyList<DetailSubject> Subjects { get; init; }

    public required string Playlist { get; init; }

    public long? ViewCount { get; init; }

    public string? ThumbnailPath { get; init; }

    public required bool HasInfoJson { get; init; }

    public WatchStatus WatchStatus { get; set; }

    public double WatchPosition { get; set; }

    public bool IsFavorite { get; set; }

    public double ResumePosition => new WatchProgress(WatchStatus, WatchPosition, null).ResumePosition;

    public double? ProgressFraction => WatchStatus switch
    {
        WatchStatus.Unwatched => null,
        WatchStatus.Watched => 1,
        WatchStatus.InProgress when Duration is double length && length > 0 => Math.Min(Math.Max(WatchPosition / length, 0), 1),
        _ => null,
    };
}

public sealed record VideoCollection(string Tag, string Name, int Count)
{
    public string Id => Tag;
}
