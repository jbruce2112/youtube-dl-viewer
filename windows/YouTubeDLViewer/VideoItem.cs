using System.ComponentModel;

namespace YouTubeDLViewer;

public sealed class VideoItem : INotifyPropertyChanged
{
    public VideoItem(VideoListRow row)
    {
        Row = row;
        Id = row.Id;
        IndexedPath = row.Path;
        Title = string.IsNullOrWhiteSpace(row.Title) ? row.Filename : row.Title;
        Channel = string.IsNullOrEmpty(row.Channel)
            ? (string.IsNullOrEmpty(row.Uploader) ? row.Filename : row.Uploader)
            : row.Channel;
        var date = DisplayFormat.SortDate(row.UploadDate, row.FileMTime);
        DateLabel = date.Label;
        DateSort = date.Time;
        DurationLabel = DisplayFormat.Duration(row.Duration);
        DurationSort = row.Duration ?? -1;
        SizeLabel = DisplayFormat.Bytes(row.FileSize);
        SizeSort = row.FileSize;
        WebpageUrl = row.WebpageUrl;
        Thumbnail = ThumbnailImages.Key(row.Id, row.ThumbnailPath);
        ViewedAt = row.ViewedAt;
        Filename = row.Filename;
        ApplyWatch(row.WatchStatus, row.WatchPosition, row.IsFavorite);
    }

    /// <summary>What the server listed, with the watch state shown now.</summary>
    public VideoListRow Row { get; private set; }

    public long Id { get; }
    public string IndexedPath { get; }
    public string Filename { get; }
    public string Title { get; }
    public string Channel { get; }
    public string DateLabel { get; }
    public double DateSort { get; }
    public string DurationLabel { get; }
    public double DurationSort { get; }
    public string SizeLabel { get; }
    public long SizeSort { get; }
    public string? WebpageUrl { get; }
    public string? Thumbnail { get; private set; }
    public double ViewedAt { get; }

    /// <summary>What a screen reader calls the row.</summary>
    public override string ToString() => Title;

    public WatchStatus WatchStatus { get; private set; }
    public double WatchPosition { get; private set; }
    public bool IsFavorite { get; private set; }

    public string ProgressLabel => WatchStatus switch
    {
        WatchStatus.Unwatched => "—",
        WatchStatus.Watched => "✓",
        _ => DisplayFormat.Duration(WatchPosition),
    };

    public string WatchHint => WatchStatus switch
    {
        WatchStatus.Watched => "Watched",
        WatchStatus.InProgress => "Stopped at " + DisplayFormat.Duration(WatchPosition),
        _ => "Not watched",
    };

    public Microsoft.UI.Xaml.Visibility CheckVisibility =>
        WatchStatus == WatchStatus.Watched ? Microsoft.UI.Xaml.Visibility.Visible : Microsoft.UI.Xaml.Visibility.Collapsed;

    public Microsoft.UI.Xaml.Visibility StoppedVisibility =>
        WatchStatus == WatchStatus.InProgress ? Microsoft.UI.Xaml.Visibility.Visible : Microsoft.UI.Xaml.Visibility.Collapsed;

    public Microsoft.UI.Xaml.Visibility BarVisibility =>
        WatchStatus == WatchStatus.InProgress && ProgressFraction is not null
            ? Microsoft.UI.Xaml.Visibility.Visible
            : Microsoft.UI.Xaml.Visibility.Collapsed;

    public Microsoft.UI.Xaml.Visibility HeartVisibility =>
        IsFavorite ? Microsoft.UI.Xaml.Visibility.Visible : Microsoft.UI.Xaml.Visibility.Collapsed;

    public Microsoft.UI.Xaml.Visibility DurationVisibility =>
        DurationLabel == "—" ? Microsoft.UI.Xaml.Visibility.Collapsed : Microsoft.UI.Xaml.Visibility.Visible;

    public double BarValue => (ProgressFraction ?? 0) * 100;

    public bool IsSelected { get; private set; }

    public Microsoft.UI.Xaml.Media.Brush CardFill => IsSelected ? SelectedFill : ClearFill;

    public Microsoft.UI.Xaml.Media.Brush CardEdge => IsSelected
        ? (Microsoft.UI.Xaml.Media.Brush)Microsoft.UI.Xaml.Application.Current.Resources["AccentFillColorDefaultBrush"]
        : ClearFill;

    private static readonly Microsoft.UI.Xaml.Media.SolidColorBrush SelectedFill =
        new(Windows.UI.Color.FromArgb(40, 0, 120, 215));

    private static readonly Microsoft.UI.Xaml.Media.SolidColorBrush ClearFill =
        new(Windows.UI.Color.FromArgb(0, 0, 0, 0));

    public double ProgressSort => WatchStatus switch
    {
        WatchStatus.Unwatched => 0,
        WatchStatus.Watched => 3,
        _ => DurationSort > 0 ? 1 + Math.Min(WatchPosition / DurationSort, 0.999) : 1,
    };

    public double? ProgressFraction => WatchStatus switch
    {
        WatchStatus.Unwatched => null,
        WatchStatus.Watched => 1,
        _ => DurationSort > 0 ? Math.Clamp(WatchPosition / DurationSort, 0, 1) : null,
    };

