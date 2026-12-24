using LibVLCSharp.Platforms.Windows;
using LibVLCSharp.Shared;
using Microsoft.UI.Dispatching;

namespace YouTubeDLViewer;

/// <summary>
/// One libVLC surface for the window. Full screen moves that surface; it does not create a second one.
/// The engines are created only after the WinUI surface has a swap chain, so startup does not
/// open a Direct3D device while the window is still composing.
/// </summary>
public sealed class InlinePlayer : IDisposable
{
    private readonly DispatcherQueue _queue;
    private LibVLC? _fileVlc;
    private LibVLC? _shareVlc;
    private MediaPlayer? _filePlayer;
    private MediaPlayer? _sharePlayer;
    private MediaPlayer? _active;
    private Media? _media;
    private VideoView? _view;
    private string? _indexedPath;
    private double? _pendingResume;
    private bool _didSeek;
    private bool _markedEnded;
    private DateTime _lastRecord = DateTime.MinValue;
    private bool _fromShare;
    private string _failure = "This video couldn't be played.";

    public InlinePlayer(DispatcherQueue queue)
    {
        _queue = queue;
    }

    public bool IsReady => _filePlayer != null;
    public bool IsActive => _indexedPath != null;
    public string? IndexedPath => _indexedPath;
    public bool FromShare => _fromShare;
    public bool IsPaused => _active?.State == VLCState.Paused;
    public string? PlaybackError { get; private set; }

    public event Action? Changed;

    /// <summary>Playhead moved. This does not rebuild the page.</summary>
    public event Action? Clock;

    public event Action<string, WatchProgress>? Sampled;

    /// <summary>
    /// Builds both players against the surface that just finished creating its swap chain.
    /// The share player adds the hardware-decoding options on top of those swap-chain arguments.
    /// </summary>
    public void UseSwapChain(IReadOnlyList<string> swapChainOptions)
    {
        if (_fileVlc != null)
        {
            return;
        }

        Core.Initialize();
        var swap = swapChainOptions.ToArray();
        _fileVlc = new LibVLC(swap);
        var share = swap.Concat(["--codec=avcodec", "--avcodec-hw=d3d11va", "--clock-synchro=0"]).ToArray();
        try
        {
            _shareVlc = new LibVLC(share);
        }
        catch (Exception)
        {
            _shareVlc = _fileVlc;
        }

        _filePlayer = new MediaPlayer(_fileVlc);
        _sharePlayer = ReferenceEquals(_shareVlc, _fileVlc) ? _filePlayer : new MediaPlayer(_shareVlc);
        _active = _filePlayer;
        Hook(_filePlayer);
        if (!ReferenceEquals(_sharePlayer, _filePlayer))
        {
            Hook(_sharePlayer!);
        }

        if (_view != null)
        {
            _view.MediaPlayer = _active;
        }
    }

    public void Attach(VideoView view)
    {
        _view = view;
        if (_active != null)
        {
            view.MediaPlayer = _active;
        }
    }

    public void PlayFile(string indexedPath, string localPath, double? resume)
    {
        if (_fileVlc == null || _filePlayer == null)
        {
            PlaybackError = "This video couldn't be played.";
            Changed?.Invoke();
            return;
        }

        Play(indexedPath, _filePlayer, new Media(_fileVlc, localPath, FromType.FromPath), resume, fromShare: false, failure: "This video couldn't be played.");
    }

    public void PlayShare(string indexedPath, string mrl, IReadOnlyList<string> options, double? resume, string failure)
    {
        if (_shareVlc == null || _sharePlayer == null)
        {
            PlaybackError = failure;
            Changed?.Invoke();
            return;
        }

        var media = new Media(_shareVlc, mrl, FromType.FromLocation);
        foreach (var option in options)
        {
            media.AddOption(option);
        }

        media.AddOption(NetworkPlayback.ShareCachingOption);
        media.AddOption(NetworkPlayback.SharePrefetchOption);
        Play(indexedPath, _sharePlayer, media, resume, fromShare: true, failure: failure);
    }

    public void TogglePause()
    {
        if (_active == null)
        {
            return;
        }

        if (_active.IsPlaying)
        {
            _active.Pause();
            Capture();
        }
        else
        {
            _active.Play();
        }

        Changed?.Invoke();
    }

