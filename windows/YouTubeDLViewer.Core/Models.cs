namespace YouTubeDLViewer;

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
    bool Cancelled,
    int? Withheld = null)
{
    /// <summary>
    /// <see cref="Withheld"/> videos are gone from the folder and were kept, because removing that many needs a person to agree.
    /// An empty folder is what an unmounted drive looks like, so the whole library is never offered for removal.
    /// </summary>
    public bool CanConfirmRemoval => Withheld > 0 && VideosFound > 0;
}

public sealed record ScanInfo(string? RootPath, DateTime? FinishedAt);

/// <summary>One cheap read of the shared index. Startup compares it with the snapshot and skips the full list when nothing changed.</summary>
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

public sealed class ScanSession
{
    private int _cancelled;

    public void Cancel() => Interlocked.Exchange(ref _cancelled, 1);

    public bool IsCancelled => Volatile.Read(ref _cancelled) != 0;
}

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

    /// <summary>False when the server could not read the file. Null when it has not read this version of it yet.</summary>
    public bool? Readable { get; init; }

    public string? VideoCodec { get; init; }

    public string? AudioCodec { get; init; }

    public int? Width { get; init; }

    public int? Height { get; init; }

    /// <summary>When yt-dlp says it fetched this video.</summary>
    public DateTime? DownloadedAt { get; init; }

    /// <summary>Set only when <see cref="DownloadedAt"/> is not known. The download was on this day or before it.</summary>
    public DateTime? DownloadedBy { get; init; }

    /// <summary>Null when nothing says when the video was downloaded.</summary>
    public string? DownloadedLabel =>
        DownloadedAt is { } at ? Format.IsoDay(at)
        : DownloadedBy is { } by ? Format.IsoDay(by) + " or earlier"
        : null;

    /// <summary>Null until the server has read the file, and for a file with no picture.</summary>
    public string? ResolutionLabel => Readable == true && VideoCodec != null ? MediaLabels.Picture(Width, Height) : null;

    /// <summary>The picture's codec, or the sound's when there is no picture. Null until the server has read the file.</summary>
    public string? CodecLabel => Readable switch
    {
        null => null,
        false => "Couldn't be read",
        _ when VideoCodec == null && AudioCodec != null => MediaLabels.Audio(AudioCodec) + " (sound only)",
        _ => MediaLabels.Video(VideoCodec),
    };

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

public sealed record TagFetchTarget(long Id, string VideoId, string WebpageUrl);

public sealed record SubjectCandidate(long Id, string Title, IReadOnlyList<string> Tags, string Fingerprint);

public sealed record SubjectAssignment(long Id, IReadOnlyList<string> Subjects);

public sealed record SubjectProgress(int Assigned, int Total);

internal sealed record FileFingerprint(
    long FileSize,
    double FileMTime,
    double InfoMTime,
    long InfoSize,
    int MetadataVersion);

internal sealed class IndexedFile
{
    public string Path { get; set; } = "";

    public string Filename { get; set; } = "";

    public string RelativeDirectory { get; set; } = "";

    public string Title { get; set; } = "";

    public string Ext { get; set; } = "";

    public long FileSize { get; set; }

    public double FileMTime { get; set; }

    public double InfoMTime { get; set; }

    public long InfoSize { get; set; }

    public double? Duration { get; set; }

    public string Uploader { get; set; } = "";

    public string Channel { get; set; } = "";

    public string? UploadDate { get; set; }

    public string VideoDescription { get; set; } = "";

    public string? VideoId { get; set; }

    public string? WebpageUrl { get; set; }

    public string? Extractor { get; set; }

    public List<string> Tags { get; set; } = [];

    public string Playlist { get; set; } = "";

    public long? ViewCount { get; set; }

    public string? ThumbnailPath { get; set; }

    public bool HasInfoJson { get; set; }

    public int MetadataVersion { get; set; }
}
