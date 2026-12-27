using System.ComponentModel;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.UI.Text;

namespace YouTubeDLViewer;

/// <summary>
/// Compares copies of the same video, marks the ones to delete, and lists their files.
/// The server finds the copies and keeps the marks. Nothing here deletes a file.
/// </summary>
public sealed partial class DuplicatesView : UserControl
{
    private const double CopyWidth = 250;

    private readonly LibrarySession _session;
    private readonly Action<long> _showInLibrary;
    private readonly SemaphoreSlim _oneAtATime = new(1, 1);
    private readonly List<CheckBox> _marks = [];
    private (RemoteIndex? Server, DateTime? Scan) _source;
    private DuplicateReport? _report;
    private List<DuplicateRow> _rows = [];
    private string? _shownGroup;
    private string? _problem;
    private int _waiting;
    private bool _binding;
    private bool _listingFiles;
    private CancellationTokenSource _following = new();

    public DuplicatesView(LibrarySession session, Action<long> showInLibrary)
    {
        _session = session;
        _showInLibrary = showInLibrary;
        InitializeComponent();
        _session.Changed += FollowLibrary;
        _source = (_session.Server, _session.LastScan);
        Start();
    }

    private DuplicateGroup? Selected =>
        GroupList.SelectedItem is DuplicateRow { Key: { } key } ? _report?.Groups.FirstOrDefault(group => group.Key == key) : null;

    /// <summary>The window closed.</summary>
    public void Close()
    {
        _session.Changed -= FollowLibrary;
        _following.Cancel();
    }

    /// <summary>The list is asked for again when another library opens or a rescan ends.</summary>
    private void FollowLibrary()
    {
        var source = (_session.Server, _session.LastScan);
        if (source == _source)
        {
            return;
        }

        if (!ReferenceEquals(source.Server, _source.Server))
        {
            // Marks go by id, and an id means another video in another library.
            _report = null;
            _problem = null;
        }

        _source = source;
        Start();
    }

    private async void Start()
    {
        _following.Cancel();
        _following = new CancellationTokenSource();
        var stop = _following.Token;
        ReadingBar.Visibility = Visibility.Collapsed;
        await Reload();
        await FollowReading(stop);
    }

    private Task Reload() => Update(server => server.Duplicates());

    /// <summary>
    /// Asks how far the server is until it has read every file, then compares the copies again.
    /// The comparison stays put until then, so a column can't change places under the pointer.
    /// </summary>
    private async Task FollowReading(CancellationToken stop)
    {
        var wasReading = false;
        while (!stop.IsCancellationRequested && _session.Server is { } server)
        {
            var pause = 5;
            try
            {
                var status = await server.MediaReading();
                if (stop.IsCancellationRequested)
                {
                    return;
                }

                if (status.MediaPending == 0)
                {
                    ReadingBar.Visibility = Visibility.Collapsed;
                    if (wasReading)
                    {
                        await Reload();
                    }

                    return;
                }

                wasReading = true;
                pause = status.MediaReading ? 5 : 30;
                ReadingBar.Visibility = Visibility.Visible;
                ReadingProgress.Visibility = status.MediaReaderInstalled ? Visibility.Visible : Visibility.Collapsed;
                ReadingProgress.Maximum = Math.Max(status.Videos, 1);
                ReadingProgress.Value = status.Videos - status.MediaPending;
                ReadingText.Text = status.Label;
            }
            catch (StoreError)
            {
                // Asked again after the pause.
            }

            try
            {
                await Task.Delay(TimeSpan.FromSeconds(pause), stop);
            }
            catch (OperationCanceledException)
            {
                return;
            }
        }
    }

    private void Mark(IReadOnlyList<long> ids, bool marked) => _ = Update(server => server.MarkDuplicates(ids, marked));