    public void Seek(double seconds)
    {
        if (_active == null || !double.IsFinite(seconds) || seconds < 0)
        {
            return;
        }

        _active.Time = (long)(seconds * 1000);
        Changed?.Invoke();
    }

    public void Skip(double seconds)
    {
        if (_active == null)
        {
            return;
        }

        var position = _active.Time / 1000.0;
        var target = Math.Max(0, position + seconds);
        if (_active.Length > 0)
        {
            target = Math.Min(target, _active.Length / 1000.0);
        }

        Seek(target);
    }

    public (double Position, double? Duration) Times()
    {
        if (_active == null)
        {
            return (0, null);
        }

        var position = Math.Max(0, _active.Time / 1000.0);
        double? duration = _active.Length > 0 ? _active.Length / 1000.0 : null;
        return (position, duration);
    }

    public void Stop()
    {
        Capture();
        _active?.Stop();
        _indexedPath = null;
        _pendingResume = null;
        _media?.Dispose();
        _media = null;
        PlaybackError = null;
        Changed?.Invoke();
    }

    public void Dispose()
    {
        _media?.Dispose();
        _filePlayer?.Dispose();
        if (!ReferenceEquals(_sharePlayer, _filePlayer))
        {
            _sharePlayer?.Dispose();
        }

        _fileVlc?.Dispose();
        if (!ReferenceEquals(_shareVlc, _fileVlc))
        {
            _shareVlc?.Dispose();
        }

        _filePlayer = null;
        _sharePlayer = null;
        _fileVlc = null;
        _shareVlc = null;
        _active = null;
    }

    private void Play(string indexedPath, MediaPlayer player, Media media, double? resume, bool fromShare, string failure)
    {
        Capture();
        _active?.Stop();
        _media?.Dispose();
        _media = media;
        _indexedPath = indexedPath;
        _fromShare = fromShare;
        _failure = failure;
        _pendingResume = resume is >= WatchRules.MinimumProgress ? resume : null;
        _didSeek = _pendingResume == null;
        _markedEnded = false;
        _lastRecord = DateTime.MinValue;
        PlaybackError = null;
        _active = player;
        if (_view != null)
        {
            _view.MediaPlayer = player;
        }

        if (!player.Play(media))
        {
            PlaybackError = failure;
            _indexedPath = null;
            Changed?.Invoke();
            return;
        }

        Changed?.Invoke();
    }

    private void Hook(MediaPlayer player)
    {
        player.TimeChanged += (_, _) => OnUi(OnTick);
        player.LengthChanged += (_, _) => OnUi(() => Changed?.Invoke());
        player.Playing += (_, _) => OnUi(OnTick);
        player.Paused += (_, _) => OnUi(() =>
        {
            Capture();
            Changed?.Invoke();
        });
        player.Stopped += (_, _) => OnUi(() => Changed?.Invoke());
        player.EndReached += (_, _) => OnUi(OnEnded);
        player.EncounteredError += (_, _) => OnUi(() =>
        {
            if (_indexedPath != null && PlaybackError == null)
            {
                PlaybackError = _failure;
            }

            Changed?.Invoke();
        });
    }

    private void OnTick()
    {
        if (_active != null && !_didSeek && _pendingResume is double resume && (_active.State == VLCState.Playing || _active.State == VLCState.Paused))
        {
            _didSeek = true;
            _active.Time = (long)(resume * 1000);
        }

        if (DateTime.UtcNow - _lastRecord >= TimeSpan.FromSeconds(2))
        {
            Capture();
        }

        Clock?.Invoke();
    }

    private void OnEnded()
    {
        if (_markedEnded || _indexedPath == null)
        {
            return;
        }

        _markedEnded = true;
        Sampled?.Invoke(_indexedPath, WatchRules.MarkWatched());
        Changed?.Invoke();
    }

    private void Capture()
    {
        if (_indexedPath == null || _active == null)
        {
            return;
        }

        var (position, duration) = Times();
        var progress = WatchRules.Record(position, duration);
        if (progress == null)
        {
            return;
        }

        _lastRecord = DateTime.UtcNow;
        Sampled?.Invoke(_indexedPath, progress);
    }

    private void OnUi(Action action)
    {
        if (_queue.HasThreadAccess)
        {
            action();
        }
        else
        {
            _queue.TryEnqueue(() => action());
        }
    }
}
