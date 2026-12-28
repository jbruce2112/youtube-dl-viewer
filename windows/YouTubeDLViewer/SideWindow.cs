using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Windows.Graphics;

namespace YouTubeDLViewer;

/// <summary>What Library Status and Duplicates have in common as windows of their own.</summary>
public static class SideWindow
{
    /// <summary>
    /// Opens the window in the middle of the display that the main window is on, and never larger than that display.
    /// Sizes are in the units of the layout, so a display that is scaled up gets a larger window.
    /// </summary>
    public static void Prepare(Window window, SizeInt32 size, SizeInt32 least)
    {
        var appWindow = window.AppWindow;
        // Without this the title bar stays white in dark mode.
        appWindow.TitleBar.PreferredTheme = TitleBarTheme.UseDefaultAppMode;
        var scale = App.Window?.Content?.XamlRoot?.RasterizationScale ?? 1;
        var work = DisplayArea.GetFromWindowId((App.Window?.AppWindow ?? appWindow).Id, DisplayAreaFallback.Nearest).WorkArea;
        var width = Math.Min((int)(size.Width * scale), work.Width);
        var height = Math.Min((int)(size.Height * scale), work.Height);
        appWindow.MoveAndResize(new RectInt32(work.X + (work.Width - width) / 2, work.Y + (work.Height - height) / 2, width, height));
        if (appWindow.Presenter is OverlappedPresenter presenter)
        {
            presenter.PreferredMinimumWidth = Math.Min((int)(least.Width * scale), work.Width);
            presenter.PreferredMinimumHeight = Math.Min((int)(least.Height * scale), work.Height);
        }

        var icon = Path.Combine(AppContext.BaseDirectory, "Assets", "AppIcon.ico");
        if (File.Exists(icon))
        {
            appWindow.SetIcon(icon);
        }
    }
}
