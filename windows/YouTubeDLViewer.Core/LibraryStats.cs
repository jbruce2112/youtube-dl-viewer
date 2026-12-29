using System.Globalization;
using System.Text.Json.Serialization;

namespace YouTubeDLViewer;

/// <summary>Figures about one whole library. The index server works these out from the catalog.</summary>
public sealed class LibraryStats
{
    /// <summary>One slice of a breakdown, such as a codec or a channel.</summary>
    public sealed record Share(string Name, int Videos, long Bytes);

    /// <param name="Month"><c>yyyy-MM</c></param>
    public sealed record MonthCount(string Month, int Videos);

    public sealed record Item(long Id, string Title);

    /// <summary>Files that share one YouTube id. <c>ExtraBytes</c> is the size of every copy except the largest.</summary>
    public sealed record Duplicate(string YoutubeID, IReadOnlyList<Item> Copies, long ExtraBytes);

    /// <summary>The server's daily copies of this library's database. The server decides what is late, so the app only shows it.</summary>
    /// <param name="LastCopy">When the newest daily copy was made. Null before the first one.</param>
    /// <param name="FailedAt">When the latest try was made, if it failed.</param>
    /// <param name="Overdue">No copy was made in time, and no failure says why.</param>
    public sealed record BackupReport(DateTime? LastCopy = null, DateTime? FailedAt = null, string? Failure = null, bool Overdue = false)
    {
        [JsonIgnore]
        public string Line => LastCopy is { } copy ? "Last backup: " + Format.FileTimestamp(copy) : "No backup yet";

        /// <summary>Null when all is well.</summary>
        [JsonIgnore]
        public string? Warning => FailedAt is { } failed
            ? $"The backup on {Format.FileTimestamp(failed)} failed.{(Failure == null ? "" : " " + Failure)} The server will try again."
            : Overdue ? "The daily backup is late. The server's log may say why." : null;
    }

    public int Videos { get; set; }
    public long Bytes { get; set; }

    /// <summary>Running time of every video whose length is known.</summary>
    public double TotalSeconds { get; set; }
    public int UnknownLengths { get; set; }
    public double WatchedSeconds { get; set; }
    public int WatchedVideos { get; set; }
    public int InProgressVideos { get; set; }

    public List<Share> VideoCodecs { get; set; } = [];
    public List<Share> AudioCodecs { get; set; } = [];
    public List<Share> Resolutions { get; set; } = [];

    /// <summary>Files whose codecs have not been read yet.</summary>
    public int MediaPending { get; set; }
    public bool MediaReading { get; set; }

    /// <summary>False when the server has no ffprobe.</summary>
    public bool MediaReaderInstalled { get; set; } = true;

    /// <summary>The largest channels, biggest first.</summary>
    public List<Share> Channels { get; set; } = [];
    public int ChannelCount { get; set; }
    public long? FreeBytes { get; set; }
    public long? VolumeBytes { get; set; }

    public int WithComments { get; set; }
    public int CommentsChecked { get; set; }
    public int WithTags { get; set; }
    public int WithSubjects { get; set; }

    public int DownloadedThumbnails { get; set; }
    public int ServerThumbnails { get; set; }
    public int SidecarThumbnails { get; set; }
    public int MissingThumbnails { get; set; }

    /// <summary>Files with no thumbnail and no picture to make one from. Null from a server that does not count them.</summary>
    public int? SoundOnlyWithoutThumbnail { get; set; }

    public List<Duplicate> Duplicates { get; set; } = [];
    public int DuplicateFiles { get; set; }
    public long DuplicateBytes { get; set; }
    public List<Item> Gone { get; set; } = [];
    public int WithYouTubeID { get; set; }
    public int AvailabilityChecked { get; set; }
    public List<Item> Unreadable { get; set; } = [];

    public DateTime? LastScan { get; set; }

    /// <summary>Null from a server that does not report its backups.</summary>
    public BackupReport? Backup { get; set; }

    /// <summary>The last 24 months, oldest first, including empty ones.</summary>
    public List<MonthCount> AddedByMonth { get; set; } = [];

    public static double Fraction(double part, double whole) =>
        whole > 0 ? Math.Clamp(part / whole, 0, 1) : 0;

    /// <summary>Whole percent. A few videos never read as 0%, and a few missing ones never read as 100%.</summary>
    public static string Percent(double part, double whole)
    {
        var value = Fraction(part, whole) * 100;
        return value switch
        {
            > 0 and < 1 => "<1%",
            > 99 and < 100 => "99%",
            _ => Math.Round(value, MidpointRounding.AwayFromZero).ToString("0", CultureInfo.InvariantCulture) + "%",
        };
    }

    /// <summary>Whole hours for a long total, minutes for a short one.</summary>
    public static string Hours(double seconds)
    {
        var minutes = (long)Math.Round(Math.Max(seconds, 0) / 60, MidpointRounding.AwayFromZero);
        if (minutes < 60)
        {
            return minutes == 1 ? "1 minute" : $"{minutes} minutes";
        }

        var hours = (long)Math.Round(minutes / 60.0, MidpointRounding.AwayFromZero);
        return hours == 1 ? "1 hour" : Format.Decimal(hours) + " hours";
    }
}
