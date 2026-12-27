using LibVLCSharp.Platforms.Windows;
using LibVLCSharp.Shared;
using Microsoft.UI.Dispatching;

namespace YouTubeDLViewer;

/// <summary>
/// One libVLC surface for the window. Full screen moves that surface; it does not create a second one.
/// The engine is created only after the WinUI surface has a swap chain, so startup does not
/// open a Direct3D device while the window is still composing.
/// libVLC can take seconds to open or stop a video that comes from the network, so its calls run one after
/// another away from the window's thread. Everything this class reports is on the window's thread.
/// </summary>
public sealed class InlinePlayer
{
    private const string Failure = "This video couldn't be played.";

    private readonly DispatcherQueue _queue;
    private LibVLC? _vlc;
    private MediaPlayer? _player;
    private Media? _media;
    private Task _work = Task.CompletedTask;
    private Task? _opening;

    /// <summary>Counts videos. A report that libVLC sent for an earlier one is dropped.</summary>
    private int _video;
    private int _reporting;
    private int _seeks;
    private long _id;
    private double _position;
    private double? _length;
    private bool _playing;
    private bool _paused;
    private bool _ended;
    private bool _interrupted;
    private DateTime _lastRecord = DateTime.MinValue;

    public InlinePlayer(DispatcherQueue queue)
    {
        _queue = queue;
    }

    public bool IsReady => _player != null;
    public bool IsActive { get; private set; }
    public long VideoId => _id;
    public bool IsPaused => _paused || _ended || _interrupted;
    public string? PlaybackError { get; private set; }

    /// <summary>The last place that was playing, and the length once libVLC knows it.</summary>
    public (double Position, double? Duration) Times => (_position, _length);

    public event Action? Changed;

    /// <summary>Playhead moved. This does not rebuild the page.</summary>
    public event Action? Clock;

    public event Action<long, WatchProgress>? Sampled;

    /// <summary>
    /// Asks for the same video again from this position, after its stream broke off or it reached the end.
    /// Playing it again needs a new address, because a restarted server does not know the old one.
    /// </summary>
    public event Action<long, double>? Continue;

    /// <summary>Builds the player against the surface that just finished creating its swap chain.</summary>
    public Task Open(VideoView view, IReadOnlyList<string> swapChainOptions) => _opening ??= OpenOnce(view, swapChainOptions);

    private async Task OpenOnce(VideoView view, IReadOnlyList<string> swapChainOptions)
    {
        // Clock synchro is off so a jump in the file's timestamps does not stall the picture.
        var options = swapChainOptions.Append("--clock-synchro=0").ToArray();
        var (vlc, player) = await Task.Run(() =>
        {
            Core.Initialize();
            var created = new LibVLC(options);
            return (created, new MediaPlayer(created));
        });
        Hook(player);
        view.MediaPlayer = player;
        _vlc = vlc;
        _player = player;
    }

    public void Play(long videoId, string url, double resume)
    {
        if (_vlc == null || _player == null)
        {
            PlaybackError = Failure;
            Changed?.Invoke();
            return;
        }

        Capture();
        var video = ++_video;
        var start = resume >= WatchRules.MinimumProgress ? resume : 0;
        IsActive = true;
        _id = videoId;
        _position = start;
        _length = null;
        _playing = false;
        _paused = false;
        _ended = false;
        _interrupted = false;
        _lastRecord = DateTime.MinValue;
        PlaybackError = null;
        var (vlc, player) = (_vlc, _player);
        Run(() =>
        {
            player.Stop();
            Volatile.Write(ref _reporting, video);
            var media = new Media(vlc, url, FromType.FromLocation);
            media.AddOption(NetworkPlayback.NetworkCachingOption);
            if (start > 0)
            {
                media.AddOption(NetworkPlayback.StartOption(start));
            }

            var started = player.Play(media);
            _media?.Dispose();
            _media = media;
            if (!started)
            {
                Report(OnError);
            }
        });
        Changed?.Invoke();
    }

    public void TogglePause()
    {
        if (!IsActive || _player is not { } player)
        {
            return;
        }

        if (_ended || _interrupted)
        {
            Continue?.Invoke(_id, _ended ? 0 : _position);
            return;
        }

        // Play after an error starts over with a new address.
        if (PlaybackError != null)
        {
            Continue?.Invoke(_id, _position);
            return;
        }

        var pause = !_paused;
        _paused = pause;
        Run(() => player.SetPause(pause));
        if (pause)
        {
            Capture();
        }

        Changed?.Invoke();
    }