    public double ResumePosition =>
        new WatchProgress(WatchStatus, WatchPosition, null).ResumePosition;

    public event PropertyChangedEventHandler? PropertyChanged;

    public void ApplyWatch(WatchStatus status, double position, bool favorite)
    {
        Row = Row with { WatchStatus = status, WatchPosition = position, IsFavorite = favorite };
        WatchStatus = status;
        WatchPosition = position;
        IsFavorite = favorite;
        Raise(nameof(WatchStatus));
        Raise(nameof(WatchPosition));
        Raise(nameof(IsFavorite));
        Raise(nameof(ProgressLabel));
        Raise(nameof(WatchHint));
        Raise(nameof(CheckVisibility));
        Raise(nameof(StoppedVisibility));
        Raise(nameof(BarVisibility));
        Raise(nameof(HeartVisibility));
        Raise(nameof(BarValue));
        Raise(nameof(ProgressSort));
        Raise(nameof(ProgressFraction));
        Raise(nameof(ResumePosition));
    }

    /// <summary>The server has another thumbnail for this video now.</summary>
    public void ApplyThumbnail(string path)
    {
        Row = Row with { ThumbnailPath = path };
        Thumbnail = ThumbnailImages.Key(Id, path);
        Raise(nameof(Thumbnail));
    }

    public void SetSelected(bool selected)
    {
        if (IsSelected == selected)
        {
            return;
        }

        IsSelected = selected;
        Raise(nameof(IsSelected));
        Raise(nameof(CardFill));
        Raise(nameof(CardEdge));
    }

    /// <summary>Behind the thumbnail, so it shows when there is none: a note for a sound-only file, or a film strip.</summary>
    public string Glyph => _soundOnly ? "\uE8D6" : "\uE8B2";

    private bool _soundOnly;

    public void SetSoundOnly(bool soundOnly)
    {
        if (_soundOnly != soundOnly)
        {
            _soundOnly = soundOnly;
            Raise(nameof(Glyph));
        }
    }

    private void Raise(string name) =>
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
}

public enum SortColumn
{
    Date,
    Title,
    Channel,
    Duration,
    Size,
    Progress,
}

/// <summary>List labels. Upload dates sort as noon UTC so the published day does not shift.</summary>
public static class DisplayFormat
{
    public static string Duration(double? seconds)
    {
        if (seconds is not double value || !double.IsFinite(value) || value < 0)
        {
            return "—";
        }

        var total = (int)Math.Round(value);
        var hours = total / 3600;
        var minutes = total % 3600 / 60;
        var secs = total % 60;
        return hours > 0
            ? $"{hours}:{minutes:00}:{secs:00}"
            : $"{minutes}:{secs:00}";
    }

    public static string Bytes(long count)
    {
        if (count < 1000)
        {
            return count == 1 ? "1 byte" : $"{count:N0} bytes";
        }

        string[] units = ["KB", "MB", "GB", "TB"];
        double value = count;
        var unit = -1;
        while (value >= 1000 && unit < units.Length - 1)
        {
            value /= 1000;
            unit++;
        }

        return $"{value:0.#} {units[unit]}";
    }

    public static string Decimal(long value) => value.ToString("N0");

    public static string Elapsed(double seconds)
    {
        if (seconds < 10)
        {
            return $"{seconds:0.0}s";
        }

        if (seconds < 60)
        {
            return $"{Math.Round(seconds):0}s";
        }

        var whole = (int)Math.Round(seconds);
        var minutes = whole / 60;
        var secs = whole % 60;
        if (minutes < 60)
        {
            return $"{minutes}m {secs}s";
        }

        return $"{minutes / 60}h {minutes % 60}m";
    }

    public readonly record struct SortedDate(double Time, string Label, bool IsUploadDate);

    public static SortedDate SortDate(string? uploadDate, double fileMTime)
    {
        if (uploadDate != null && IsoDay(uploadDate) is string label && UtcNoon(uploadDate) is double noon)
        {
            return new SortedDate(noon, label, true);
        }

        var modified = DateTimeOffset.FromUnixTimeSeconds((long)fileMTime).LocalDateTime;
        return new SortedDate(fileMTime, modified.ToString("yyyy-MM-dd"), false);
    }

    public static string? IsoDay(string uploadDate)
    {
        if (uploadDate.Length != 8 || !uploadDate.All(char.IsDigit))
        {
            return null;
        }

        return $"{uploadDate[..4]}-{uploadDate[4..6]}-{uploadDate[6..8]}";
    }

    private static double? UtcNoon(string uploadDate)
    {
        if (!int.TryParse(uploadDate[..4], out var year)
            || !int.TryParse(uploadDate[4..6], out var month)
            || !int.TryParse(uploadDate[6..8], out var day))
        {
            return null;
        }

        try
        {
            return new DateTimeOffset(year, month, day, 12, 0, 0, TimeSpan.Zero).ToUnixTimeSeconds();
        }
        catch (ArgumentOutOfRangeException)
        {
            return null;
        }
    }
}
