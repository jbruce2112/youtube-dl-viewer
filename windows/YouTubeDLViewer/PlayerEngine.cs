using System.Globalization;
using System.Runtime.InteropServices;
using LibVLCSharp.Platforms.Windows;
using LibVLCSharp.Shared;
using Microsoft.UI.Xaml.Controls;

namespace YouTubeDLViewer;

/// <summary>
/// libVLC for one video, and the surface that it draws on. It is not used again for another video.
/// libVLC can take seconds to open or stop a video that comes from the network, so its calls run one after
/// another away from the window's thread. It starts only after the surface has a swap chain.
/// </summary>
public sealed class PlayerEngine
{
    private readonly Panel _host;
    private readonly VideoView _view = new();
    private readonly TaskCompletionSource<string[]> _surface = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private Action _failed = () => { };
    private Task _work = Task.CompletedTask;
    private DeviceReferences? _references;
    private LibVLC? _vlc;
    private MediaPlayer? _player;
    private Media? _media;
    private volatile bool _over;

    /// <summary>Call this on the window's thread.</summary>
    public PlayerEngine(Panel host)
    {
        _host = host;
        _view.Initialized += (_, args) => _surface.TrySetResult([.. args.SwapChainOptions]);
        host.Children.Add(_view);
    }

    /// <summary>Both actions are called on other threads.</summary>
    public void Start(string url, double start, Action<MediaPlayer> hook, Action failed)
    {
        _failed = failed;
        _work = Task.Run(async () =>
        {
            try
            {
                var options = await _surface.Task.WaitAsync(TimeSpan.FromSeconds(20));
                if (!_over)
                {
                    Open(options, url, start, hook);
                }
            }
            catch (Exception)
            {
                failed();
            }
        });
    }

    /// <summary>Does this after everything that was asked before it. Nothing happens once the video is over.</summary>
    public void Run(Action<MediaPlayer> action) => Then(() =>
    {
        if (!_over && _player is { } player)
        {
            action(player);
        }
    });

    /// <summary>Stops the video and takes its picture away. Call this on the window's thread.</summary>
    public Task End()
    {
        _over = true;
        _surface.TrySetCanceled();
        _view.Opacity = 0;
        Then(() =>
        {
            // The sound goes first, because stopping can take a while.
            _player?.SetAudioTrack(-1);
            _player?.Stop();
            _media?.Dispose();
            _player?.Dispose();
            _vlc?.Dispose();
            _references?.Return();
        });
        var queue = _view.DispatcherQueue;
        Then(() => queue.TryEnqueue(() =>
        {
            try
            {
                _host.Children.Remove(_view);
            }
            catch (COMException)
            {
                // The window has closed.
            }
        }));
        return _work;
    }

    private void Open(string[] options, string url, double start, Action<MediaPlayer> hook)
    {
        Core.Initialize();
        _references = new DeviceReferences(options);
        // Clock synchro is off so a jump in the file's timestamps does not stall the picture.
        _vlc = new LibVLC([.. options, "--clock-synchro=0"]);
        _player = new MediaPlayer(_vlc);
        hook(_player);
        _media = new Media(_vlc, url, FromType.FromLocation);
        _media.AddOption(NetworkPlayback.NetworkCachingOption);
        if (start > 0)
        {
            _media.AddOption(NetworkPlayback.StartOption(start));
        }

        if (!_player.Play(_media))
        {
            _failed();
        }
    }

    /// <summary>libVLC must not be called from its own events or while an earlier call is still running.</summary>
    private void Then(Action action)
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
                    _failed();
                }
            },
            CancellationToken.None,
            TaskContinuationOptions.None,
            TaskScheduler.Default);
    }

    /// <summary>
    /// Keeps the surface's Direct3D device alive while libVLC uses it.
    /// Each time libVLC 3 tries hardware decoding on a device that it was given, it releases that device once more than it should
    /// (D3dCreateDevice in its d3d11va.c). After a few times the device is gone while it is still in use.
    /// Then the next video has no picture, or the app ends. So this holds more references than libVLC can use up,
    /// and gives back what is left of them.
    /// </summary>
    private sealed class DeviceReferences
    {
        private const int Spare = 1000;
        private const string ContextOption = "--winrt-d3dcontext=0x";

        private readonly nint _device;
        private readonly int _held;

        public DeviceReferences(string[] options)
        {
            var option = options.First(option => option.StartsWith(ContextOption, StringComparison.Ordinal));
            var context = nint.Parse(option[ContextOption.Length..], NumberStyles.HexNumber, CultureInfo.InvariantCulture);
            // The fourth function of every ID3D11DeviceChild is GetDevice. The reference that it adds is one of the spare ones.
            var getDevice = Marshal.GetDelegateForFunctionPointer<GetDevice>(Marshal.ReadIntPtr(Marshal.ReadIntPtr(context), 3 * nint.Size));
            getDevice(context, out _device);
            for (var added = 2; added < Spare; added++)
            {
                Marshal.AddRef(_device);
            }

            _held = Marshal.AddRef(_device);
        }

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate void GetDevice(nint context, out nint device);

        /// <summary>Call this after libVLC has ended.</summary>
        public void Return()
        {
            Marshal.AddRef(_device);
            var taken = Math.Clamp(_held - Marshal.Release(_device), 0, Spare);
            for (var left = Spare - taken; left > 0; left--)
            {
                Marshal.Release(_device);
            }
        }
    }
}
