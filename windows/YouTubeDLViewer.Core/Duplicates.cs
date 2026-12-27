using System.Globalization;

namespace YouTubeDLViewer;

/// <summary>One file in a group of duplicates, with everything the comparison shows. The server leaves out what it does not know.</summary>
public sealed class DuplicateCopy
{
    public long Id { get; set; }
    public string Path { get; set; } = "";
    public string Title { get; set; } = "";
    public string Channel { get; set; } = "";
    public string YoutubeID { get; set; } = "";

    /// <summary><c>yyyyMMdd</c></summary>
    public string? UploadDate { get; set; }
    public double? Duration { get; set; }
    public long FileSize { get; set; }

    /// <summary>Null until the server has read the streams. False when it could not.</summary>
    public bool? Readable { get; set; }
    public string? VideoCodec { get; set; }
    public string? AudioCodec { get; set; }
    public int? Width { get; set; }
    public int? Height { get; set; }

    /// <summary>Null when YouTube has not been asked.</summary>
    public bool? GoneFromYouTube { get; set; }
    public bool HasInfoJSON { get; set; }
    public bool HasThumbnail { get; set; }
    public WatchStatus WatchStatus { get; set; }
    public double WatchPosition { get; set; }
    public bool IsFavorite { get; set; }

    /// <summary>The user plans to delete this file.</summary>
    public bool IsMarked { get; set; }

    public bool IsSoundOnly => Readable == true && VideoCodec == null && AudioCodec != null;
    public string VideoLabel => Readable == true ? CodecLabel(VideoCodec, "No video") : UnreadLabel;
    public string AudioLabel => Readable == true ? CodecLabel(AudioCodec, "No audio") : UnreadLabel;

    /// <summary>The name and the exact size, such as "1080p (1920×1080)".</summary>
    public string ResolutionLabel => Readable != true
        ? UnreadLabel
        : Width is int width && Height is int height ? $"{PictureName(width, height)} ({width}×{height})" : "Unknown";

    /// <summary>Picture and sound together, over the whole file.</summary>
    public string BitrateLabel
    {
        get
        {
            if (Duration is not double length || !double.IsFinite(length) || length <= 0)
            {
                return "Unknown";
            }

            var bitrate = FileSize * 8 / length;
            return bitrate < 1_000_000
                ? Math.Round(bitrate / 1000, MidpointRounding.AwayFromZero).ToString("0", CultureInfo.InvariantCulture) + " kbps"
                : (bitrate / 1_000_000).ToString("0.0", CultureInfo.InvariantCulture) + " Mbps";
        }
    }

    public string WatchedLabel => WatchStatus switch
    {
        WatchStatus.InProgress => "Up to " + Format.Duration(WatchPosition),
        WatchStatus.Watched => "Watched",
        _ => "Unwatched",
    };

    private string UnreadLabel => Readable == false ? "Couldn't be read" : "Not read yet";

    private static string CodecLabel(string? codec, string none) => codec switch
    {
        null => none,
        "h264" => "H.264",
        "hevc" => "H.265",
        "mpeg4" => "MPEG-4",
        "mpeg2video" => "MPEG-2",
        "mpeg1video" => "MPEG-1",
        "opus" => "Opus",
        "vorbis" => "Vorbis",
        "eac3" => "E-AC-3",
        "ac3" => "AC-3",
        "unknown" => "Unknown",
        _ => codec.ToUpperInvariant(),
    };

    /// <summary>The name YouTube would give this picture size. A wide film or a vertical video counts by its longer side.</summary>
    private static string PictureName(int width, int height)
    {
        if (width <= 0 || height <= 0)
        {
            return "Unknown";
        }

        var lines = Math.Max(Math.Min(width, height), Math.Max(width, height) * 9.0 / 16);
        foreach (var step in (int[])[4320, 2160, 1440, 1080, 720, 480, 360, 240, 144])
        {
            if (lines >= step * 0.95)
            {
                return step.ToString(CultureInfo.InvariantCulture) + "p";
            }
        }

        return "Below 144p";
    }
}

public sealed class DuplicateGroup
{
    /// <summary><c>sameVideo</c> when every copy has the same YouTube id, or <c>likely</c> for nearly the same title and length.</summary>
    public string Kind { get; set; } = "";

    /// <summary>The suggested copy comes first.</summary>
    public List<DuplicateCopy> Copies { get; set; } = [];
    public string SuggestionReason { get; set; } = "";

    /// <summary>Why a person should look before deleting anything. Null when the suggestion can be taken as it is.</summary>
    public string? Caution { get; set; }

    /// <summary>Every copy is marked, and no other file has the YouTube id of one of them.</summary>
    public bool NoneStays { get; set; }

