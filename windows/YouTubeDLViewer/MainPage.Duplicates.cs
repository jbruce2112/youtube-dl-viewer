using Microsoft.UI.Xaml;
using Windows.Graphics;

namespace YouTubeDLViewer;

public sealed partial class MainPage
{
    private Window? _duplicatesWindow;

    private void ShowDuplicates()
    {
        if (!_session.CanUseIndex)
        {
            return;
        }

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
        SideWindow.Prepare(window, new SizeInt32(1120, 760), new SizeInt32(860, 520));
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
}