    public void Seek(double seconds)
    {
        if (!IsActive || _player is not { } player || !double.IsFinite(seconds) || seconds < 0)
        {
            return;
        }

        if (_ended || _interrupted)
        {
            Continue?.Invoke(_id, seconds);
            return;
        }

        _position = seconds;
        var seek = ++_seeks;
        Run(() =>
        {
            // Only the newest place matters when several were asked for in a row.
            if (seek == Volatile.Read(ref _seeks))
            {
                player.Time = (long)(seconds * 1000);
            }
        });
        Clock?.Invoke();
    }

    public void Skip(double seconds)
    {
        var target = Math.Max(0, _position + seconds);
        Seek(_length is double length && length > 0 ? Math.Min(target, length) : target);
    }

    public void Stop()
    {
        if (!IsActive)
        {
            return;
        }

        Capture();
        _video++;
        IsActive = false;
        PlaybackError = null;
        if (_player is { } player)
        {
            Run(player.Stop);
        }

        Changed?.Invoke();
    }

    /// <summary>Stops the video and ends libVLC. The app is closing, so this waits, but not for long.</summary>
    public void Close(TimeSpan limit)
    {
        Stop();
        var (vlc, player) = (_vlc, _player);
        _vlc = null;
        _player = null;
        if (player == null)
        {
            return;
        }

        Run(() =>
        {
            _media?.Dispose();
            player.Dispose();
            vlc?.Dispose();
        });
        _work.Wait(limit);
    }

    /// <summary>libVLC must not be called from its own events or while an earlier call is still running.</summary>
    private void Run(Action action)
    {
        _work = _work.ContinueWith(
            _ =>
            {
                try
                {
                    action();
                }
                catch (Exception)
                {
                    Report(OnError);
                }
            },
            CancellationToken.None,
            TaskContinuationOptions.None,
            TaskScheduler.Default);
    }

    private void Hook(MediaPlayer player)
    {
        player.TimeChanged += (_, args) => Report(() => OnTime(args.Time / 1000.0));
        player.LengthChanged += (_, args) => Report(() =>
        {
            _length = args.Length > 0 ? args.Length / 1000.0 : _length;
            Clock?.Invoke();
        });
        player.Playing += (_, _) => Report(() =>
        {
            _playing = true;
            _paused = false;
            Changed?.Invoke();
        });
        player.Paused += (_, _) => Report(() =>
        {
            _paused = true;
            Changed?.Invoke();
        });
        player.EndReached += (_, _) => Report(OnEnded);
        player.Stopped += (_, _) => Report(() =>
        {
            // The app's own stop is not reported here, because it moves on to the next video first.
            if (_playing && !_ended && !_interrupted && PlaybackError == null)
            {
                Interrupt();
            }
        });
        player.EncounteredError += (_, _) => Report(OnError);
    }

    /// <summary>Runs on the window's thread, unless another video has started since.</summary>
    private void Report(Action action)
    {
        var video = Volatile.Read(ref _reporting);
        _queue.TryEnqueue(() =>
        {
            if (video == _video && IsActive)
            {
                action();
            }
        });
    }

    private void OnTime(double position)
    {
        if (position <= 0 || _ended || _interrupted)
        {
            return;
        }

        _position = position;
        if (DateTime.UtcNow - _lastRecord >= TimeSpan.FromSeconds(2))
        {
            Capture();
        }

        Clock?.Invoke();
    }

    private void OnEnded()
    {
        if (_ended || _interrupted)
        {
            return;
        }

        // When the server goes away, libVLC plays what it has loaded and then says that the video ended.
        if (!WatchRules.ReachedEnd(_position, _length))
        {
            Interrupt();
            return;
        }

        _ended = true;
        Sampled?.Invoke(_id, WatchRules.MarkWatched());
        Changed?.Invoke();
    }

    private void OnError()
    {
        if (_ended || _interrupted || PlaybackError != null)
        {
            return;
        }

        if (_playing && _position >= WatchRules.MinimumProgress && _length != null)
        {
            Interrupt();
            return;
        }

        PlaybackError = Failure;
        Changed?.Invoke();
    }

    private void Interrupt()
    {
        Capture();
        _interrupted = true;
        PlaybackError = "Playback stopped before the end. Press Play to continue from here.";
        Changed?.Invoke();
    }

    private void Capture()
    {
        // A finished video is already stored as watched, and an interrupted one at the place where it stopped.
        if (!IsActive || !_playing || _ended || _interrupted || WatchRules.Record(_position, _length) is not { } progress)
        {
            return;
        }

        _lastRecord = DateTime.UtcNow;
        Sampled?.Invoke(_id, progress);
    }
}
