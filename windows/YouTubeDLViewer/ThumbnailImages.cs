using System.Globalization;
using System.Runtime.InteropServices.WindowsRuntime;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

namespace YouTubeDLViewer;

/// <summary>
/// Thumbnails come from the index server, a few at a time. The request and the decode run off the UI thread.
/// The rest of this class is used only from the UI thread.
/// </summary>
public static class ThumbnailImages
{
    private const int MaxEdge = 480;
    private const int MostKept = 300;

    private static readonly Dictionary<string, ImageSource> Cache = [];
    private static readonly SemaphoreSlim Slots = new(4, 4);
    private static int _library;

    /// <summary>Reads the image for one video from the open library. Null while no server is connected.</summary>
    public static Func<long, Task<byte[]>>? Source { get; private set; }

    /// <summary>The images on screen have to be loaded again.</summary>
    public static event Action? Changed;

    /// <summary>Names one image. The path is part of it, so a video that gets another image is loaded again.</summary>
    public static string? Key(long videoId, string? path) =>
        string.IsNullOrWhiteSpace(path) ? null : videoId.ToString(CultureInfo.InvariantCulture) + "|" + path;

    /// <summary>Another library opened, or a scan ended. A scan can find a different image at the same path.</summary>
    public static void Reset(Func<long, Task<byte[]>>? source)
    {
        _library++;
        Source = source;
        Cache.Clear();
        Changed?.Invoke();
    }

    public static ImageSource? Loaded(string key) => Cache.GetValueOrDefault(key);

    /// <summary>
    /// <paramref name="wanted"/> is asked when a slot is free, so a row that was scrolled away does not hold up the ones on screen.
    /// A failure is not remembered. The next time the row is shown it is tried again.
    /// </summary>
    public static async Task<ImageSource?> Load(string key, Func<bool> wanted)
    {
        if (Source is not { } source || !long.TryParse(key.AsSpan(0, key.IndexOf('|')), CultureInfo.InvariantCulture, out var id))
        {
            return null;
        }

        var library = _library;
        ThumbnailPixels? pixels;
        await Slots.WaitAsync();
        try
        {
            if (library != _library || !wanted())
            {
                return null;
            }

            if (Loaded(key) is { } ready)
            {
                return ready;
            }

            pixels = await Task.Run(async () => await DecodeAsync(await source(id).ConfigureAwait(false)).ConfigureAwait(false));
        }
        catch (StoreError)
        {
            return null;
        }
        finally
        {
            Slots.Release();
        }

        return pixels is { } decoded && library == _library ? Realize(key, decoded) : null;
    }

    private static async Task<ThumbnailPixels?> DecodeAsync(byte[] bytes)
    {
        try
        {
            using var stream = new InMemoryRandomAccessStream();
            await stream.WriteAsync(bytes.AsBuffer()).AsTask().ConfigureAwait(false);
            stream.Seek(0);
            var decoder = await BitmapDecoder.CreateAsync(stream).AsTask().ConfigureAwait(false);
            var width = (int)decoder.OrientedPixelWidth;
            var height = (int)decoder.OrientedPixelHeight;
            if (width == 0 || height == 0)
            {
                return null;
            }

            var targetWidth = width;
            var targetHeight = height;
            if (width > MaxEdge || height > MaxEdge)
            {
                if (width >= height)
                {
                    targetWidth = MaxEdge;
                    targetHeight = Math.Max(1, height * MaxEdge / width);
                }
                else
                {
                    targetHeight = MaxEdge;
                    targetWidth = Math.Max(1, width * MaxEdge / height);
                }
            }

            var data = await decoder.GetPixelDataAsync(
                BitmapPixelFormat.Bgra8,
                BitmapAlphaMode.Premultiplied,
                new BitmapTransform
                {
                    ScaledWidth = (uint)targetWidth,
                    ScaledHeight = (uint)targetHeight,
                    InterpolationMode = BitmapInterpolationMode.Fant,
                },
                ExifOrientationMode.RespectExifOrientation,
                ColorManagementMode.DoNotColorManage).AsTask().ConfigureAwait(false);
            var pixels = data.DetachPixelData();
            if (pixels.Length < (long)targetWidth * targetHeight * 4)
            {
                return null;
            }

            return new ThumbnailPixels((int)targetWidth, (int)targetHeight, pixels);
        }
        catch (Exception)
        {
            return null;
        }
    }

