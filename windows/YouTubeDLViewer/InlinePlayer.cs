using System.Runtime.InteropServices;
using LibVLCSharp.Shared;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml.Controls;

namespace YouTubeDLViewer;

/// <summary>
/// The video that plays in this window. Each one gets a <see cref="PlayerEngine"/> of its own, with its own picture and sound,
/// so what is left of the video before it can't get in the way. That one ends in the background.
/// Everything this class reports is on the window's thread.
/// </summary>
public sealed class InlinePlayer
{
    private const string Failure = "This video couldn't be played.";

    private readonly DispatcherQueue _queue;
    private readonly List<Task> _ending = [];
    private PlayerEngine? _engine;
    private int _seeks;
    private long _id;
    private double _position;

    /// <summary>When the video was last at a new place. A paused video was there a while ago, and another device can have gone on since.</summary>
    private DateTime _reachedAt;
    private double? _length;
    private bool _playing;
    private bool _paused;
    private bool _ended;
    private bool _interrupted;
    private DateTime _lastRecord = DateTime.MinValue;

    /// <summary>Windows is asked to keep the screen on, because libVLC does not do that for a picture that the app draws.</summary>
    private bool _screenHeld;

    private const uint Continuous = 0x80000000;
    private const uint SystemRequired = 1;
    private const uint DisplayRequired = 2;

    public InlinePlayer(DispatcherQueue queue)
    {
        _queue = queue;
    }

    /// <summary>Where the picture goes. It must be in a window, and stay there.</summary>
    public Panel? Host { get; set; }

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

    public void Play(long videoId, string url, double resume)
    {
        if (Host is not { } host)
        {
            PlaybackError = Failure;
            Tell();
            return;
        }

        Capture();
        EndCurrent();
        var start = resume >= WatchRules.MinimumProgress ? resume : 0;
        IsActive = true;
        _id = videoId;
        _position = start;
        _reachedAt = DateTime.UtcNow;
        _length = null;
        _playing = false;
        _paused = false;
        _ended = false;
        _interrupted = false;
        _lastRecord = DateTime.MinValue;
        PlaybackError = null;
        var engine = new PlayerEngine(host);
        _engine = engine;
        engine.Start(url, start, player => Hook(engine, player), () => Report(engine, OnError));
        Tell();
    }

    public void TogglePause()
    {
        if (!IsActive || _engine is not { } engine)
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
        engine.Run(player => player.SetPause(pause));
        if (pause)
        {
            Capture();
        }

        Tell();
    }

    public void Seek(double seconds)
    {
        if (!IsActive || _engine is not { } engine || !double.IsFinite(seconds) || seconds < 0)
        {
            return;
        }

        if (_ended || _interrupted)
        {
            Continue?.Invoke(_id, seconds);
            return;
        }

        // libVLC ignores a jump to the very end of an MKV or a WebM, so this leaves it a moment to play.
        if (_length is double length)
        {
            seconds = Math.Min(seconds, Math.Max(0, length - 1));
        }

        _position = seconds;
        _reachedAt = DateTime.UtcNow;
        var seek = ++_seeks;
        engine.Run(player =>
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
        Seek(Math.Max(0, _position + seconds));
    }

    public void Stop()
    {
        if (!IsActive)
        {
            return;
        }

        Capture();
        IsActive = false;
        PlaybackError = null;
        EndCurrent();
        Tell();
    }

    /// <summary>Stops the video and ends libVLC. The app is closing, so this waits, but not for long.</summary>
    public void Close(TimeSpan limit)
    {
        Stop();
        Host = null;
        Task.WaitAll([.. _ending], limit);
    }

    private void Tell()
    {
        var showing = IsActive && !IsPaused && PlaybackError == null;
        if (showing != _screenHeld)
        {
            _screenHeld = showing;
            // Windows counts this for the thread, and this is always the window's.
            SetThreadExecutionState(showing ? Continuous | DisplayRequired | SystemRequired : Continuous);
        }

        Changed?.Invoke();
    }

    private void EndCurrent()
    {
        if (_engine is not { } engine)
        {
            return;
        }

        _engine = null;
        _ending.RemoveAll(task => task.IsCompleted);
        _ending.Add(engine.End());
    }

    private void Hook(PlayerEngine engine, MediaPlayer player)
    {
        player.TimeChanged += (_, args) => Report(engine, () => OnTime(args.Time / 1000.0));
        player.LengthChanged += (_, args) => Report(engine, () =>
        {
            _length = args.Length > 0 ? args.Length / 1000.0 : _length;
            Clock?.Invoke();
        });
        player.Playing += (_, _) => Report(engine, () =>
        {
            _playing = true;
            _paused = false;
            Tell();
        });
        player.Paused += (_, _) => Report(engine, () =>
        {
            _paused = true;
            Tell();
        });
        player.EndReached += (_, _) => Report(engine, OnEnded);
        player.Stopped += (_, _) => Report(engine, () =>
        {
            // The app's own stop is not reported here, because it moves on to the next video first.
            if (_playing && !_ended && !_interrupted && PlaybackError == null)
            {
                Interrupt();
            }
        });
        player.EncounteredError += (_, _) => Report(engine, OnError);
    }

    /// <summary>Runs on the window's thread, unless another video has started since.</summary>
    private void Report(PlayerEngine engine, Action action)
    {
        _queue.TryEnqueue(() =>
        {
            if (engine == _engine && IsActive)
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

        if (position != _position)
        {
            _reachedAt = DateTime.UtcNow;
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
        Tell();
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
        Tell();
    }

    private void Interrupt()
    {
        Capture();
        _interrupted = true;
        PlaybackError = "Playback stopped before the end. Press Play to continue from here.";
        Tell();
    }

    private void Capture()
    {
        // A finished video is already stored as watched, and an interrupted one at the place where it stopped.
        if (!IsActive || !_playing || _ended || _interrupted || WatchRules.Record(_position, _length, _reachedAt) is not { } progress)
        {
            return;
        }

        _lastRecord = DateTime.UtcNow;
        Sampled?.Invoke(_id, progress);
    }

    [DllImport("kernel32.dll")]
    private static extern uint SetThreadExecutionState(uint state);
}
