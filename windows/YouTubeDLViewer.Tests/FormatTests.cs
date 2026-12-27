using System.Globalization;

namespace YouTubeDLViewer.Tests;

public class FormatTests
{
    [Fact]
    public void DurationUsesClockLabels()
    {
        Assert.Equal("—", Format.Duration(null));
        Assert.Equal("—", Format.Duration(-1));
        Assert.Equal("—", Format.Duration(double.NaN));
        Assert.Equal("0:00", Format.Duration(0));
        Assert.Equal("1:05", Format.Duration(65));
        Assert.Equal("3:32", Format.Duration(212));
        Assert.Equal("1:01:01", Format.Duration(3661));
    }

    [Fact]
    public void UploadDateSortsAtNoonUtc()
    {
        var dated = Format.SortDate("20091025", 10);
        Assert.Equal("2009-10-25", dated.Label);
        Assert.True(dated.IsUploadDate);
        var instant = DateTime.UnixEpoch.AddSeconds(dated.Time);
        Assert.Equal(new DateTime(2009, 10, 25, 12, 0, 0, DateTimeKind.Utc), instant);

        var fallback = Format.SortDate(null, 1_700_000_000);
        Assert.False(fallback.IsUploadDate);
        Assert.Equal(1_700_000_000, fallback.Time);
        Assert.Equal(10, fallback.Label.Length);

        var invalid = Format.SortDate("20091340", 10);
        Assert.False(invalid.IsUploadDate);
        Assert.Equal(10, invalid.Time);
    }

    [Fact]
    public void BytesUseDecimalFileUnits()
    {
        Assert.Equal("Zero KB", Format.Bytes(0));
        Assert.Equal("1 byte", Format.Bytes(1));
        Assert.Equal("2 bytes", Format.Bytes(2));
        Assert.Equal("2 KB", Format.Bytes(1500));
        Assert.Equal("1 KB", Format.Bytes(1000));
        Assert.DoesNotContain("KiB", Format.Bytes(1_500_000));
        Assert.DoesNotContain("MiB", Format.Bytes(1_500_000));
        Assert.EndsWith(" MB", Format.Bytes(1_500_000));
        var number = (1_500_000d / 1_000_000d).ToString("0.#", CultureInfo.CurrentCulture);
        Assert.Equal(number + " MB", Format.Bytes(1_500_000));
    }
}