    private static ImageSource Realize(string key, ThumbnailPixels pixels)
    {
        if (Loaded(key) is { } existing)
        {
            return existing;
        }

        var bitmap = new WriteableBitmap(pixels.Width, pixels.Height);
        using (var stream = bitmap.PixelBuffer.AsStream())
        {
            stream.Write(pixels.Pixels, 0, Math.Min(pixels.Pixels.Length, (int)stream.Length));
        }

        bitmap.Invalidate();
        if (Cache.Count >= MostKept)
        {
            foreach (var old in Cache.Keys.Take(80).ToList())
            {
                Cache.Remove(old);
            }
        }

        Cache[key] = bitmap;
        return bitmap;
    }

    private readonly record struct ThumbnailPixels(int Width, int Height, byte[] Pixels);
}

/// <summary>Shows the thumbnail named by <see cref="ThumbnailImages.Key"/>.</summary>
public sealed class Poster : Grid
{
    public static readonly DependencyProperty ThumbnailProperty = DependencyProperty.Register(
        nameof(Thumbnail),
        typeof(string),
        typeof(Poster),
        new PropertyMetadata(null, (sender, _) => ((Poster)sender).Show()));

    private readonly Image _image = new() { Stretch = Stretch.UniformToFill };
    private int _ticket;
    private bool _shown;

    public Poster()
    {
        Children.Add(_image);
        Loaded += (_, _) =>
        {
            if (!_shown)
            {
                _shown = true;
                ThumbnailImages.Changed += Show;
            }

            if (_image.Source == null)
            {
                Show();
            }
        };
        Unloaded += (_, _) =>
        {
            // Scrolling can load an element again before it reports the unload.
            if (IsLoaded)
            {
                return;
            }

            _shown = false;
            ThumbnailImages.Changed -= Show;
        };
    }

    public Stretch Stretch
    {
        get => _image.Stretch;
        set => _image.Stretch = value;
    }

    public string? Thumbnail
    {
        get => (string?)GetValue(ThumbnailProperty);
        set => SetValue(ThumbnailProperty, value);
    }

    private async void Show()
    {
        var ticket = ++_ticket;
        var key = Thumbnail;
        _image.Source = key == null ? null : ThumbnailImages.Loaded(key);
        if (key == null || _image.Source != null || !_shown)
        {
            return;
        }

        var image = await ThumbnailImages.Load(key, () => ticket == _ticket && _shown);
        if (ticket == _ticket && image != null)
        {
            _image.Source = image;
        }
    }
}

/// <summary>Keeps a thumbnail cell at 16:9 so a tall image cannot grow the card.</summary>
public sealed class AspectBox : Grid
{
    protected override Windows.Foundation.Size MeasureOverride(Windows.Foundation.Size availableSize)
    {
        var width = double.IsInfinity(availableSize.Width) || availableSize.Width <= 0 ? 320 : availableSize.Width;
        var height = Math.Round(width * 9 / 16);
        var constraint = new Windows.Foundation.Size(width, height);
        foreach (var child in Children)
        {
            child.Measure(constraint);
        }

        return new Windows.Foundation.Size(width, height);
    }

    protected override Windows.Foundation.Size ArrangeOverride(Windows.Foundation.Size finalSize)
    {
        var height = Math.Round(finalSize.Width * 9 / 16);
        var rect = new Windows.Foundation.Rect(0, 0, finalSize.Width, height);
        foreach (var child in Children)
        {
            child.Arrange(rect);
        }

        return new Windows.Foundation.Size(finalSize.Width, height);
    }
}
