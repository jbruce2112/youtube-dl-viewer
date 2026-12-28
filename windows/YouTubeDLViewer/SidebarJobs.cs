using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace YouTubeDLViewer;

/// <summary>Something the server does by itself.</summary>
/// <param name="Name">What the buttons are for, as a screen reader says it.</param>
/// <param name="Text">Null when there is nothing to say.</param>
/// <param name="Progress">From 0 to 1 while it runs. Null when it does not.</param>
/// <param name="NeedsAttention">It ended with something to report, or it is paused.</param>
public sealed record ServerJob(string Name, string? Text, double? Progress, bool NeedsAttention, string? ActionTitle = null, Action? Action = null)
{
    public bool IsFinished => Progress == null && !NeedsAttention;
}

/// <summary>
/// The bottom of the sidebar, as in the Mac app. A job that is running, or that ended with something to report, gets its own
/// row. The finished ones share one line, which opens to show what they did.
/// </summary>
public sealed class SidebarJobs : StackPanel
{
    private readonly StackPanel _open = new() { Spacing = 10 };
    private readonly StackPanel _finished = new() { Spacing = 6, Margin = new Thickness(22, 0, 0, 0), Visibility = Visibility.Collapsed };
    private readonly TextBlock _summary = new() { FontSize = 12, VerticalAlignment = VerticalAlignment.Center };
    private readonly FontIcon _chevron = new() { FontSize = 9, Glyph = "\uE76C", VerticalAlignment = VerticalAlignment.Center };
    private readonly Button _line;

    public SidebarJobs()
    {
        Spacing = 8;
        Padding = new Thickness(14, 10, 14, 12);
        Visibility = Visibility.Collapsed;
        var words = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        words.Children.Add(new FontIcon { FontSize = 14, Glyph = "\uE930", VerticalAlignment = VerticalAlignment.Center });
        words.Children.Add(_summary);
        words.Children.Add(_chevron);
        _line = new Button
        {
            Content = words,
            Opacity = 0.7,
            Style = (Style)Application.Current.Resources["TextBlockButtonStyle"],
            Padding = new Thickness(0, 2, 6, 2),
            Foreground = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["TextFillColorPrimaryBrush"],
        };
        ToolTipService.SetToolTip(_line, "Tags, comments, thumbnails, and subjects");
        _line.Click += (_, _) =>
        {
            var opens = _finished.Visibility == Visibility.Collapsed;
            _finished.Visibility = opens ? Visibility.Visible : Visibility.Collapsed;
            _chevron.Glyph = opens ? "\uE70D" : "\uE76C";
        };
        Children.Add(_open);
        Children.Add(_line);
        Children.Add(_finished);
    }

    public void Show(IEnumerable<ServerJob> jobs)
    {
        var shown = jobs.Where(job => job.Text != null).ToList();
        var open = shown.Where(job => !job.IsFinished).ToList();
        var finished = shown.Where(job => job.IsFinished).ToList();
        Fill(_open, open);
        Fill(_finished, finished);
        _open.Visibility = open.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        _line.Visibility = finished.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        // An empty panel takes no room, so an opened list stays open while its jobs run again.
        _summary.Text = open.Count == 0 ? "Everything is up to date" : "The rest is up to date";
        AutomationProperties.SetName(_line, _summary.Text);
        Visibility = shown.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    /// <summary>The rows are kept, because progress arrives every second and a new button would lose a click.</summary>
    private static void Fill(StackPanel panel, IReadOnlyList<ServerJob> jobs)
    {
        while (panel.Children.Count > jobs.Count)
        {
            panel.Children.RemoveAt(panel.Children.Count - 1);
        }

        while (panel.Children.Count < jobs.Count)
        {
            panel.Children.Add(new Row());
        }

        for (var i = 0; i < jobs.Count; i++)
        {
            ((Row)panel.Children[i]).Show(jobs[i]);
        }
    }

    private sealed class Row : StackPanel
    {
        private readonly ProgressBar _bar = new() { Maximum = 1 };
        private readonly TextBlock _text = new() { FontSize = 12, Opacity = 0.7, TextWrapping = TextWrapping.Wrap };
        private readonly Button _button = new() { FontSize = 12, Padding = new Thickness(0, 1, 6, 1), Style = (Style)Application.Current.Resources["TextBlockButtonStyle"] };
        private Action? _action;

        public Row()
        {
            Spacing = 4;
            _button.Click += (_, _) => _action?.Invoke();
            Children.Add(_bar);
            Children.Add(_text);
            Children.Add(_button);
        }

        public void Show(ServerJob job)
        {
            _bar.Visibility = job.Progress == null ? Visibility.Collapsed : Visibility.Visible;
            _bar.Value = job.Progress ?? 0;
            _text.Text = job.Text ?? "";
            _action = job.Action;
            _button.Visibility = job.Action == null ? Visibility.Collapsed : Visibility.Visible;
            _button.Content = job.ActionTitle;
            AutomationProperties.SetName(_button, job.ActionTitle + " " + job.Name);
        }
    }
}
