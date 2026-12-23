using System.Globalization;

namespace YouTubeDLViewer;

/// <summary>Labels the list and the detail pane share. Upload dates sort at noon UTC.</summary>
public static class Format
{
    public readonly record struct SortKey(double Time, string Label, bool IsUploadDate);

    public static string Duration(double? seconds)
    {
        if (seconds is not double value || !double.IsFinite(value) || value < 0)
        {
            return "—";
        }

        var total = (int)Math.Round(value, MidpointRounding.AwayFromZero);
        var hours = total / 3600;
        var minutes = (total % 3600) / 60;
        var secs = total % 60;
        if (hours > 0)
        {
            return string.Format(CultureInfo.InvariantCulture, "{0}:{1:00}:{2:00}", hours, minutes, secs);
        }

        return string.Format(CultureInfo.InvariantCulture, "{0}:{1:00}", minutes, secs);
    }

    /// <summary>
    /// File-style byte count: decimal KB/MB/GB, the same units Finder uses for <c>countStyle.file</c>.
    /// Digit grouping follows the current culture.
    /// </summary>
    public static string Bytes(long count)
    {
        var value = (double)count;
        if (value == 0)
        {
            return "Zero KB";
        }

        if (value is 1 or -1)
        {
            return FormatAdaptive(value, 0) + " byte";
        }

        var magnitude = Math.Abs(value);
        if (magnitude < 1_000d)
        {
            return FormatAdaptive(value, 0) + " bytes";
        }

        if (magnitude < 1_000_000d)
        {
            return FormatAdaptive(value / 1_000d, 0) + " KB";
        }

        if (magnitude < 1_000_000_000d)
        {
            return FormatAdaptive(value / 1_000_000d, 1) + " MB";
        }

        if (magnitude < 1_000_000_000_000d)
        {
            return FormatAdaptive(value / 1_000_000_000d, 2) + " GB";
        }

        if (magnitude < 1_000_000_000_000_000d)
        {
            return FormatAdaptive(value / 1_000_000_000_000d, 2) + " TB";
        }

        if (magnitude < 1_000_000_000_000_000_000d)
        {
            return FormatAdaptive(value / 1_000_000_000_000_000d, 2) + " PB";
        }

        return FormatAdaptive(value / 1_000_000_000_000_000_000d, 2) + " EB";
    }

    public static string Decimal(long value) => value.ToString("N0", CultureInfo.CurrentCulture);

    public static string Elapsed(double seconds)
    {
        var culture = CultureInfo.CurrentCulture;
        if (seconds < 10)
        {
            return seconds.ToString("0.0", culture) + "s";
        }

        if (seconds < 60)
        {
            return Math.Round(seconds, MidpointRounding.AwayFromZero).ToString("0", culture) + "s";
        }

        var whole = (int)Math.Round(seconds, MidpointRounding.AwayFromZero);
        var minutes = whole / 60;
        var secs = whole % 60;
        if (minutes < 60)
        {
            return minutes.ToString(culture) + "m " + secs.ToString(culture) + "s";
        }

        var hours = minutes / 60;
        return hours.ToString(culture) + "h " + (minutes % 60).ToString(culture) + "m";
    }

    public static string FileTimestamp(DateTime date)
    {
        var local = ToLocal(date);
        return local.ToString("g", CultureInfo.CurrentCulture);
    }

    public static string? IsoDay(string uploadDate)
    {
        if (uploadDate.Length != 8 || !AllDigits(uploadDate))
        {
            return null;
        }

        return string.Create(CultureInfo.InvariantCulture, $"{uploadDate.AsSpan(0, 4)}-{uploadDate.AsSpan(4, 2)}-{uploadDate.AsSpan(6, 2)}");
    }

    public static string IsoDay(DateTime date) => ToLocal(date).ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);

    /// <summary>
    /// Upload dates sort as noon UTC on that day so they stay on the published day in every time zone.
    /// Files without an upload date sort by modification time.
    /// </summary>
    public static SortKey SortDate(string? uploadDate, double fileMTime)
    {
        if (uploadDate != null && IsoDay(uploadDate) is string label && UtcNoon(uploadDate) is double time)
        {
            return new SortKey(time, label, true);
        }

        var instant = DateTime.UnixEpoch.AddSeconds(fileMTime);
        return new SortKey(fileMTime, IsoDay(instant), false);
    }

    private static double? UtcNoon(string uploadDate)
    {
        if (uploadDate.Length != 8
            || !int.TryParse(uploadDate.AsSpan(0, 4), NumberStyles.None, CultureInfo.InvariantCulture, out var year)
            || !int.TryParse(uploadDate.AsSpan(4, 2), NumberStyles.None, CultureInfo.InvariantCulture, out var month)
            || !int.TryParse(uploadDate.AsSpan(6, 2), NumberStyles.None, CultureInfo.InvariantCulture, out var day))
        {
            return null;
        }

        try
        {
            var instant = new DateTime(year, month, day, 12, 0, 0, DateTimeKind.Utc);
            return (instant - DateTime.UnixEpoch).TotalSeconds;
        }
        catch (ArgumentOutOfRangeException)
        {
            return null;
        }
    }

    private static string FormatAdaptive(double value, int maxDigits)
    {
        var rounded = Math.Round(value, maxDigits, MidpointRounding.ToEven);
        if (rounded == 0)
        {
            rounded = 0;
        }

        var culture = CultureInfo.CurrentCulture;
        if (maxDigits <= 0)
        {
            return rounded.ToString("N0", culture);
        }

        var text = rounded.ToString("N" + maxDigits.ToString(CultureInfo.InvariantCulture), culture);
        var separator = culture.NumberFormat.NumberDecimalSeparator;
        var index = text.LastIndexOf(separator, StringComparison.Ordinal);
        if (index < 0)
        {
            return text;
        }

        var end = text.Length;
        while (end > index + separator.Length && text[end - 1] == '0')
        {
            end--;
        }

        if (end == index + separator.Length)
        {
            end = index;
        }

        return text[..end];
    }

    private static DateTime ToLocal(DateTime date)
    {
        var utc = date.Kind switch
        {
            DateTimeKind.Local => date.ToUniversalTime(),
            DateTimeKind.Utc => date,
            _ => DateTime.SpecifyKind(date, DateTimeKind.Utc),
        };
        return utc.ToLocalTime();
    }

    private static bool AllDigits(string text)
    {
        foreach (var character in text)
        {
            if (character is < '0' or > '9')
            {
                return false;
            }
        }

        return true;
    }
}
