using System.Runtime.InteropServices;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Input;
using Windows.Graphics;

namespace YouTubeDLViewer;

public sealed partial class MainPage
{
    private Window? _duplicatesWindow;

    private void Duplicates_Click(object sender, RoutedEventArgs e) => ShowDuplicates();

    private void Duplicates_Invoked(KeyboardAccelerator sender, KeyboardAcceleratorInvokedEventArgs args)
    {
        args.Handled = true;
        if (_session.HasLibrary && !_session.OpenVisible)
        {
            ShowDuplicates();
        }
    }

    private void ShowDuplicates()
    {
        if (_duplicatesWindow != null)
        {
            _duplicatesWindow.Activate();
            return;
        }

        var view = new DuplicatesView(_session, ShowInLibrary);
        var window = new Window { Title = "Duplicates", Content = view };
        window.Closed += (_, _) =>
        {
            view.Close();
            _duplicatesWindow = null;
        };
        var scale = GetDpiForWindow(WinRT.Interop.WindowNative.GetWindowHandle(window)) / 96.0;
        window.AppWindow.Resize(new SizeInt32((int)(1120 * scale), (int)(760 * scale)));
        if (window.AppWindow.Presenter is OverlappedPresenter presenter)
        {
            presenter.PreferredMinimumWidth = (int)(860 * scale);
            presenter.PreferredMinimumHeight = (int)(520 * scale);
        }

        var icon = Path.Combine(AppContext.BaseDirectory, "Assets", "AppIcon.ico");
        if (File.Exists(icon))
        {
            window.AppWindow.SetIcon(icon);
        }

        _duplicatesWindow = window;
        window.Activate();
    }

    /// <summary>The app stays open until its last window closes, so this one goes with the main window.</summary>
    private void CloseDuplicates() => _duplicatesWindow?.Close();

    private async void ShowInLibrary(long id)
    {
        App.Window?.Activate();
        await _session.ShowVideo(id);
        if (!_session.IsGrid && _session.Rows.FirstOrDefault(row => row.Id == id) is { } row)
        {
            VideoList.ScrollIntoView(row);
        }
    }

    [DllImport("user32.dll")]
    private static extern uint GetDpiForWindow(nint window);
}
