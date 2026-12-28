using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace YouTubeDLViewer;

/// <summary>
/// Pixel widths for the fixed list columns. The title column stays star so it takes the leftover space.
/// When that would be too little to read, other columns make room for it. Widths are not saved.
/// </summary>
public sealed class ColumnWidths
{
    public static ColumnWidths Shared { get; } = new();

    public event Action? Changed;

    private double _progress = 88;
    private double _channel = 140;
    private double _date = 96;
    private double _duration = 72;
    private double _size = 72;
    private double _room = double.PositiveInfinity;

    /// <summary>The columns that make room for the title, the first one first.</summary>
    private static readonly int[] GiveWay = [5, 2, 4];
    private const double LeastTitle = 150;

    public GridLength Title { get; } = new(1, GridUnitType.Star);

    public GridLength Progress => new(Pixel(1));

    public GridLength Channel => new(Pixel(2));

    public GridLength Date => new(Pixel(3));

    public GridLength Duration => new(Pixel(4));

    public GridLength Size => new(Pixel(5));

    /// <summary>The width that all columns share changed.</summary>
    public void Fit(double room)
    {
        if (_room != room)
        {
            _room = room;
            Changed?.Invoke();
        }
    }

    public bool Hidden(int index)
    {
        var title = _room - _progress - _channel - _date - _duration - _size;
        foreach (var column in GiveWay)
        {
            if (title >= LeastTitle)
            {
                return false;
            }

            if (column == index)
            {
                return true;
            }

            title += Wanted(column);
        }

        return false;
    }

    public double Pixel(int index) => Hidden(index) ? 0 : Wanted(index);

    private double Wanted(int index) => index switch
    {
        1 => _progress,
        2 => _channel,
        3 => _date,
        4 => _duration,
        5 => _size,
        _ => 0,
    };

    public void SetPixel(int index, double width)
    {
        width = Math.Max(0, width);
        switch (index)
        {
            case 1 when _progress != width:
                _progress = width;
                break;
            case 2 when _channel != width:
                _channel = width;
                break;
            case 3 when _date != width:
                _date = width;
                break;
            case 4 when _duration != width:
                _duration = width;
                break;
            case 5 when _size != width:
                _size = width;
                break;
            default:
                return;
        }

        Changed?.Invoke();
    }

    public static (double Min, double Max) Limits(int index) => index switch
    {
        1 => (72, 240),
        2 => (80, 360),
        3 => (72, 200),
        4 => (64, 160),
        5 => (56, 160),
        _ => (0, 0),
    };
}

/// <summary>
/// Six-column row used by the list header and each video row so a drag updates both.
/// </summary>
public sealed class VideoColumns : Grid
{
    private bool _listening;

    public VideoColumns()
    {
        ColumnSpacing = 8;
        var shared = ColumnWidths.Shared;
        ColumnDefinitions.Add(new ColumnDefinition { Width = shared.Title });
        ColumnDefinitions.Add(new ColumnDefinition { Width = shared.Progress });
        ColumnDefinitions.Add(new ColumnDefinition { Width = shared.Channel });
        ColumnDefinitions.Add(new ColumnDefinition { Width = shared.Date });
        ColumnDefinitions.Add(new ColumnDefinition { Width = shared.Duration });
        ColumnDefinitions.Add(new ColumnDefinition { Width = shared.Size });
        Loaded += OnLoaded;
        Unloaded += OnUnloaded;
    }

    private void OnLoaded(object sender, RoutedEventArgs e)
    {
        if (!_listening)
        {
            _listening = true;
            ColumnWidths.Shared.Changed += Apply;
        }

        Apply();
    }

    private void OnUnloaded(object sender, RoutedEventArgs e)
    {
        if (!_listening)
        {
            return;
        }

        _listening = false;
        ColumnWidths.Shared.Changed -= Apply;
    }

    private void Apply()
    {
        var shared = ColumnWidths.Shared;
        ColumnDefinitions[0].Width = shared.Title;
        ColumnDefinitions[1].Width = shared.Progress;
        ColumnDefinitions[2].Width = shared.Channel;
        ColumnDefinitions[3].Width = shared.Date;
        ColumnDefinitions[4].Width = shared.Duration;
        ColumnDefinitions[5].Width = shared.Size;
    }
}