    /// <summary>
    /// What the server found in the picture and sound of likely copies, such as <c>soundOnly</c>.
    /// Null for the same YouTube video, and from an older server.
    /// </summary>
    public string? Match { get; set; }

    /// <summary>The user said that these are different videos.</summary>
    public bool Dismissed { get; set; }

    public bool IsSameVideo => Kind == "sameVideo";

    public bool IsSoundOnly => Match == "soundOnly";

    /// <summary>Stays the same when the suggestion changes.</summary>
    public string Key => (Dismissed ? "dismissed" : Kind) + " " + Copies.Select(copy => copy.Id).DefaultIfEmpty().Min().ToString(CultureInfo.InvariantCulture);
}

public sealed class DuplicateReport
{
    public List<DuplicateGroup> Groups { get; set; } = [];

    /// <summary>Videos the user said are different, which are left out of <see cref="Groups"/>. Null from an older server.</summary>
    public List<DuplicateGroup>? Dismissed { get; set; }

    /// <summary>Videos whose picture and sound the server has yet to compare.</summary>
    public int Comparing { get; set; }

    public bool IsEmpty => Groups.Count == 0 && Dismissed is not { Count: > 0 };

    /// <summary>The list, in order. The last two sections are only there when they hold something.</summary>
    public IReadOnlyList<(string Title, IReadOnlyList<DuplicateGroup> Groups)> Sections()
    {
        var sections = new List<(string, IReadOnlyList<DuplicateGroup>)>
        {
            ("Same YouTube video", Groups.Where(group => group.IsSameVideo).ToList()),
            ("Likely the same video", Groups.Where(group => !group.IsSameVideo && !group.IsSoundOnly).ToList()),
        };
        if (Groups.Where(group => !group.IsSameVideo && group.IsSoundOnly).ToList() is { Count: > 0 } soundOnly)
        {
            sections.Add(("Same sound, different picture", soundOnly));
        }

        if (Dismissed is { Count: > 0 } dismissed)
        {
            sections.Add(("Not duplicates", dismissed));
        }

        return sections;
    }

    /// <summary>A copy can be in two groups and still counts once.</summary>
    public IReadOnlyList<DuplicateCopy> MarkedCopies() =>
        Groups.SelectMany(group => group.Copies).Where(copy => copy.IsMarked).DistinctBy(copy => copy.Id).ToList();

    /// <summary>
    /// Every extra copy that can be marked without a closer look. Groups where a choice was already made are left alone.
    /// </summary>
    public IReadOnlyList<long> SuggestedExtras() =>
        Groups.Where(group => group.IsSameVideo && group.Caution == null && !group.Copies.Any(copy => copy.IsMarked))
            .SelectMany(group => group.Copies.Skip(1).Select(copy => copy.Id))
            .ToList();
}

/// <summary>The files of every marked copy, with paths for the machine that holds the archive. Deleting is left to the user.</summary>
public sealed class DuplicateFileList
{
    /// <summary>The archive folder as that machine sees it. Null until it is set, when the server runs in a container.</summary>
    public string? ArchiveFolder { get; set; }

    /// <summary>The folder the server itself reads, which can be a path inside a container.</summary>
    public string ServerFolder { get; set; } = "";
    public int Videos { get; set; }
    public int Files { get; set; }
    public long Bytes { get; set; }

    /// <summary>One path on each line.</summary>
    public string Paths { get; set; } = "";

    /// <summary>One <c>rm</c> command on each line, quoted for a shell.</summary>
    public string Commands { get; set; } = "";

    /// <summary>Marked videos of which no copy would be left.</summary>
    public List<string> Losing { get; set; } = [];

    /// <summary>Marked videos that were left out of the list, and why.</summary>
    public List<string> Skipped { get; set; } = [];

    /// <summary>Paths from inside the container would not exist in a shell on the server.</summary>
    public bool CanCopy => ArchiveFolder != null && Files > 0;
}

/// <summary>How many files the server has read. Until it has read a copy, its resolution and codecs are not known.</summary>
public sealed class MediaReadingStatus
{
    public int Videos { get; set; }
    public int MediaPending { get; set; }
    public bool MediaReading { get; set; }

    /// <summary>False when the server has no ffprobe.</summary>
    public bool MediaReaderInstalled { get; set; } = true;

    public string Label
    {
        get
        {
            if (!MediaReaderInstalled)
            {
                return "Install ffmpeg on the index server to compare resolution and codecs.";
            }

            var count = Format.Decimal(Videos - MediaPending) + " of " + Format.Decimal(Videos);
            return MediaReading
                ? $"The server is reading resolution and codecs · {count} files"
                : $"The server has read {count} files. Rescan to read the rest.";
        }
    }
}