    /// <summary>Requests run one after another, so the answer shown last is also the newest.</summary>
    private async Task Update(Func<RemoteIndex, Task<DuplicateReport>> request)
    {
        var server = _session.Server;
        _waiting++;
        Show();
        await _oneAtATime.WaitAsync();
        try
        {
            if (server == null)
            {
                _problem = "Connect to the index server to review duplicates.";
            }
            else if (ReferenceEquals(server, _session.Server))
            {
                var report = await request(server);
                if (ReferenceEquals(server, _session.Server))
                {
                    _report = report;
                    _problem = null;
                }
            }
        }
        catch (StoreError ex)
        {
            if (ReferenceEquals(server, _session.Server))
            {
                _problem = ex.Message;
            }
        }
        finally
        {
            _oneAtATime.Release();
            _waiting--;
        }

        BindGroups();
        Show();
        ShowComparison();
    }

    private void Show()
    {
        var groups = _report?.Groups;
        Review.Visibility = groups is { Count: > 0 } ? Visibility.Visible : Visibility.Collapsed;
        Message.Visibility = groups is { Count: > 0 } ? Visibility.Collapsed : Visibility.Visible;
        Loading.Visibility = groups == null && _problem == null ? Visibility.Visible : Visibility.Collapsed;
        MessageTitle.Text = groups != null ? "No Duplicates" : _problem != null ? "Duplicates" : "";
        MessageDetail.Text = groups != null ? "No two files look like the same video." : _problem ?? "";

        var marked = _report?.MarkedCopies() ?? [];
        var extras = _report?.SuggestedExtras() ?? [];
        var idle = _waiting == 0;
        MarkedText.Text = $"{marked.Count} marked · {Format.Bytes(marked.Sum(copy => copy.FileSize))}";
        ProblemText.Text = _problem ?? "";
        ProblemText.Visibility = _problem == null ? Visibility.Collapsed : Visibility.Visible;
        SuggestedButton.Content = $"Mark Suggested ({extras.Count})";
        SuggestedButton.IsEnabled = idle && extras.Count > 0;
        ClearButton.IsEnabled = idle && marked.Count > 0;
        FilesButton.IsEnabled = idle && marked.Count > 0;
        RefreshButton.IsEnabled = idle;
        foreach (var mark in _marks)
        {
            mark.IsEnabled = idle;
        }
    }

    /// <summary>Rows that are still there stay the same objects, so marking a copy does not move the list.</summary>
    private void BindGroups()
    {
        var groups = _report?.Groups ?? [];
        var rows = new List<DuplicateRow>();
        AddSection("Same YouTube video", groups.Where(group => group.IsSameVideo).ToList());
        AddSection("Likely the same video", groups.Where(group => !group.IsSameVideo).ToList());
        var wanted = (GroupList.SelectedItem as DuplicateRow)?.Key;
        _binding = true;
        if (_rows.Select(row => (row.Key, row.Title)).SequenceEqual(rows.Select(row => (row.Key, row.Title))))
        {
            for (var i = 0; i < rows.Count; i++)
            {
                _rows[i].Take(rows[i]);
            }
        }
        else
        {
            _rows = rows;
            GroupList.ItemsSource = rows;
        }

        var selected = _rows.FirstOrDefault(row => row.Key != null && row.Key == wanted) ?? _rows.FirstOrDefault(row => row.Key != null);
        if (!ReferenceEquals(GroupList.SelectedItem, selected))
        {
            GroupList.SelectedItem = selected;
            if (selected != null)
            {
                GroupList.ScrollIntoView(selected);
            }
        }

        _binding = false;

        void AddSection(string title, List<DuplicateGroup> section)
        {
            rows.Add(new DuplicateRow { Title = $"{title} ({section.Count})" });
            rows.AddRange(section.Select(group => new DuplicateRow(group)));
        }
    }

    private void GroupList_ContainerContentChanging(ListViewBase sender, ContainerContentChangingEventArgs args) =>
        args.ItemContainer.IsEnabled = args.InRecycleQueue || args.Item is DuplicateRow { Key: not null };

