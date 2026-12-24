using System.Collections.Concurrent;
using System.Runtime.InteropServices.WindowsRuntime;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

namespace YouTubeDLViewer;

/// <summary>
/// Thumbnail reads stay off the playback path. A playing video pauses new reads.
/// A network folder reads at most two files at a time. The file read and the decode
/// run off the UI thread. Only the finished bitmap is handed back to the window.
/// </summary>
public static class ThumbnailImages
{
    private const int MaxEdge = 480;

    private static readonly ConcurrentDictionary<string, ImageSource> Cache = new(StringComparer.OrdinalIgnoreCase);
    private static readonly SemaphoreSlim Slots = new(2, 2);

    public static bool Paused { get; private set; }

    public static bool LimitConcurrency { get; set; }

    public static event Action? Changed;

    public static void SetPaused(bool paused)
    {
        var was = Paused;
        Paused = paused;
        if (was && !paused)
        {
            Changed?.Invoke();
        }
    }

    public static async Task<ImageSource?> LoadAsync(string? path, DispatcherQueue queue)
    {
        if (string.IsNullOrEmpty(path))
        {
            return null;
        }

        if (Cache.TryGetValue(path, out var cached))
        {
            return cached;
        }

        if (Paused)
        {
            return null;
        }

        // Task.Run is the first real wait, so a free slot cannot keep the file read on the UI thread.
        var pixels = await Task.Run(() => ReadAndDecodeAsync(path)).ConfigureAwait(false);
        if (pixels == null || Paused)
        {
            return Cache.TryGetValue(path, out cached) ? cached : null;
        }

        var ready = pixels.Value;
        var done = new TaskCompletionSource<ImageSource?>();
        if (!queue.TryEnqueue(() =>
        {
            try
            {
                done.TrySetResult(Realize(path, ready));
            }
            catch (Exception)
            {
                done.TrySetResult(null);
            }
        }))
        {
            done.TrySetResult(null);
        }

        return await done.Task.ConfigureAwait(false);
    }

    private static async Task<ThumbnailPixels?> ReadAndDecodeAsync(string path)
    {
        var limit = LimitConcurrency;
        if (limit)
        {
            await Slots.WaitAsync().ConfigureAwait(false);
        }

        try
        {
            if (Paused || Cache.ContainsKey(path))
            {
                return null;
            }

            var bytes = await Task.Run(() => ReadFile(path)).ConfigureAwait(false);
            if (bytes == null || Paused)
            {
                return null;
            }

            return await DecodeAsync(bytes).ConfigureAwait(false);
        }
        finally
        {
            if (limit)
            {
                Slots.Release();
            }
        }
    }

    private static byte[]? ReadFile(string path)
    {
        try
        {
            return File.ReadAllBytes(path);
        }
        catch (Exception)
        {
            return null;
        }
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

    private static ImageSource? Realize(string path, ThumbnailPixels pixels)
    {
        if (Cache.TryGetValue(path, out var existing))
        {
            return existing;
        }

        var bitmap = new WriteableBitmap(pixels.Width, pixels.Height);
        using (var stream = bitmap.PixelBuffer.AsStream())
        {
            stream.Write(pixels.Pixels, 0, Math.Min(pixels.Pixels.Length, (int)stream.Length));
        }

        bitmap.Invalidate();
        if (Cache.Count > 300)
        {
            foreach (var key in Cache.Keys.Take(80))
            {
                Cache.TryRemove(key, out _);
            }
        }

        Cache[path] = bitmap;
        return bitmap;
    }

    private readonly record struct ThumbnailPixels(int Width, int Height, byte[] Pixels);
}

public sealed class Poster : Grid
{
    public static readonly DependencyProperty MediaPathProperty = DependencyProperty.Register(
        nameof(MediaPath),
        typeof(string),
        typeof(Poster),
        new PropertyMetadata(null, (sender, _) => ((Poster)sender).QueueLoad()));

    private readonly Image _image = new() { Stretch = Stretch.UniformToFill };
    private int _ticket;
    private bool _hooked;

    public Poster()
    {
        Children.Add(_image);
        Loaded += (_, _) =>
        {
            if (!_hooked)
            {
                ThumbnailImages.Changed += OnGateChanged;
                _hooked = true;
            }

            QueueLoad();
        };
        Unloaded += (_, _) =>
        {
            if (_hooked)
            {
                ThumbnailImages.Changed -= OnGateChanged;
                _hooked = false;
            }
        };
    }

    public Stretch Stretch
    {
        get => _image.Stretch;
        set => _image.Stretch = value;
    }

    public string? MediaPath
    {
        get => (string?)GetValue(MediaPathProperty);
        set => SetValue(MediaPathProperty, value);
    }

    private void OnGateChanged()
    {
        if (_image.Source == null && !string.IsNullOrEmpty(MediaPath))
        {
            QueueLoad();
        }
    }

    private void QueueLoad()
    {
        var ticket = ++_ticket;
        var path = MediaPath;
        _image.Source = null;
        if (string.IsNullOrEmpty(path) || DispatcherQueue == null)
        {
            return;
        }

        var queue = DispatcherQueue;
        _ = Finish(ticket, path, queue);
    }

    private async Task Finish(int ticket, string path, DispatcherQueue queue)
    {
        ImageSource? image;
        try
        {
            image = await ThumbnailImages.LoadAsync(path, queue).ConfigureAwait(false);
        }
        catch (Exception)
        {
            return;
        }

        if (ticket != _ticket || image == null)
        {
            return;
        }

        if (queue.HasThreadAccess)
        {
            _image.Source = image;
            return;
        }

        queue.TryEnqueue(() =>
        {
            if (ticket == _ticket)
            {
                _image.Source = image;
            }
        });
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
