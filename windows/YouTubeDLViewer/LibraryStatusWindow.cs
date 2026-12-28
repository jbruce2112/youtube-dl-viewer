using System.Globalization;
using System.Text.Json;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace YouTubeDLViewer;

/// <summary>Figures for the whole library. The index server works them out, and this window asks again while it is open.</summary>
public sealed class LibraryStatusWindow : Window
{
    private readonly LibrarySession _session;
    private readonly Action<long> _showVideo;
    private readonly Action _reviewDuplicates;
    private readonly StackPanel _body = new() { Spacing = 20, Padding = new Thickness(20) };
    private readonly HashSet<string> _expanded = [];
    private readonly DispatcherTimer _timer = new();
    private string? _library;
    private string _shown = "";
    private LibraryStats? _stats;
    private int _loading;
    private bool _closed;

    public LibraryStatusWindow(LibrarySession session, Action<long> showVideo, Action reviewDuplicates)
    {
        _session = session;
        _showVideo = showVideo;
        _reviewDuplicates = reviewDuplicates;
        Title = "Library Status";
        SystemBackdrop = new MicaBackdrop();
        Content = new ScrollViewer { Content = _body, HorizontalScrollMode = ScrollMode.Disabled };
        var scale = App.Window?.Content?.XamlRoot?.RasterizationScale ?? 1;
        AppWindow.Resize(new Windows.Graphics.SizeInt32((int)(760 * scale), (int)(820 * scale)));
        if (AppWindow.Presenter is Microsoft.UI.Windowing.OverlappedPresenter presenter)
        {
            presenter.PreferredMinimumWidth = (int)(620 * scale);
            presenter.PreferredMinimumHeight = (int)(480 * scale);
        }

        var icon = Path.Combine(AppContext.BaseDirectory, "Assets", "AppIcon.ico");
        if (File.Exists(icon))
        {
            AppWindow.SetIcon(icon);
        }

        _timer.Tick += (_, _) => Load();
        _session.Changed += LibraryMayHaveChanged;
        Closed += (_, _) =>
        {
            _closed = true;
            _timer.Stop();
            _session.Changed -= LibraryMayHaveChanged;
        };
        Load();
    }

    private void LibraryMayHaveChanged()
    {
        if (_session.OpenLibraryKey != _library)
        {
            Load();
        }
    }

    private async void Load()
    {
        var ticket = ++_loading;
        _timer.Stop();
        if (_library != _session.OpenLibraryKey || _stats == null)
        {
            _library = _session.OpenLibraryKey;
            _stats = null;
            _shown = "";
            _body.Children.Clear();
            _body.Children.Add(new ProgressRing { IsActive = true, HorizontalAlignment = HorizontalAlignment.Center });
        }

        string? problem = null;
        try
        {
            var loaded = await _session.Stats();
            if (ticket != _loading || _closed)
            {
                return;
            }

            _stats = loaded;
            problem = loaded == null ? "Set the index server in Settings." : null;
        }
        catch (StoreError ex)
        {
            if (ticket != _loading || _closed)
            {
                return;
            }

            problem = ex.Message;
        }

        Show(problem);
        _timer.Interval = TimeSpan.FromSeconds(_stats?.MediaReading == true ? 5 : 30);
        _timer.Start();
    }

    private void Show(string? problem)
    {
        // The same figures again leave the page as it is, with its open lists and tooltips.
        var shown = problem + JsonSerializer.Serialize(_stats);
        if (shown == _shown)
        {
            return;
        }

        _shown = shown;
        _body.Children.Clear();
        if (problem != null)
        {
            _body.Children.Add(Muted(problem));
        }

        if (_stats is not { } stats)
        {
            return;
        }

        AddOverview(stats);
        AddFormats(stats);
        AddCoverage(stats);
        AddSpace(stats);
        AddMonths(stats);
        AddCleanup(stats);
        _body.Children.Add(Muted(stats.LastScan is { } scan ? "Last rescan: " + Format.FileTimestamp(scan) : "Not scanned yet"));
    }