    private void GroupList_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!_binding)
        {
            ShowComparison();
        }
    }

    // One column for each copy. Rows where the copies differ stand out.
    private void ShowComparison()
    {
        _marks.Clear();
        if (Selected is not { } group)
        {
            _shownGroup = null;
            Comparison.Content = null;
            return;
        }

        var panel = new StackPanel { Spacing = 14, HorizontalAlignment = HorizontalAlignment.Left };
        if (group.NoneStays)
        {
            panel.Children.Add(Note("Every copy is marked. Deleting all of them loses this video.", "\uE7BA", "SystemFillColorCautionBrush"));
        }

        if (group.Caution is { } caution)
        {
            panel.Children.Add(Note(caution, "\uE7B3", "TextFillColorSecondaryBrush"));
        }

        var table = new Grid { ColumnSpacing = 18, RowSpacing = 8 };
        table.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(90) });
        table.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        foreach (var copy in group.Copies)
        {
            table.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(CopyWidth) });
            Place(Heading(group, copy), 0, table.ColumnDefinitions.Count - 1);
        }

        AddRow("Length", copy => Format.Duration(copy.Duration));
        AddRow("Size", copy => Format.Bytes(copy.FileSize));
        AddRow("Bitrate", copy => copy.BitrateLabel);
        AddRow("Resolution", copy => copy.ResolutionLabel);
        AddRow("Video", copy => copy.VideoLabel);
        AddRow("Audio", copy => copy.AudioLabel);
        AddRow("Channel", copy => copy.Channel.Length == 0 ? "Unknown" : copy.Channel);
        AddRow("Uploaded", copy => copy.UploadDate is { } date && Format.IsoDay(date) is { } day ? day : "Unknown");
        AddRow("YouTube id", copy => copy.YoutubeID.Length == 0 ? "None" : copy.YoutubeID);
        AddRow("On YouTube", copy => copy.GoneFromYouTube switch { true => "Gone", false => "Yes", _ => "Not checked" });
        AddRow("Details file", copy => copy.HasInfoJSON ? "Yes" : "No");
        AddRow("Watched", copy => copy.WatchedLabel);
        AddRow("Favorite", copy => copy.IsFavorite ? "Yes" : "No");
        AddRow("File", copy => copy.Path);
        panel.Children.Add(table);
        panel.Children.Add(new TextBlock
        {
            Text = "Bitrate alone can mislead. AV1 and VP9 look as good as H.264 at a lower bitrate.",
            FontSize = 12,
            Opacity = 0.7,
        });
        Comparison.Content = panel;
        if (_shownGroup != group.Key)
        {
            _shownGroup = group.Key;
            Comparison.ChangeView(0, 0, null, disableAnimation: true);
        }

        void Place(FrameworkElement element, int row, int column)
        {
            Grid.SetRow(element, row);
            Grid.SetColumn(element, column);
            table.Children.Add(element);
        }

        void AddRow(string title, Func<DuplicateCopy, string> value)
        {
            var row = table.RowDefinitions.Count;
            table.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            Place(new TextBlock { Text = title, Opacity = 0.7 }, row, 0);
            var values = group.Copies.Select(value).ToList();
            var differs = values.Distinct().Count() > 1;
            for (var i = 0; i < values.Count; i++)
            {
                Place(
                    new TextBlock
                    {
                        Text = values[i],
                        FontWeight = differs ? FontWeights.SemiBold : FontWeights.Normal,
                        Opacity = differs ? 1 : 0.7,
                        TextWrapping = TextWrapping.Wrap,
                        IsTextSelectionEnabled = true,
                    },
                    row,
                    i + 1);
            }
        }
    }

    private static StackPanel Note(string text, string glyph, string brush)
    {
        var color = (Brush)Application.Current.Resources[brush];
        return new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            Children =
            {
                new FontIcon { Glyph = glyph, FontSize = 16, Foreground = color },
                new TextBlock { Text = text, Foreground = color, TextWrapping = TextWrapping.Wrap, MaxWidth = 620 },
            },
        };
    }

    private StackPanel Heading(DuplicateGroup group, DuplicateCopy copy)
    {
        var picture = new AspectBox
        {
            Width = CopyWidth,
            Opacity = copy.IsMarked ? 0.45 : 1,
            Children =
            {
                new Border
                {
                    CornerRadius = new CornerRadius(8),
                    Background = (Brush)Application.Current.Resources["ControlFillColorSecondaryBrush"],
                    Child = new Grid
                    {
                        Children =
                        {
                            new FontIcon { Glyph = copy.IsSoundOnly ? "\uE8D6" : "\uE8B2", FontSize = 32, Opacity = 0.6 },
                            new Poster
                            {
                                Stretch = Stretch.Uniform,
                                Thumbnail = copy.HasThumbnail ? ThumbnailImages.Key(copy.Id, copy.Path) : null,
                            },
                        },
                    },
                },
            },
        };
        var title = new TextBlock
        {
            Text = copy.Title,
            FontWeight = FontWeights.Medium,
            TextWrapping = TextWrapping.Wrap,
            TextTrimming = TextTrimming.CharacterEllipsis,
            MaxLines = 2,
            Height = 40,
        };
        ToolTipService.SetToolTip(title, copy.Title);
        var mark = new CheckBox { Content = "Delete this copy", IsChecked = copy.IsMarked, IsEnabled = _waiting == 0 };
        AutomationProperties.SetHelpText(mark, copy.Path);
        mark.Click += (_, _) => Mark([copy.Id], mark.IsChecked == true);
        _marks.Add(mark);
        var show = new HyperlinkButton { Content = "Show in Library", FontSize = 12, Padding = new Thickness(0) };
        show.Click += (_, _) => _showInLibrary(copy.Id);
        return new StackPanel
        {
            Spacing = 8,
            Children =
            {
                picture,
                title,
                mark,
                new TextBlock
                {
                    Text = copy == group.Copies[0] ? "Suggested to keep: " + group.SuggestionReason : "",
                    FontSize = 12,
                    Height = 34,
                    TextWrapping = TextWrapping.Wrap,
                    Foreground = (Brush)Application.Current.Resources["SystemFillColorSuccessBrush"],
                },
                show,
            },
        };
    }

    private void Refresh_Click(object sender, RoutedEventArgs e) => _ = Reload();

    private void Suggested_Click(object sender, RoutedEventArgs e) => Mark(_report?.SuggestedExtras() ?? [], true);

    private void Clear_Click(object sender, RoutedEventArgs e) =>
        Mark(_report?.MarkedCopies().Select(copy => copy.Id).ToList() ?? [], false);

    private async void Files_Click(object sender, RoutedEventArgs e)
    {
        // Only one dialog can be open in a window.
        if (_listingFiles || _session.Server is not { } server)
        {
            return;
        }

        _listingFiles = true;
        try
        {
            await new DuplicateFilesDialog(_session, server) { XamlRoot = XamlRoot }.ShowAsync();
        }
        finally
        {
            _listingFiles = false;
        }
    }
}

