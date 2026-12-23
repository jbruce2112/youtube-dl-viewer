using LibVLCSharp.Platforms.Windows;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;

namespace YouTubeDLViewer;

public sealed partial class MainPage : Page
{
    private readonly LibrarySession _session;
    private bool _syncingSelection;
    private bool _sliderDragging;
    private bool _pointerOverChrome;
    private bool _fullScreen;
    private bool _handleDragging;
    private double _handleStart;
    private double _heightStart;
    private DispatcherTimer? _hideTimer;
    private readonly MenuFlyout _menu = new();
    private bool _applyingUi;
    private bool _started;
    private VideoView? _surface;
    private TaskCompletionSource<bool>? _surfaceReady;

    public MainPage()
    {
        InitializeComponent();
        _session = new LibrarySession(DispatcherQueue);
        _session.Changed += Refresh;
        _hideTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(2) };
        _hideTimer.Tick += (_, _) =>
        {
            if (!_pointerOverChrome && !_sliderDragging && _session.PlayerActive && !_session.PlayerPaused && _session.PlaybackError == null)
            {
                PlayerChrome.Opacity = 0;
            }
        };
        // Run after the window finishes composing. Opening LibVLC or rewriting the tree inside Loaded
        // races the compositor and fail-fasts with a stowed exception.
        Loaded += (_, _) =>
        {
            if (_started)
            {
                return;
            }

            _started = true;
            DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, () =>
            {
                _session.Startup();
                Refresh();
            });
        };
        Unloaded += (_, _) => _session.Shutdown();
        KeyDown += Page_KeyDown;
    }

    private nint WindowHandle =>
        WinRT.Interop.WindowNative.GetWindowHandle(App.Window);

    private void Refresh()
    {
        if (_applyingUi)
        {
            return;
        }

        _applyingUi = true;
        try
        {
        OpenPanel.Visibility = _session.OpenVisible ? Visibility.Visible : Visibility.Collapsed;
        Browser.Visibility = _session.OpenVisible ? Visibility.Collapsed : Visibility.Visible;
        VideoFolderBox.Text = _session.PendingVideoFolder ?? _session.VideoFolder ?? "";
        SetChecked(DefaultDataRadio, _session.PendingUseDefault);
        SetChecked(CustomDataRadio, !_session.PendingUseDefault);
        AppDataBox.Text = _session.PendingUseDefault
            ? AppDataStore.DefaultRoot()
            : _session.PendingAppData ?? "";
        AppDataBrowse.IsEnabled = !_session.PendingUseDefault;
        CatalogList.ItemsSource = null;
        CatalogList.ItemsSource = _session.CatalogChoices.Select(entry => entry.ArchivePath).ToList();
        CatalogPrompt.Visibility = _session.CatalogChoices.Count > 1 ? Visibility.Visible : Visibility.Collapsed;
        CatalogList.Visibility = CatalogPrompt.Visibility;
        OpenErrorText.Text = _session.OpenError ?? "";

        if (App.Window is MainWindow)
        {
            App.Window.Title = _session.FolderTitle;
        }

        MissingBanner.IsOpen = _session.FolderMissing && !_session.OpenVisible;
        ErrorBanner.Message = _session.ErrorMessage ?? "";
        ErrorBanner.IsOpen = !string.IsNullOrEmpty(_session.ErrorMessage);
        StatusText.Text = _session.StatusLine;
        PathText.Text = _session.VideoFolder ?? "";
        RescanButton.Visibility = _session.IsScanning ? Visibility.Collapsed : Visibility.Visible;
        StopButton.Visibility = _session.IsScanning ? Visibility.Visible : Visibility.Collapsed;
        FavoritesButton.Label = _session.FavoritesOnly ? "Showing favorites" : "Favorites";
        WatchFilterButton.Content = _session.WatchFilter switch
        {
            WatchFilter.Unfinished => "Still to watch",
            WatchFilter.InProgress => "In progress",
            WatchFilter.Watched => "Watched",
            _ => "All",
        };
        if (SearchBox.Text != _session.SearchText)
        {
            SearchBox.Text = _session.SearchText;
        }

        var scopeIndex = _session.SearchScope switch
        {
            SearchScope.Filename => 1,
            SearchScope.Metadata => 2,
            _ => 0,
        };
        if (ScopeBox.SelectedIndex != scopeIndex)
        {
            ScopeBox.SelectedIndex = scopeIndex;
        }
        GroupingText.Text = _session.GroupingNote ?? "";
        GroupButton.Content = _session.GroupingRunning ? "Stop grouping" : "Group subjects";
        GroupButton.IsEnabled = _session.HasLibrary && !_session.IsScanning;

        BindLists();
        var showRows = _session.ShowRows;
        VideoList.Visibility = showRows && !_session.IsGrid ? Visibility.Visible : Visibility.Collapsed;
        ListHeader.Visibility = VideoList.Visibility;
        GridScroller.Visibility = showRows && _session.IsGrid ? Visibility.Visible : Visibility.Collapsed;
        EmptyState.Visibility = showRows ? Visibility.Collapsed : Visibility.Visible;
        EmptyTitle.Text = _session.EmptyTitle;
        EmptyDetail.Text = _session.EmptyDetail;
        EmptyAction.Content = _session.HasLibrary ? (_session.IsScanning ? "Stop" : "Show all videos") : "Choose archive folder…";
        RenderDetail();
        PlacePlayer();
        UpdatePlayerChrome();
        }
        finally
        {
            _applyingUi = false;
        }
    }

    private void BindLists()
    {
        if (!ReferenceEquals(VideoList.ItemsSource, _session.Rows))
        {
            VideoList.ItemsSource = _session.Rows;
            VideoGrid.ItemsSource = _session.Rows;
        }

        var wanted = _session.Rows.Where(row => _session.Selection.Contains(row.Id)).Select(row => row.Id).ToHashSet();
        var current = VideoList.SelectedItems.OfType<VideoItem>().Select(row => row.Id).ToHashSet();
        if (!current.SetEquals(wanted))
        {
            _syncingSelection = true;
            VideoList.SelectedItems.Clear();
            foreach (var row in _session.Rows.Where(row => wanted.Contains(row.Id)))
            {
                VideoList.SelectedItems.Add(row);
            }

            _syncingSelection = false;
        }

        var sidebar = new List<string> { "All Videos", $"Favorites ({_session.FavoriteCount})", $"Recent ({_session.RecentCount})" };
        sidebar.AddRange(_session.Collections.Select(item => $"{item.Name} ({item.Count})"));
        if (Sidebar.Items.Count != sidebar.Count || !Sidebar.Items.Cast<object>().Select(item => item.ToString()).SequenceEqual(sidebar))
        {
            Sidebar.ItemsSource = sidebar;
        }

        var index = SidebarIndex();
        if (Sidebar.SelectedIndex != index)
        {
            Sidebar.SelectedIndex = index;
        }
    }

    private static void SetChecked(RadioButton radio, bool value)
    {
        if (radio.IsChecked != value)
        {
            radio.IsChecked = value;
        }
    }

    private async Task PlaySelection(IReadOnlyList<long> ids, bool fromStart)
    {
        if (!await EnsurePlayerAsync())
        {
            _session.ErrorMessage = "This video couldn't be played.";
            return;
        }

        await _session.PlayAsync(ids, fromStart);
    }

    private async Task<bool> EnsurePlayerAsync()
    {
        if (_session.Player.IsReady)
        {
            return true;
        }

        if (_surface == null)
        {
            _surfaceReady = new TaskCompletionSource<bool>();
            _surface = new VideoView();
            _surface.DoubleTapped += (_, _) => ToggleFullScreen();
            _surface.Initialized += (_, args) =>
            {
                try
                {
                    _session.Player.UseSwapChain(args.SwapChainOptions);
                    if (_surface != null)
                    {
                        _session.Player.Attach(_surface);
                    }

                    _surfaceReady?.TrySetResult(true);
                }
                catch (Exception)
                {
                    _surfaceReady?.TrySetResult(false);
                }
            };
            VideoHost.Children.Insert(0, _surface);
        }

        if (_session.Player.IsReady)
        {
            return true;
        }

        _surfaceReady ??= new TaskCompletionSource<bool>();
        var width = DetailColumn.ActualWidth > 1 ? DetailColumn.ActualWidth : 460;
        PlayerSlot.Height = Math.Max(180, _session.PlayerHeight);
        PlayerHost.Visibility = Visibility.Visible;
        PlayerHost.HorizontalAlignment = HorizontalAlignment.Left;
        PlayerHost.VerticalAlignment = VerticalAlignment.Top;
        var point = PlayerSlot.TransformToVisual(this).TransformPoint(new Windows.Foundation.Point(0, 0));
        PlayerHost.Margin = new Thickness(point.X, point.Y, 0, 0);
        PlayerHost.Width = width;
        PlayerHost.Height = PlayerSlot.Height;
        _surface?.UpdateLayout();

        var finished = await Task.WhenAny(_surfaceReady.Task, Task.Delay(3000));
        return finished == _surfaceReady.Task && _surfaceReady.Task.Result && _session.Player.IsReady;
    }

    private int SidebarIndex()
    {
        if (_session.CollectionTag != null)
        {
            var index = _session.Collections.ToList().FindIndex(item => item.Tag == _session.CollectionTag);
            return index < 0 ? 0 : index + 3;
        }

        if (_session.RecentOnly)
        {
            return 2;
        }

        return _session.FavoritesOnly ? 1 : 0;
    }

    private void RenderDetail()
    {
        DetailBody.Children.Clear();
        var detail = _session.Detail;
        if (_session.Selection.Count > 1)
        {
            DetailBody.Children.Add(new TextBlock { Text = $"{_session.Selection.Count} videos selected", FontSize = 20 });
            DetailBody.Children.Add(MakeButton("Play", () => _ = PlaySelection(_session.Selection.ToList(), false)));
            return;
        }

        if (detail == null)
        {
            DetailBody.Children.Add(new TextBlock
            {
                Text = _session.PlayerActive
                    ? "Select another video to read its details. This one keeps playing."
                    : "Select a video. Double-click it to play it here.",
                TextWrapping = TextWrapping.Wrap,
            });
            return;
        }

        if (!_session.PlayerActive && !string.IsNullOrEmpty(detail.ThumbnailPath))
        {
            DetailBody.Children.Add(new Poster
            {
                MediaPath = detail.ThumbnailPath,
                MaxHeight = 220,
                Stretch = Stretch.Uniform,
                HorizontalAlignment = HorizontalAlignment.Left,
            });
        }

        DetailBody.Children.Add(new TextBlock { Text = detail.Title, FontSize = 22, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true });
        if (_session.PlayerActive && _session.Player.IsActive)
        {
            // The thin bar under the title stays hidden while this video is the one playing.
        }
        else if (detail.ProgressFraction is double fraction)
        {
            DetailBody.Children.Add(new ProgressBar { Value = fraction * 100, Maximum = 100 });
        }

        DetailBody.Children.Add(new TextBlock { Text = ProgressWords(detail), Opacity = 0.75 });
        var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        actions.Children.Add(MakeButton(detail.ResumePosition > 0 ? "Resume" : "Play", () => _ = PlaySelection([detail.Id], false)));
        if (detail.ResumePosition > 0)
        {
            actions.Children.Add(MakeButton("Play from start", () => _ = PlaySelection([detail.Id], true)));
        }

        actions.Children.Add(MakeButton("File Explorer", () => _session.Reveal([detail.Id])));
        if (!string.IsNullOrWhiteSpace(detail.WebpageUrl))
        {
            actions.Children.Add(MakeButton("Source", () => _session.OpenSource([detail.Id])));
        }

        actions.Children.Add(MakeButton(detail.WatchStatus == WatchStatus.Watched ? "Mark as unwatched" : "Mark as watched", () => _session.Mark([detail.Id], detail.WatchStatus != WatchStatus.Watched)));
        actions.Children.Add(MakeButton(detail.IsFavorite ? "Unfavorite" : "Favorite", () => _session.SetFavorite([detail.Id], !detail.IsFavorite)));
        actions.Children.Add(MakeButton("Copy link", () => _session.CopyLink([detail.Id])));
        DetailBody.Children.Add(new ScrollViewer { HorizontalScrollBarVisibility = ScrollBarVisibility.Auto, VerticalScrollBarVisibility = ScrollBarVisibility.Disabled, Content = actions });

        var capsules = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        foreach (var subject in detail.Subjects)
        {
            var listed = _session.Collections.Any(item => item.Tag == subject.Tag);
            var button = new Button { Content = subject.Name };
            if (listed)
            {
                var tag = subject.Tag;
                button.Click += (_, _) => _session.ShowCollection(tag);
            }

            capsules.Children.Add(button);
        }

        foreach (var tag in detail.Tags)
        {
            capsules.Children.Add(new Border
            {
                Padding = new Thickness(8, 4, 8, 4),
                CornerRadius = new CornerRadius(12),
                Background = (Brush)Application.Current.Resources["SubtleFillColorSecondaryBrush"],
                Child = new TextBlock { Text = tag },
            });
        }

        if (capsules.Children.Count > 0)
        {
            DetailBody.Children.Add(capsules);
        }

        AddFact("Channel", string.IsNullOrEmpty(detail.Channel) ? detail.Uploader : detail.Channel);
        if (!string.IsNullOrEmpty(detail.Uploader) && detail.Uploader != detail.Channel && !string.IsNullOrEmpty(detail.Channel))
        {
            AddFact("Uploader", detail.Uploader);
        }

        if (DisplayFormat.IsoDay(detail.UploadDate ?? "") is string published)
        {
            AddFact("Published", published);
        }

        if (detail.Duration != null)
        {
            AddFact("Duration", DisplayFormat.Duration(detail.Duration));
        }

        if (detail.ViewCount is long views)
        {
            AddFact("Views", views.ToString("N0"));
        }

        AddFact("Playlist", detail.Playlist);
        AddFact("Source", detail.Extractor);
        AddFact("Video ID", detail.VideoId);
        if (!string.IsNullOrWhiteSpace(detail.VideoDescription))
        {
            DetailBody.Children.Add(new TextBlock { Text = detail.VideoDescription, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true });
        }

        DetailBody.Children.Add(new TextBlock { Text = detail.Path, Opacity = 0.7, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true });
        AddFact("File", detail.Filename);
        AddFact("Size", DisplayFormat.Bytes(detail.FileSize));
        AddFact("Modified", detail.FileModified.ToLocalTime().ToString("g"));
        AddFact("Folder", detail.RelativeDirectory);
    }

    private void AddFact(string label, string? value)
    {
        if (string.IsNullOrWhiteSpace(value))
        {
            return;
        }

        DetailBody.Children.Add(new TextBlock { Text = label + "  " + value, IsTextSelectionEnabled = true });
    }

    private static string ProgressWords(VideoDetail detail) => detail.WatchStatus switch
    {
        WatchStatus.Watched => "Watched",
        WatchStatus.InProgress => "In progress · " + DisplayFormat.Duration(detail.WatchPosition),
        _ => "Unwatched",
    };

    private static Button MakeButton(string label, Action click)
    {
        var button = new Button { Content = label };
        button.Click += (_, _) => click();
        return button;
    }

    private void PlacePlayer()
    {
        if (!_session.PlayerActive)
        {
            PlayerHost.Visibility = Visibility.Collapsed;
            ResizeHandle.Visibility = Visibility.Collapsed;
            PlayerSlot.Height = 0;
            if (_fullScreen)
            {
                _fullScreen = false;
            }

            return;
        }

        PlayerHost.Visibility = Visibility.Visible;
        if (_fullScreen)
        {
            PlayerHost.SetValue(Grid.RowProperty, 0);
            PlayerHost.SetValue(Grid.RowSpanProperty, 4);
            PlayerHost.SetValue(Grid.ColumnProperty, 0);
            PlayerHost.SetValue(Grid.ColumnSpanProperty, 3);
            PlayerHost.HorizontalAlignment = HorizontalAlignment.Stretch;
            PlayerHost.VerticalAlignment = VerticalAlignment.Stretch;
            PlayerHost.Width = double.NaN;
            PlayerHost.Height = double.NaN;
            PlayerHost.Margin = new Thickness(0);
            ResizeHandle.Visibility = Visibility.Collapsed;
            PlayerSlot.Height = 0;
            return;
        }

        ResizeHandle.Visibility = Visibility.Visible;
        var max = Math.Max(180, DetailColumn.ActualHeight - 120 - 14);
        var height = Math.Clamp(_session.PlayerHeight, 180, max);
        PlayerSlot.Height = height;
        PlayerHost.ClearValue(Grid.RowSpanProperty);
        PlayerHost.ClearValue(Grid.ColumnSpanProperty);
        var point = PlayerSlot.TransformToVisual(this).TransformPoint(new Windows.Foundation.Point(0, 0));
        PlayerHost.HorizontalAlignment = HorizontalAlignment.Left;
        PlayerHost.VerticalAlignment = VerticalAlignment.Top;
        PlayerHost.Margin = new Thickness(point.X, point.Y, 0, 0);
        PlayerHost.Width = PlayerSlot.ActualWidth;
        PlayerHost.Height = height;
    }

    private void UpdatePlayerChrome()
    {
        if (!_session.PlayerActive)
        {
            return;
        }

        var times = _session.Player.Times();
        PlayerTime.Text = DisplayFormat.Duration(times.Position);
        PlayerLength.Text = DisplayFormat.Duration(times.Duration);
        PauseButton.Content = _session.PlayerPaused ? "Play" : "Pause";
        if (!_sliderDragging && times.Duration is > 0)
        {
            PlayerSlider.Maximum = times.Duration.Value;
            PlayerSlider.Value = times.Position;
        }

        var show = _session.PlayerPaused || _pointerOverChrome || _sliderDragging || _session.PlaybackError != null || !(_session.Player.IsActive);
        if (_session.PlayerActive && _session.Player.IsPaused == false && _session.PlaybackError == null && !_pointerOverChrome && !_sliderDragging)
        {
            _hideTimer?.Start();
        }
        else
        {
            PlayerChrome.Opacity = 1;
            _hideTimer?.Stop();
        }

        if (show)
        {
            PlayerChrome.Opacity = 1;
        }
    }

    private async void PickVideo_Click(object sender, RoutedEventArgs e) => await _session.PickVideoFolder(WindowHandle);

    private async void PickAppData_Click(object sender, RoutedEventArgs e) => await _session.PickAppData(WindowHandle);

    private void DefaultData_Checked(object sender, RoutedEventArgs e)
    {
        if (!_applyingUi)
        {
            _session.SetPendingDefault(true);
        }
    }

    private void CustomData_Checked(object sender, RoutedEventArgs e)
    {
        if (!_applyingUi)
        {
            _session.SetPendingDefault(false);
        }
    }

    private void CatalogList_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_applyingUi)
        {
            return;
        }

        var index = CatalogList.SelectedIndex;
        _session.ChosenCatalog = index >= 0 && index < _session.CatalogChoices.Count ? _session.CatalogChoices[index] : null;
    }

    private void Open_Click(object sender, RoutedEventArgs e)
    {
        _session.ConfirmOpen();
        Refresh();
    }

    private void Folder_Click(object sender, RoutedEventArgs e)
    {
        _session.PrepareOpen(_session.VideoFolder);
        Refresh();
    }

    private void Rescan_Click(object sender, RoutedEventArgs e) => _session.Rescan();

    private void Stop_Click(object sender, RoutedEventArgs e) => _session.StopScan();

    private void Favorites_Click(object sender, RoutedEventArgs e) => _session.ShowFavorites(!_session.FavoritesOnly);

    private void WatchAll_Click(object sender, RoutedEventArgs e) => _session.WatchFilter = WatchFilter.All;

    private void WatchUnfinished_Click(object sender, RoutedEventArgs e) => _session.WatchFilter = WatchFilter.Unfinished;

    private void WatchProgress_Click(object sender, RoutedEventArgs e) => _session.WatchFilter = WatchFilter.InProgress;

    private void WatchDone_Click(object sender, RoutedEventArgs e) => _session.WatchFilter = WatchFilter.Watched;

    private void ListLayout_Click(object sender, RoutedEventArgs e) => _session.IsGrid = false;

    private void GridLayout_Click(object sender, RoutedEventArgs e) => _session.IsGrid = true;

    private void Search_TextChanged(AutoSuggestBox sender, AutoSuggestBoxTextChangedEventArgs args)
    {
        if (args.Reason == AutoSuggestionBoxTextChangeReason.UserInput)
        {
            _session.SearchText = sender.Text;
        }
    }

    private void Scope_Changed(object sender, SelectionChangedEventArgs e)
    {
        if (_applyingUi || ScopeBox.SelectedIndex < 0)
        {
            return;
        }

        _session.SearchScope = ScopeBox.SelectedIndex switch
        {
            1 => SearchScope.Filename,
            2 => SearchScope.Metadata,
            _ => SearchScope.All,
        };
    }

    private void Sidebar_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_applyingUi || Sidebar.SelectedIndex < 0)
        {
            return;
        }

        switch (Sidebar.SelectedIndex)
        {
            case 0:
                _session.ShowEntireLibrary();
                break;
            case 1:
                _session.ShowFavorites(true);
                break;
            case 2:
                _session.ShowRecent(true);
                break;
            default:
                var collection = _session.Collections.ElementAtOrDefault(Sidebar.SelectedIndex - 3);
                if (collection != null)
                {
                    _session.ShowCollection(collection.Tag);
                }

                break;
        }
    }

    private void VideoList_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_syncingSelection)
        {
            return;
        }

        _session.SyncSelection(VideoList.SelectedItems.OfType<VideoItem>().Select(item => item.Id));
    }

    private void Card_Tapped(object sender, TappedRoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.DataContext is not VideoItem item)
        {
            return;
        }

        var shift = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(Windows.System.VirtualKey.Shift).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
        var ctrl = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(Windows.System.VirtualKey.Control).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
        if (shift)
        {
            _session.SelectRange(item.Id, _session.Rows.ToList());
        }
        else if (ctrl)
        {
            _session.ToggleSelected(item.Id);
        }
        else
        {
            _session.SelectOnly(item.Id);
        }
    }

    private void Video_DoubleTapped(object sender, DoubleTappedRoutedEventArgs e)
    {
        if (ItemFrom(e.OriginalSource) is VideoItem item)
        {
            _ = PlaySelection([item.Id], false);
            e.Handled = true;
        }
    }

    private void Video_RightTapped(object sender, RightTappedRoutedEventArgs e)
    {
        var item = ItemFrom(e.OriginalSource);
        if (item != null && !_session.Selection.Contains(item.Id))
        {
            _session.SelectOnly(item.Id);
        }

        ShowMenu(e);
    }

    private void ShowMenu(RightTappedRoutedEventArgs e)
    {
        _menu.Items.Clear();
        var ids = _session.Selection.ToList();
        if (ids.Count == 0)
        {
            return;
        }

        var primary = _session.Rows.FirstOrDefault(row => row.Id == ids[0]);
        AddMenu(primary?.ResumePosition > 0 ? "Resume" : "Play", () => _ = PlaySelection(ids, false));
        if (ids.Count == 1 && primary?.ResumePosition > 0)
        {
            AddMenu("Play from Start", () => _ = PlaySelection(ids, true));
        }

        AddMenu("Open in External Player", () => _session.OpenExternal(ids));
        AddMenu("Open with Default App", () => _session.OpenDefault(ids));
        AddMenu("Open with", () => _session.OpenWith(WindowHandle, ids));
        AddMenu("Mark as Watched", () => _session.Mark(ids, true));
        AddMenu("Mark as Unwatched", () => _session.Mark(ids, false));
        var favorite = ids.All(id => _session.Rows.FirstOrDefault(row => row.Id == id)?.IsFavorite == true);
        AddMenu(favorite ? "Unfavorite" : "Favorite", () => _session.SetFavorite(ids, !favorite));
        AddMenu("Show in File Explorer", () => _session.Reveal(ids));
        if (!string.IsNullOrWhiteSpace(primary?.WebpageUrl))
        {
            AddMenu(SourceTitle(primary!.WebpageUrl!), () => _session.OpenSource(ids));
            AddMenu("Copy Link", () => _session.CopyLink(ids));
        }

        AddMenu("Copy File Path", () => _session.CopyPaths(ids));
        _menu.ShowAt((FrameworkElement)e.OriginalSource);
    }

    private void AddMenu(string label, Action action)
    {
        var item = new MenuFlyoutItem { Text = label };
        item.Click += (_, _) => action();
        _menu.Items.Add(item);
    }

    private static string SourceTitle(string url)
    {
        var host = "";
        try
        {
            host = new Uri(url).Host;
        }
        catch (UriFormatException)
        {
            host = url;
        }

        return host.Contains("youtube", StringComparison.OrdinalIgnoreCase) || host.Contains("youtu.be", StringComparison.OrdinalIgnoreCase)
            ? "Open on YouTube"
            : "Open Source Video";
    }

    private static VideoItem? ItemFrom(object source)
    {
        var current = source as DependencyObject;
        while (current != null)
        {
            if (current is FrameworkElement { DataContext: VideoItem item })
            {
                return item;
            }

            current = VisualTreeHelper.GetParent(current);
        }

        return null;
    }

    private void EmptyAction_Click(object sender, RoutedEventArgs e)
    {
        if (!_session.HasLibrary)
        {
            _session.PrepareOpen(null);
        }
        else if (_session.IsScanning)
        {
            _session.StopScan();
        }
        else
        {
            _session.ShowEntireLibrary();
        }
    }

    private void Group_Click(object sender, RoutedEventArgs e)
    {
        if (_session.GroupingRunning)
        {
            _session.StopGrouping();
        }
        else
        {
            _session.GroupNow();
        }
    }

    private void SortTitle_Click(object sender, RoutedEventArgs e) => _session.ToggleSort(SortColumn.Title);

    private void SortProgress_Click(object sender, RoutedEventArgs e) => _session.ToggleSort(SortColumn.Progress);

    private void SortChannel_Click(object sender, RoutedEventArgs e) => _session.ToggleSort(SortColumn.Channel);

    private void SortDate_Click(object sender, RoutedEventArgs e) => _session.ToggleSort(SortColumn.Date);

    private void SortDuration_Click(object sender, RoutedEventArgs e) => _session.ToggleSort(SortColumn.Duration);

    private void SortSize_Click(object sender, RoutedEventArgs e) => _session.ToggleSort(SortColumn.Size);

    private void Back_Click(object sender, RoutedEventArgs e) => _session.Player.Skip(-10);

    private void Forward_Click(object sender, RoutedEventArgs e) => _session.Player.Skip(10);

    private void Pause_Click(object sender, RoutedEventArgs e) => _session.Player.TogglePause();

    private void FullScreen_Click(object sender, RoutedEventArgs e) => ToggleFullScreen();

    private void ToggleFullScreen()
    {
        if (!_session.PlayerActive)
        {
            return;
        }

        _fullScreen = !_fullScreen;
        PlacePlayer();
    }

    private void Page_KeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == Windows.System.VirtualKey.Escape && _fullScreen)
        {
            _fullScreen = false;
            PlacePlayer();
            e.Handled = true;
        }
    }

    private void Chrome_Entered(object sender, PointerRoutedEventArgs e) => _pointerOverChrome = true;

    private void Chrome_Exited(object sender, PointerRoutedEventArgs e) => _pointerOverChrome = false;

    private void Slider_Pressed(object sender, PointerRoutedEventArgs e) => _sliderDragging = true;

    private void Slider_Released(object sender, PointerRoutedEventArgs e)
    {
        _sliderDragging = false;
        _session.Player.Seek(PlayerSlider.Value);
    }

    private void Slider_Changed(object sender, Microsoft.UI.Xaml.Controls.Primitives.RangeBaseValueChangedEventArgs e)
    {
        if (_sliderDragging)
        {
            _session.Player.Seek(e.NewValue);
        }
    }

    private void Handle_Pressed(object sender, PointerRoutedEventArgs e)
    {
        _handleDragging = true;
        _handleStart = e.GetCurrentPoint(ResizeHandle).Position.Y;
        _heightStart = _session.PlayerHeight;
        ResizeHandle.CapturePointer(e.Pointer);
    }

    private void Handle_Moved(object sender, PointerRoutedEventArgs e)
    {
        if (!_handleDragging)
        {
            return;
        }

        var delta = e.GetCurrentPoint(ResizeHandle).Position.Y - _handleStart;
        _session.PlayerHeight = _heightStart + delta;
        PlacePlayer();
    }

    private void Handle_Released(object sender, PointerRoutedEventArgs e)
    {
        _handleDragging = false;
        ResizeHandle.ReleasePointerCapture(e.Pointer);
        _session.SavePlayerHeight();
    }

    private void Handle_DoubleTapped(object sender, DoubleTappedRoutedEventArgs e)
    {
        _session.PlayerHeight = 360;
        _session.SavePlayerHeight();
        PlacePlayer();
    }

    private async void Settings_Click(object sender, RoutedEventArgs e)
    {
        var include = new ToggleSwitch { Header = "Include subfolders", IsOn = _session.IncludeSubfolders };
        var api = new PasswordBox { Header = "xAI API key", PlaceholderText = _session.ApiKeyIsSet ? "A key is saved" : "Paste a key" };
        var user = new TextBox { Header = "SMB username", Text = _session.SmbUser };
        var password = new PasswordBox { Header = "SMB password", PlaceholderText = "Leave blank to keep the saved password" };
        var after = 0;
        ContentDialog? dialog = null;
        var panel = new StackPanel { Spacing = 12, Width = 420 };
        panel.Children.Add(new TextBlock { Text = "Archive", FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });
        panel.Children.Add(new TextBlock { Text = _session.VideoFolder ?? "Not chosen", TextWrapping = TextWrapping.Wrap });
        panel.Children.Add(MakeButton("Choose archive folder…", () =>
        {
            after = 1;
            dialog?.Hide();
        }));
        panel.Children.Add(new TextBlock { Text = "App data", FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });
        panel.Children.Add(new TextBlock { Text = _session.AppDataDisplay, TextWrapping = TextWrapping.Wrap });
        panel.Children.Add(MakeButton("Show in File Explorer", () => _session.RevealAppData()));
        panel.Children.Add(MakeButton("Choose app data folder…", () =>
        {
            after = 2;
            dialog?.Hide();
        }));
        panel.Children.Add(MakeButton("Use the index on this PC", () =>
        {
            after = 3;
            dialog?.Hide();
        }));
        panel.Children.Add(new TextBlock
        {
            Text = "An index already in the folder you choose is kept. This PC's index is copied only when that folder does not have one yet.",
            TextWrapping = TextWrapping.Wrap,
            Opacity = 0.75,
        });
        panel.Children.Add(include);
        panel.Children.Add(new TextBlock { Text = "Applies the next time you rescan.", Opacity = 0.7 });
        panel.Children.Add(api);
        panel.Children.Add(MakeButton("Remove saved API key", () => _session.RemoveApiKey()));
        panel.Children.Add(new TextBlock
        {
            Text = _session.ApiKeyFromEnvironment
                ? "XAI_API_KEY in the environment is used instead of the saved key. Grouping calls xAI only when you ask, and only while the Mac and the phone are not grouping."
                : "The key stays in Credential Manager on this PC. It is never written into the index. Group only while the Mac and the phone are not grouping.",
            TextWrapping = TextWrapping.Wrap,
            Opacity = 0.75,
        });
        panel.Children.Add(user);
        panel.Children.Add(password);
        panel.Children.Add(new TextBlock
        {
            Text = "The username is saved for the archive that is open now. The password stays in Credential Manager and is not put in the video address.",
            TextWrapping = TextWrapping.Wrap,
            Opacity = 0.75,
        });
        dialog = new ContentDialog
        {
            Title = "Settings",
            Content = panel,
            PrimaryButtonText = "Save",
            SecondaryButtonText = "Clear share login",
            CloseButtonText = "Close",
            XamlRoot = XamlRoot,
        };
        var result = await dialog.ShowAsync();
        _session.IncludeSubfolders = include.IsOn;
        _session.SaveIncludeSubfolders();
        if (result == ContentDialogResult.Primary)
        {
            if (!string.IsNullOrWhiteSpace(api.Password))
            {
                _session.SaveApiKey(api.Password);
            }

            if (!string.IsNullOrWhiteSpace(user.Text))
            {
                _session.SaveShare(user.Text, string.IsNullOrEmpty(password.Password) ? null : password.Password);
            }
        }
        else if (result == ContentDialogResult.Secondary)
        {
            _session.ClearShare();
        }

        if (after == 1)
        {
            _session.PrepareOpen(_session.VideoFolder);
        }
        else if (after == 2)
        {
            await _session.ChangeAppDataAsync(WindowHandle);
        }
        else if (after == 3)
        {
            await _session.UseLocalAppDataAsync();
        }

        Refresh();
    }

    private void Error_Closed(InfoBar sender, InfoBarClosedEventArgs args) => _session.ErrorMessage = null;
}