    private void AddOverview(LibraryStats stats)
    {
        var tiles = new Grid { ColumnSpacing = 12 };
        void Tile(string title, string value, string? note)
        {
            var tile = new StackPanel { Spacing = 4 };
            tile.Children.Add(Muted(title));
            tile.Children.Add(new TextBlock { Text = value, FontSize = 22, FontWeight = FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap });
            if (note != null)
            {
                tile.Children.Add(Caption(note));
            }

            Grid.SetColumn(tile, tiles.ColumnDefinitions.Count);
            tiles.ColumnDefinitions.Add(new ColumnDefinition());
            tiles.Children.Add(tile);
        }

        Tile("Videos", Format.Decimal(stats.Videos), null);
        Tile("Size", Format.Bytes(stats.Bytes), stats.FreeBytes is { } free ? Format.Bytes(free) + " free on the server" : null);
        Tile("Running time", LibraryStats.Hours(stats.TotalSeconds),
            stats.UnknownLengths > 0 ? Format.Decimal(stats.UnknownLengths) + " have no known length" : null);
        Tile("Time watched", LibraryStats.Hours(stats.WatchedSeconds),
            LibraryStats.Percent(stats.WatchedSeconds, stats.TotalSeconds) + " of the running time");
        var overview = new StackPanel { Spacing = 8 };
        overview.Children.Add(tiles);
        overview.Children.Add(Caption(
            $"{Format.Decimal(stats.WatchedVideos)} watched and {Format.Decimal(stats.InProgressVideos)} in progress. "
            + "Time watched is the full length of each watched video plus how far you are into the others. Watching a video twice counts once."));
        _body.Children.Add(overview);
    }

    private void AddFormats(LibraryStats stats)
    {
        var section = Section("Formats");
        if (!stats.MediaReaderInstalled)
        {
            section.Children.Add(Muted("Install ffmpeg on the index server to see codecs and resolutions."));
        }
        else if (stats.MediaPending > 0)
        {
            var left = Format.Decimal(stats.MediaPending);
            section.Children.Add(Muted(stats.MediaReading
                ? $"The server is reading the files. {left} left."
                : $"{left} not read yet. Rescan to read them."));
        }

        if (stats.VideoCodecs.Count > 0)
        {
            AddBreakdown(section, "Video", stats.VideoCodecs);
            AddBreakdown(section, "Resolution", stats.Resolutions);
            AddBreakdown(section, "Audio", stats.AudioCodecs);
        }
    }

    private static void AddBreakdown(StackPanel section, string title, IReadOnlyList<LibraryStats.Share> shares)
    {
        var total = shares.Sum(share => share.Videos);
        section.Children.Add(Muted(title));
        foreach (var share in shares)
        {
            section.Children.Add(Bar(share.Name, share.Videos, total,
                $"{LibraryStats.Percent(share.Videos, total)} · {Format.Decimal(share.Videos)} · {Format.Bytes(share.Bytes)}"));
        }
    }

    private void AddCoverage(LibraryStats stats)
    {
        // Everything except the files with no thumbnail and no picture to make one from.
        var soundOnly = stats.SoundOnlyWithoutThumbnail ?? 0;
        var pictured = stats.Videos - soundOnly;
        var section = Section("Thumbnails");
        void Row(string name, int count, int whole) => section.Children.Add(
            Bar(name, count, whole, $"{LibraryStats.Percent(count, whole)} · {Format.Decimal(count)}"));

        Row("With a thumbnail", pictured - stats.MissingThumbnails, pictured);
        // An image beside the video came from YouTube with the download.
        Row("From YouTube", stats.DownloadedThumbnails + stats.SidecarThumbnails, pictured);
        Row("Made by the server", stats.ServerThumbnails, pictured);
        Row("No thumbnail", stats.MissingThumbnails, pictured);
        if (soundOnly > 0)
        {
            section.Children.Add(Caption(soundOnly == 1
                ? "1 sound-only file without a thumbnail is not counted here."
                : $"{Format.Decimal(soundOnly)} sound-only files without a thumbnail are not counted here."));
        }

        section = Section("Details");
        Row("Comments", stats.WithComments, stats.Videos);
        Row("YouTube tags", stats.WithTags, stats.Videos);
        Row("Subjects", stats.WithSubjects, stats.Videos);
        section.Children.Add(Caption(
            $"{Format.Decimal(stats.CommentsChecked - stats.WithComments)} videos were checked and have no comments. "
            + $"{Format.Decimal(stats.Videos - stats.CommentsChecked)} have not been checked."));
    }

