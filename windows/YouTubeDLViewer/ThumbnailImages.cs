using System.Collections.Concurrent;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Storage.Streams;

namespace YouTubeDLViewer;

/// <summary>
/// Thumbnail reads stay off the playback path. A playing video pauses new reads.
/// A network folder decodes at most two at a time.
/// </summary>
public static class ThumbnailImages
{
    private static readonly ConcurrentDictionary<string, BitmapImage> Cache = new(StringComparer.OrdinalIgnoreCase);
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

    public static async Task<BitmapImage?> LoadAsync(string? path, DispatcherQueue queue)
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

        var limit = LimitConcurrency;
        if (limit)
        {
            await Slots.WaitAsync().ConfigureAwait(false);
        }

        try
        {
            if (Paused || !File.Exists(path))
            {
                return null;
            }

            var bytes = await Task.Run(() => File.ReadAllBytes(path)).ConfigureAwait(false);
            if (Paused || Cache.TryGetValue(path, out cached))
            {
                return cached;
            }

            var done = new TaskCompletionSource<BitmapImage?>();
            if (!queue.TryEnqueue(async () =>
            {
                try
                {
                    var image = new BitmapImage { DecodePixelWidth = 480 };
                    using var stream = new MemoryStream(bytes);
                    using var access = stream.AsRandomAccessStream();
                    await image.SetSourceAsync(access);
                    if (Cache.Count > 300)
                    {
                        foreach (var key in Cache.Keys.Take(80))
                        {
                            Cache.TryRemove(key, out _);
                        }
                    }

                    Cache[path] = image;
                    done.TrySetResult(image);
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
        catch (IOException)
        {
            return null;
        }
        catch (UnauthorizedAccessException)
        {
            return null;
        }
        finally
        {
            if (limit)
            {
                Slots.Release();
            }
        }
    }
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
        var image = await ThumbnailImages.LoadAsync(path, queue);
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
