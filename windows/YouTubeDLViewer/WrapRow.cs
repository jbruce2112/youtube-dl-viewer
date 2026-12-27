using Microsoft.UI.Xaml.Controls;
using Windows.Foundation;

namespace YouTubeDLViewer;

/// <summary>Lays its children out in rows, and starts another row when one is full.</summary>
public sealed class WrapRow : Panel
{
    public double Spacing { get; set; } = 6;

    protected override Size MeasureOverride(Size availableSize)
    {
        foreach (var child in Children)
        {
            child.Measure(new Size(availableSize.Width, double.PositiveInfinity));
        }

        return Layout(availableSize.Width, null);
    }

    protected override Size ArrangeOverride(Size finalSize)
    {
        Layout(finalSize.Width, (child, place) => child.Arrange(place));
        return finalSize;
    }

    private Size Layout(double width, Action<Microsoft.UI.Xaml.UIElement, Rect>? place)
    {
        double x = 0, y = 0, rowHeight = 0, widest = 0;
        foreach (var child in Children)
        {
            var size = child.DesiredSize;
            if (x > 0 && x + size.Width > width)
            {
                x = 0;
                y += rowHeight + Spacing;
                rowHeight = 0;
            }

            place?.Invoke(child, new Rect(x, y, size.Width, size.Height));
            widest = Math.Max(widest, x + size.Width);
            x += size.Width + Spacing;
            rowHeight = Math.Max(rowHeight, size.Height);
        }

        return new Size(widest, y + rowHeight);
    }
}