    private void AddSpace(LibraryStats stats)
    {
        var section = Section("Space");
        if (stats.FreeBytes is { } free && stats.VolumeBytes is > 0 and { } volume)
        {
            section.Children.Add(Bar("Disk used", volume - free, volume, $"{Format.Bytes(free)} free of {Format.Bytes(volume)}"));
        }

        section.Children.Add(Muted(stats.ChannelCount > stats.Channels.Count
            ? $"Largest channels, of {Format.Decimal(stats.ChannelCount)}"
            : "Channels"));
        foreach (var channel in stats.Channels)
        {
            section.Children.Add(Bar(channel.Name, channel.Bytes, stats.Bytes,
                $"{LibraryStats.Percent(channel.Bytes, stats.Bytes)} · {Format.Decimal(channel.Videos)} · {Format.Bytes(channel.Bytes)}"));
        }
    }

    private void AddMonths(LibraryStats stats)
    {
        var section = Section("Added per month");
        section.Children.Add(Muted($"{Format.Decimal(stats.AddedByMonth.Sum(month => month.Videos))} in the last 24 months"));
        const double height = 140;
        var most = Math.Max(1, stats.AddedByMonth.Select(month => month.Videos).DefaultIfEmpty().Max());
        var chart = new Grid { ColumnSpacing = 3 };
        chart.RowDefinitions.Add(new RowDefinition { Height = new GridLength(height) });
        chart.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        foreach (var month in stats.AddedByMonth)
        {
            var column = chart.ColumnDefinitions.Count;
            chart.ColumnDefinitions.Add(new ColumnDefinition());
            var known = DateTime.TryParseExact(month.Month, "yyyy-MM", CultureInfo.InvariantCulture, DateTimeStyles.None, out var date);
            var words = (known ? date.ToString("MMMM yyyy") : month.Month) + ": " + Format.Decimal(month.Videos);
            // The whole column answers the pointer, so a short bar is as easy to read as a tall one.
            var area = new Grid { Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent) };
            area.Children.Add(new Border
            {
                Height = month.Videos == 0 ? 0 : Math.Max(2, height * month.Videos / most),
                VerticalAlignment = VerticalAlignment.Bottom,
                CornerRadius = new CornerRadius(2, 2, 0, 0),
                Background = Theme("AccentFillColorDefaultBrush"),
            });
            ToolTipService.SetToolTip(area, words);
            AutomationProperties.SetName(area, words);
            Grid.SetColumn(area, column);
            chart.Children.Add(area);
            if (known && date.Month is 1 or 7)
            {
                var label = Caption(date.ToString(date.Month == 1 ? "yyyy" : "MMM"));
                label.TextWrapping = TextWrapping.NoWrap;
                Grid.SetRow(label, 1);
                Grid.SetColumn(label, column);
                Grid.SetColumnSpan(label, 3);
                chart.Children.Add(label);
            }
        }