/// <summary>One group in the list, or the heading above a kind of group, which has no key.</summary>
public sealed class DuplicateRow : INotifyPropertyChanged
{
    public DuplicateRow()
    {
    }

    public DuplicateRow(DuplicateGroup group)
    {
        Key = group.Key;
        Title = group.Copies[0].Title;
        Detail = $"{group.Copies.Count} copies · {Format.Bytes(group.Copies.Sum(copy => copy.FileSize))}";
        NoneStays = group.NoneStays;
        var marked = group.Copies.Count(copy => copy.IsMarked);
        Marked = marked > 0 && !NoneStays ? $"{marked} marked" : "";
    }

    public event PropertyChangedEventHandler? PropertyChanged;

    public string? Key { get; }
    public string Title { get; init; } = "";
    public string Detail { get; private set; } = "";
    public string Marked { get; private set; } = "";
    public bool NoneStays { get; private set; }
    public FontWeight TitleWeight => Key == null ? FontWeights.SemiBold : FontWeights.Normal;
    public Visibility DetailVisibility => Key == null ? Visibility.Collapsed : Visibility.Visible;
    public Visibility WarningVisibility => NoneStays ? Visibility.Visible : Visibility.Collapsed;

    public void Take(DuplicateRow newer)
    {
        (Detail, Marked, NoneStays) = (newer.Detail, newer.Marked, newer.NoneStays);
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(Detail)));
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(Marked)));
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(WarningVisibility)));
    }
}