        section.Children.Add(chart);
        section.Children.Add(Caption(
            "This goes by the date on each file. yt-dlp has often set that to the date of the video on YouTube, so older downloads can land in an earlier month."));
    }

    private void AddCleanup(LibraryStats stats)
    {
        var section = Section("Cleanup");
        var copies = stats.Duplicates.SelectMany(group => group.Copies
            .Select(item => new Line(item.Title, item.Id))
            .Append(new Line($"{Format.Bytes(group.ExtraBytes)} without the largest copy", null))).ToList();
        section.Children.Add(List("copies", "Extra copies of the same video: " + Format.Decimal(stats.DuplicateFiles)
            + (stats.DuplicateFiles > 0 ? $" ({Format.Bytes(stats.DuplicateBytes)})" : ""), copies));
        var review = new HyperlinkButton { Content = "Review Duplicates" };
        ToolTipService.SetToolTip(review, "Compare copies and list the files to delete");
        review.Click += (_, _) => _reviewDuplicates();
        section.Children.Add(review);
        section.Children.Add(List("gone", "No longer on YouTube: " + Format.Decimal(stats.Gone.Count), Lines(stats.Gone)));
        section.Children.Add(Caption(
            $"The server checks each video about every 3 months. YouTube has answered for {Format.Decimal(stats.AvailabilityChecked)} "
            + $"of {Format.Decimal(stats.WithYouTubeID)} so far. Private videos count as gone."));
        section.Children.Add(List("unreadable", "Files the server couldn't read: " + Format.Decimal(stats.Unreadable.Count), Lines(stats.Unreadable)));
    }

    private static List<Line> Lines(IEnumerable<LibraryStats.Item> items) =>
        items.Select(item => new Line(item.Title, item.Id)).ToList();

    /// <summary>A title that opens into a list. The list scrolls by itself, because it can hold thousands of videos.</summary>
    private Expander List(string key, string title, IReadOnlyList<Line> lines)
    {
        var expander = new Expander
        {
            Header = title,
            IsEnabled = lines.Count > 0,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
        };
        void Fill()
        {
            var list = new ListView { ItemsSource = lines, MaxHeight = 320, SelectionMode = ListViewSelectionMode.None, IsItemClickEnabled = true };
            list.ItemClick += (_, e) =>
            {
                if (e.ClickedItem is Line { Id: { } id })
                {
                    _showVideo(id);
                }
            };
            ToolTipService.SetToolTip(list, "Show this video in the library");
            expander.Content = list;
        }

        if (lines.Count > 0 && _expanded.Contains(key))
        {
            Fill();
            expander.IsExpanded = true;
        }

        expander.Expanding += (_, _) =>
        {
            _expanded.Add(key);
            if (expander.Content == null)
            {
                Fill();
            }
        };
        expander.Collapsed += (_, _) => _expanded.Remove(key);
        return expander;
    }

    private StackPanel Section(string title)
    {
        var section = new StackPanel { Spacing = 8 };
        section.Children.Add(new Border { Height = 1, Background = Theme("DividerStrokeColorDefaultBrush") });
        section.Children.Add(new TextBlock { Text = title, FontSize = 16, FontWeight = FontWeights.SemiBold });
        _body.Children.Add(section);
        return section;
    }

    /// <summary>One labeled bar. The bar is the share of the whole, and the text beside it says the same thing.</summary>
    private static Grid Bar(string name, double part, double whole, string value)
    {
        var fraction = LibraryStats.Fraction(part, whole);
        var row = new Grid { ColumnSpacing = 10 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(170) });
        row.ColumnDefinitions.Add(new ColumnDefinition());
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(210) });
        var label = new TextBlock { Text = name, TextTrimming = TextTrimming.CharacterEllipsis };
        ToolTipService.SetToolTip(label, name);
        row.Children.Add(label);

        var track = new Grid { Height = 8, CornerRadius = new CornerRadius(3), Background = Theme("DividerStrokeColorDefaultBrush") };
        track.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(fraction, GridUnitType.Star) });
        track.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1 - fraction, GridUnitType.Star) });
        if (fraction > 0)
        {
            track.Children.Add(new Border { MinWidth = 2, CornerRadius = new CornerRadius(3), Background = Theme("AccentFillColorDefaultBrush") });
        }

        Grid.SetColumn(track, 1);
        row.Children.Add(track);
        var words = Muted(value);
        words.HorizontalAlignment = HorizontalAlignment.Right;
        Grid.SetColumn(words, 2);
        row.Children.Add(words);
        AutomationProperties.SetName(row, name + ", " + value);
        return row;
    }

    private static TextBlock Muted(string text) => new() { Text = text, Opacity = 0.75, TextWrapping = TextWrapping.Wrap };

    private static TextBlock Caption(string text) => new() { Text = text, Opacity = 0.7, FontSize = 12, TextWrapping = TextWrapping.Wrap };

    private static Brush Theme(string key) => (Brush)Application.Current.Resources[key];

    /// <summary>One line of a list. A line without an id is a note.</summary>
    private sealed record Line(string Title, long? Id)
    {
        public override string ToString() => Title;
    }
}
