using System.Runtime.InteropServices;
using LibVLCSharp.Platforms.Windows;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Input;
using Microsoft.UI.Text;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.Graphics;
using Windows.UI.Core;
using Windows.UI.Text;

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
    private string _sidebarSignature = "";
    private bool _sidebarGuard;
    private Window? _playerWindow;
    private Grid? _playerRoot;
    private Button? _pipClose;
    private bool _inPip;
    private bool _closingPlayer;
    private bool _pipSizing;
    private bool _placingPlayer;
    private bool _trackingMainWindow;
    private string _catalogSignature = "";
    private TextBlock? _progressLine;
    private bool _sidebarDragging;
    private bool _detailDragging;
    private bool _columnDragging;
    private int _columnTarget;
    private int _columnSign;
    private double _columnStartX;
    private double _columnStartWidth;

    public MainPage()
    {
        InitializeComponent();
        _session = new LibrarySession(DispatcherQueue);
        _session.Changed += Refresh;
        _session.Player.Clock += UpdatePlayerChrome;
        _session.ProgressNoted += UpdateProgressLine;
        SizeChanged += (_, _) =>
        {
            if (_session.PlayerActive && !_inPip && !_placingPlayer)
            {
                PlacePlayer();
            }
        };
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
        Unloaded += (_, _) =>
        {
            _session.Shutdown();
            ClosePlayerWindow();
        };
        PreviewKeyDown += Page_PreviewKeyDown;
        AddHandler(PointerMovedEvent, new PointerEventHandler(Drag_Moved), true);
        AddHandler(PointerReleasedEvent, new PointerEventHandler(Drag_Released), true);
        AddHandler(PointerCanceledEvent, new PointerEventHandler(Drag_Released), true);
        UseResizeCursor(SidebarSplitter);
        UseResizeCursor(DetailSplitter);
        UseResizeCursor(ColumnEdge0);
        UseResizeCursor(ColumnEdge1);
        UseResizeCursor(ColumnEdge2);
        UseResizeCursor(ColumnEdge3);
        UseResizeCursor(ColumnEdge4);
        UseResizeCursor(ColumnEdge5);
    }

    private static void UseResizeCursor(UIElement element)
    {
        try
        {
            var cursor = typeof(UIElement).GetProperty("ProtectedCursor", System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic);
            cursor?.SetValue(element, InputSystemCursor.Create(InputSystemCursorShape.SizeWestEast));
        }
        catch (System.Reflection.TargetInvocationException)
        {
        }
        catch (ArgumentException)
        {
        }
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
        var catalog = string.Join("\n", _session.CatalogChoices.Select(entry => entry.ArchivePath));
        if (_catalogSignature != catalog)
        {
            _catalogSignature = catalog;
            CatalogList.ItemsSource = _session.CatalogChoices.Select(entry => entry.ArchivePath).ToList();
        }
        CatalogPrompt.Visibility = _session.CatalogChoices.Count > 1 ? Visibility.Visible : Visibility.Collapsed;
        CatalogList.Visibility = CatalogPrompt.Visibility;
        OpenErrorText.Text = _session.OpenError ?? "";

        if (App.Window is MainWindow)
        {
            try
            {
                App.Window.Title = _session.FolderTitle;
            }
            catch (System.Runtime.InteropServices.COMException)
            {
                // Closing the window can overlap a refresh from the player.
            }
        }

        MissingBanner.IsOpen = _session.FolderMissing && !_session.OpenVisible;
        ErrorBanner.Message = _session.ErrorMessage ?? "";
        ErrorBanner.IsOpen = !string.IsNullOrEmpty(_session.ErrorMessage);
        StatusText.Text = _session.StatusLine;
        PathText.Text = _session.VideoFolder ?? "";
        RescanButton.Visibility = _session.IsScanning ? Visibility.Collapsed : Visibility.Visible;
        StopButton.Visibility = _session.IsScanning ? Visibility.Visible : Visibility.Collapsed;
        FavoritesLabel.Text = _session.FavoritesOnly ? "Showing favorites" : "Favorites";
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
        GroupButton.IsEnabled = _session.CanUseIndex && !_session.IsScanning;

        BindLists();
        var showRows = _session.ShowRows;
        var archivedOpen = _session.ArchivedComment != null;
        VideoList.Visibility = showRows && !_session.IsGrid ? Visibility.Visible : Visibility.Collapsed;
        ListHeader.Visibility = VideoList.Visibility;
        GridScroller.Visibility = showRows && _session.IsGrid ? Visibility.Visible : Visibility.Collapsed;
        EmptyState.Visibility = showRows || archivedOpen ? Visibility.Collapsed : Visibility.Visible;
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

        var sidebar = BuildSidebar();
        var signature = string.Join("\n", sidebar.Select(item => item.Key + "|" + item.Title + "|" + item.Detail));
        if (_sidebarSignature != signature)
        {
            _sidebarSignature = signature;
            Sidebar.ItemsSource = sidebar;
        }

        var index = sidebar.FindIndex(item => item.Key == SidebarKey());
        if (index >= 0 && Sidebar.SelectedIndex != index)
        {
            Sidebar.SelectedIndex = index;
        }
    }

    private List<SidebarItem> BuildSidebar()
    {
        var sidebar = new List<SidebarItem>
        {
            new() { Key = "all", Title = "All Videos" },
            new() { Key = "favorites", Title = $"Favorites ({_session.FavoriteCount})" },
            new() { Key = "recent", Title = $"Recent ({_session.RecentCount})" },
        };
        if (_session.ArchivedComments.Count > 0)
        {
            sidebar.Add(new SidebarItem { Key = "header:comments", Title = "Saved comments", Header = true });
            foreach (var entry in _session.ArchivedComments)
            {
                sidebar.Add(new SidebarItem
                {
                    Key = "comment:" + entry.Id,
                    Title = entry.Title,
                    Detail = string.IsNullOrEmpty(entry.Channel) ? null : entry.Channel,
                });
            }
        }

        foreach (var collection in _session.Collections)
        {
            sidebar.Add(new SidebarItem
            {
                Key = "collection:" + collection.Tag,
                Title = $"{collection.Name} ({collection.Count})",
            });
        }

        return sidebar;
    }

    private string SidebarKey()
    {
        if (_session.ArchivedComment != null)
        {
            return "comment:" + _session.ArchivedComment.Id;
        }

        if (_session.CollectionTag != null)
        {
            return "collection:" + _session.CollectionTag;
        }

        if (_session.RecentOnly)
        {
            return "recent";
        }

        return _session.FavoritesOnly ? "favorites" : "all";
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
            EnsurePlayerWindow();
            _surface = new VideoView();
            _surface.DoubleTapped += (_, _) =>
            {
                if (_inPip)
                {
                    LeavePip();
                }
                else
                {
                    ToggleFullScreen();
                }
            };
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
            // Keep this view in the player window. Moving it later unloads the swap chain and playback stops.
            _playerRoot!.Children.Insert(0, _surface);
            if (PlayerChrome.Parent is Panel chromeParent)
            {
                chromeParent.Children.Remove(PlayerChrome);
            }

            _playerRoot.Children.Add(PlayerChrome);
            Canvas.SetZIndex(PlayerChrome, 1);
        }

        if (_session.Player.IsReady)
        {
            return true;
        }

        _surfaceReady ??= new TaskCompletionSource<bool>();
        PlayerSlot.Height = Math.Max(180, _session.PlayerHeight);
        PlayerSlot.UpdateLayout();
        var rect = ElementScreenRect(PlayerSlot);
        if (rect.Width < 2 || rect.Height < 2)
        {
            rect = new RectInt32(rect.X, rect.Y, 640, 360);
        }

        _pipSizing = true;
        _playerWindow!.AppWindow.MoveAndResize(rect);
        _pipSizing = false;
        _playerWindow.Activate();
        _surface.UpdateLayout();

        var finished = await Task.WhenAny(_surfaceReady.Task, Task.Delay(3000));
        return finished == _surfaceReady.Task && _surfaceReady.Task.Result && _session.Player.IsReady;
    }

    private void UpdateProgressLine()
    {
        if (_progressLine != null && _session.Detail is VideoDetail detail)
        {
            _progressLine.Text = ProgressWords(detail);
        }
    }

    private void RenderDetail()
    {
        _progressLine = null;
        DetailBody.Children.Clear();
        if (_session.ArchivedComment is CommentArchiveEntry archived)
        {
            RenderArchived(archived);
            return;
        }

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
                MediaPath = _session.ThumbnailFile(detail.ThumbnailPath),
                MaxHeight = 220,
                Stretch = Stretch.Uniform,
                HorizontalAlignment = HorizontalAlignment.Left,
            });
        }

        DetailBody.Children.Add(new TextBlock { Text = detail.Title, FontSize = 22, FontWeight = FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true });
        var playingPath = _session.Player.IndexedPath;
        var playingThis = _session.Player.IsActive
            && playingPath != null
            && string.Equals(LibraryPath.Normalize(playingPath), LibraryPath.Normalize(detail.Path), StringComparison.OrdinalIgnoreCase);
        if (!playingThis && detail.ProgressFraction is double fraction)
        {
            DetailBody.Children.Add(new ProgressBar { Value = fraction * 100, Maximum = 100 });
        }

        _progressLine = new TextBlock { Text = ProgressWords(detail), Opacity = 0.75 };
        DetailBody.Children.Add(_progressLine);
        var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        actions.Children.Add(MakeButton(detail.ResumePosition > 0 ? "Resume" : "Play", () => _ = PlaySelection([detail.Id], false)));
        if (detail.ResumePosition > 0)
        {
            actions.Children.Add(MakeButton("Play from start", () => _ = PlaySelection([detail.Id], true)));
        }

        actions.Children.Add(MakeButton("File Explorer", () => _session.Reveal([detail.Id])));
        if (!string.IsNullOrWhiteSpace(detail.WebpageUrl))
        {
            actions.Children.Add(MakeButton(SourceTitle(detail.WebpageUrl!), () => _session.OpenSource([detail.Id])));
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

        AddComments(detail.VideoId);
        DetailBody.Children.Add(new TextBlock { Text = detail.Path, Opacity = 0.7, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true });
        AddFact("File", detail.Filename);
        AddFact("Size", DisplayFormat.Bytes(detail.FileSize));
        AddFact("Modified", detail.FileModified.ToLocalTime().ToString("g"));
        AddFact("Folder", detail.RelativeDirectory);
    }

    private void RenderArchived(CommentArchiveEntry entry)
    {
        DetailBody.Children.Add(new TextBlock
        {
            Text = entry.Title,
            FontSize = 22,
            FontWeight = FontWeights.SemiBold,
            TextWrapping = TextWrapping.Wrap,
            IsTextSelectionEnabled = true,
        });
        AddFact("Channel", entry.Channel);
        DetailBody.Children.Add(new TextBlock
        {
            Text = "This file is no longer in the archive. The comments saved earlier are still here.",
            TextWrapping = TextWrapping.Wrap,
            Opacity = 0.75,
        });
        if (!string.IsNullOrWhiteSpace(entry.WebpageUrl))
        {
            var url = entry.WebpageUrl;
            DetailBody.Children.Add(MakeButton(SourceTitle(url), () => ShellActions.OpenLink(url)));
        }

        AddComments(entry.Id);
    }

    private void AddComments(string? youtubeId)
    {
        if (string.IsNullOrWhiteSpace(youtubeId))
        {
            return;
        }

        DetailBody.Children.Add(new TextBlock { Text = "Comments", FontSize = 16, FontWeight = FontWeights.SemiBold });
        if (!_session.DetailCommentsFetched)
        {
            AddMuted("Comments haven't been fetched yet.");
            return;
        }

        if (_session.DetailComments.Count == 0)
        {
            AddMuted("No comments.");
            return;
        }

        foreach (var comment in _session.DetailComments)
        {
            var head = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
            head.Children.Add(new TextBlock
            {
                Text = string.IsNullOrEmpty(comment.Author) ? "Someone" : comment.Author,
                FontWeight = FontWeights.SemiBold,
            });
            head.Children.Add(new TextBlock { Text = CommentMeta(comment), Opacity = 0.7, FontSize = 12, VerticalAlignment = VerticalAlignment.Center });
            var block = new StackPanel { Spacing = 4 };
            block.Children.Add(head);
            block.Children.Add(new TextBlock { Text = comment.Text, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true });
            DetailBody.Children.Add(block);
        }
    }

    private void AddMuted(string text)
    {
        DetailBody.Children.Add(new TextBlock { Text = text, Opacity = 0.75, TextWrapping = TextWrapping.Wrap });
    }

    private static string CommentMeta(SavedComment comment)
    {
        var likes = comment.LikeCount == 1 ? "1 like" : DisplayFormat.Decimal(comment.LikeCount) + " likes";
        if (comment.PublishedAt is not double published)
        {
            return likes;
        }

        var day = DateTime.UnixEpoch.AddSeconds(published).ToLocalTime().ToString("MMM d, yyyy");
        return likes + " · " + day;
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
        if (_placingPlayer)
        {
            return;
        }

        _placingPlayer = true;
        try
        {
            PlayerHost.Visibility = Visibility.Collapsed;
            if (!_session.PlayerActive || _playerWindow == null)
            {
                _inPip = false;
                _fullScreen = false;
                PipBar.Visibility = Visibility.Collapsed;
                if (_pipClose != null)
                {
                    _pipClose.Visibility = Visibility.Collapsed;
                }

                ResizeHandle.Visibility = Visibility.Collapsed;
                PlayerSlot.Height = 0;
                if (_playerWindow?.AppWindow?.IsVisible == true)
                {
                    _playerWindow.AppWindow.Hide();
                }

                return;
            }

            if (_playerWindow.AppWindow == null)
            {
                return;
            }

            ConfigurePlayerPresenter();
            if (!_playerWindow.AppWindow.IsVisible)
            {
                _playerWindow.Activate();
            }

            if (_inPip)
            {
                ResizeHandle.Visibility = Visibility.Collapsed;
                PlayerSlot.Height = 0;
                PipBar.Visibility = Visibility.Visible;
                if (_pipClose != null)
                {
                    _pipClose.Visibility = Visibility.Visible;
                }

                PlacePipWindow();
                return;
            }

            PipBar.Visibility = Visibility.Collapsed;
            if (_pipClose != null)
            {
                _pipClose.Visibility = Visibility.Collapsed;
            }

            RectInt32 rect;
            if (_fullScreen)
            {
                ResizeHandle.Visibility = Visibility.Collapsed;
                PlayerSlot.Height = 0;
                rect = ElementScreenRect(this);
            }
            else
            {
                ResizeHandle.Visibility = Visibility.Visible;
                var max = Math.Max(180, DetailColumn.ActualHeight - 120 - 14);
                var height = Math.Clamp(_session.PlayerHeight, 180, max);
                PlayerSlot.Height = height;
                PlayerSlot.UpdateLayout();
                rect = ElementScreenRect(PlayerSlot);
            }

            if (rect.Width < 2 || rect.Height < 2)
            {
                return;
            }

            _pipSizing = true;
            _playerWindow.AppWindow.MoveAndResize(rect);
            _pipSizing = false;
        }
        finally
        {
            _placingPlayer = false;
            SyncTransportIcons();
        }
    }

    private void SyncTransportIcons()
    {
        var paused = _session.PlayerPaused;
        PlayIcon.Visibility = paused ? Visibility.Visible : Visibility.Collapsed;
        PauseIcon.Visibility = paused ? Visibility.Collapsed : Visibility.Visible;
        var pauseLabel = paused ? "Play" : "Pause";
        AutomationProperties.SetName(PauseButton, pauseLabel);
        ToolTipService.SetToolTip(PauseButton, paused ? "Play (Space)" : "Pause (Space)");

        PipEnterIcon.Visibility = _inPip ? Visibility.Collapsed : Visibility.Visible;
        PipExitIcon.Visibility = _inPip ? Visibility.Visible : Visibility.Collapsed;
        var pipLabel = _inPip ? "Back in the window" : "Picture in picture";
        AutomationProperties.SetName(PipButton, pipLabel);
        ToolTipService.SetToolTip(PipButton, pipLabel);

        var showFullScreen = !_inPip;
        FullScreenButton.Visibility = showFullScreen ? Visibility.Visible : Visibility.Collapsed;
        FullScreenEnterIcon.Visibility = _fullScreen ? Visibility.Collapsed : Visibility.Visible;
        FullScreenLeaveIcon.Visibility = _fullScreen ? Visibility.Visible : Visibility.Collapsed;
        var fullLabel = _fullScreen ? "Leave full screen" : "Full screen";
        AutomationProperties.SetName(FullScreenButton, fullLabel);
        ToolTipService.SetToolTip(FullScreenButton, fullLabel);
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
        SyncTransportIcons();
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
        if (_applyingUi || _sidebarGuard || Sidebar.SelectedIndex < 0)
        {
            return;
        }

        if (Sidebar.SelectedItem is not SidebarItem item || item.Header)
        {
            RestoreSidebar();
            return;
        }

        switch (item.Key)
        {
            case "all":
                _session.ShowEntireLibrary();
                break;
            case "favorites":
                _session.ShowFavorites(true);
                break;
            case "recent":
                _session.ShowRecent(true);
                break;
            default:
                if (item.Key.StartsWith("comment:", StringComparison.Ordinal))
                {
                    _session.ShowArchivedComments(item.Key["comment:".Length..]);
                }
                else if (item.Key.StartsWith("collection:", StringComparison.Ordinal))
                {
                    _session.ShowCollection(item.Key["collection:".Length..]);
                }

                break;
        }
    }

    private void RestoreSidebar()
    {
        if (Sidebar.ItemsSource is not IList<SidebarItem> items)
        {
            return;
        }

        var index = -1;
        var key = SidebarKey();
        for (var i = 0; i < items.Count; i++)
        {
            if (items[i].Key == key)
            {
                index = i;
                break;
            }
        }

        if (index < 0 || Sidebar.SelectedIndex == index)
        {
            return;
        }

        _sidebarGuard = true;
        Sidebar.SelectedIndex = index;
        _sidebarGuard = false;
    }

    private void VideoList_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_syncingSelection || _session.HoldSelection)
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

        var shift = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(Windows.System.VirtualKey.Shift).HasFlag(CoreVirtualKeyStates.Down);
        var ctrl = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(Windows.System.VirtualKey.Control).HasFlag(CoreVirtualKeyStates.Down);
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

    private void FullScreen_Click(object sender, RoutedEventArgs e)
    {
        if (_inPip)
        {
            LeavePip();
        }

        ToggleFullScreen();
    }

    private void Pip_Click(object sender, RoutedEventArgs e) => TogglePip();

    private void BackInWindow_Click(object sender, RoutedEventArgs e) => LeavePip();

    private void ToggleFullScreen()
    {
        if (!_session.PlayerActive)
        {
            return;
        }

        _fullScreen = !_fullScreen;
        PlacePlayer();
    }

    private void Page_PreviewKeyDown(object sender, KeyRoutedEventArgs e) => HandlePlaybackKey(e, XamlRoot);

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

    private void HandlePlaybackKey(KeyRoutedEventArgs e, XamlRoot? root)
    {
        if (e.Key == Windows.System.VirtualKey.Escape && _fullScreen && !_inPip)
        {
            _fullScreen = false;
            PlacePlayer();
            e.Handled = true;
            return;
        }

        if (e.Key != Windows.System.VirtualKey.Space || e.KeyStatus.WasKeyDown)
        {
            return;
        }

        if (ModifierDown(Windows.System.VirtualKey.Shift) || ModifierDown(Windows.System.VirtualKey.Control) || ModifierDown(Windows.System.VirtualKey.Menu))
        {
            return;
        }

        if (root != null && FocusedIsText(root))
        {
            return;
        }

        if (!_session.Player.IsActive)
        {
            return;
        }

        _session.Player.TogglePause();
        e.Handled = true;
    }

    private static bool ModifierDown(Windows.System.VirtualKey key) =>
        Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(CoreVirtualKeyStates.Down);

    private static bool FocusedIsText(XamlRoot root)
    {
        var focused = FocusManager.GetFocusedElement(root);
        return focused is TextBox or RichEditBox or PasswordBox or AutoSuggestBox or NumberBox;
    }

    private void TogglePip()
    {
        if (_inPip)
        {
            LeavePip();
        }
        else
        {
            EnterPip();
        }
    }

    private void EnterPip()
    {
        if (_inPip || !_session.Player.IsActive || _playerWindow == null)
        {
            return;
        }

        if (_fullScreen)
        {
            _fullScreen = false;
        }

        _inPip = true;
        ConfigurePlayerPresenter();
        PlacePlayer();
        _playerWindow.Activate();
        _playerRoot?.Focus(FocusState.Programmatic);
    }

    private void LeavePip()
    {
        if (!_inPip)
        {
            return;
        }

        _inPip = false;
        ConfigurePlayerPresenter();
        PlacePlayer();
    }

    private void EnsurePlayerWindow()
    {
        if (_playerWindow != null)
        {
            return;
        }

        var window = new Window { Title = "Picture in Picture" };
        var presenter = OverlappedPresenter.Create();
        presenter.IsMinimizable = false;
        presenter.IsMaximizable = false;
        presenter.IsResizable = false;
        presenter.SetBorderAndTitleBar(false, false);
        presenter.PreferredMinimumWidth = 320;
        presenter.PreferredMinimumHeight = 180;
        window.AppWindow.SetPresenter(presenter);
        var root = new Grid { Background = new SolidColorBrush(Microsoft.UI.Colors.Black), IsTabStop = true };
        var close = new Button
        {
            HorizontalAlignment = HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Top,
            HorizontalContentAlignment = HorizontalAlignment.Center,
            VerticalContentAlignment = VerticalAlignment.Center,
            Margin = new Thickness(8),
            Visibility = Visibility.Collapsed,
            Width = 22,
            Height = 22,
            MinWidth = 22,
            MinHeight = 22,
            Padding = new Thickness(0),
            BorderThickness = new Thickness(0),
            CornerRadius = new CornerRadius(11),
            Background = new SolidColorBrush(Windows.UI.Color.FromArgb(0xB8, 0, 0, 0)),
            Foreground = new SolidColorBrush(Microsoft.UI.Colors.White),
            Content = new FontIcon
            {
                Glyph = "\uE8BB",
                FontSize = 10,
                Foreground = new SolidColorBrush(Microsoft.UI.Colors.White),
            },
        };
        AutomationProperties.SetName(close, "Close picture in picture");
        ToolTipService.SetToolTip(close, "Close picture in picture");
        Canvas.SetZIndex(close, 2);
        close.Click += (_, _) => LeavePip();
        root.Children.Add(close);
        root.PreviewKeyDown += (_, e) => HandlePlaybackKey(e, root.XamlRoot);
        window.Content = root;
        window.AppWindow.Closing += (_, args) =>
        {
            if (_closingPlayer)
            {
                return;
            }

            args.Cancel = true;
            if (_inPip)
            {
                DispatcherQueue.TryEnqueue(LeavePip);
            }
        };
        window.AppWindow.Changed += (_, args) =>
        {
            if (_inPip && args.DidSizeChange)
            {
                FitPipToAspect();
            }
        };
        _playerWindow = window;
        _playerRoot = root;
        _pipClose = close;
        if (!_trackingMainWindow && App.Window != null)
        {
            _trackingMainWindow = true;
            App.Window.AppWindow.Changed += (_, args) =>
            {
                if (_session.PlayerActive && !_inPip && !_placingPlayer && (args.DidPositionChange || args.DidSizeChange))
                {
                    PlacePlayer();
                }
            };
        }
    }

    private void ConfigurePlayerPresenter()
    {
        if (_playerWindow?.AppWindow?.Presenter is not OverlappedPresenter presenter)
        {
            return;
        }

        presenter.IsAlwaysOnTop = _inPip;
        presenter.IsResizable = _inPip;
        presenter.SetBorderAndTitleBar(_inPip, false);
        var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(_playerWindow);
        var owner = _inPip || App.Window == null
            ? 0
            : WinRT.Interop.WindowNative.GetWindowHandle(App.Window);
        SetWindowLongPtr(hwnd, GwlpHwndParent, owner);
        var style = GetWindowLongPtr(hwnd, GwlExStyle);
        style = (style | WsExToolWindow) & ~WsExAppWindow;
        SetWindowLongPtr(hwnd, GwlExStyle, style);
    }

    private void ClosePlayerWindow()
    {
        if (_playerWindow == null)
        {
            return;
        }

        _closingPlayer = true;
        _playerWindow.Close();
        _closingPlayer = false;
        _playerWindow = null;
        _playerRoot = null;
        _pipClose = null;
        _surface = null;
    }

    private RectInt32 ElementScreenRect(FrameworkElement element)
    {
        var scale = element.XamlRoot?.RasterizationScale ?? 1;
        var root = App.Window?.Content as UIElement ?? element;
        var origin = element.TransformToVisual(root).TransformPoint(new Windows.Foundation.Point(0, 0));
        var window = App.Window?.AppWindow?.Position ?? default;
        return new RectInt32(
            window.X + (int)Math.Round(origin.X * scale),
            window.Y + (int)Math.Round(origin.Y * scale),
            Math.Max(1, (int)Math.Round(element.ActualWidth * scale)),
            Math.Max(1, (int)Math.Round(element.ActualHeight * scale)));
    }

    private void SidebarResize_Pressed(object sender, PointerRoutedEventArgs e)
    {
        _sidebarDragging = true;
        CapturePointer(e.Pointer);
        e.Handled = true;
    }

    private void DetailResize_Pressed(object sender, PointerRoutedEventArgs e)
    {
        _detailDragging = true;
        CapturePointer(e.Pointer);
        e.Handled = true;
    }

    private void ColumnResize_Pressed(object sender, PointerRoutedEventArgs e)
    {
        if (sender is not FrameworkElement edge || !TagIndex(edge.Tag, out var left))
        {
            return;
        }

        _columnDragging = true;
        if (left == 0)
        {
            _columnTarget = 1;
            _columnSign = -1;
        }
        else
        {
            _columnTarget = left;
            _columnSign = 1;
        }

        _columnStartX = e.GetCurrentPoint(ListHeader).Position.X;
        _columnStartWidth = ColumnWidths.Shared.Pixel(_columnTarget);
        CapturePointer(e.Pointer);
        e.Handled = true;
    }

    private static bool TagIndex(object? tag, out int index) =>
        int.TryParse(tag?.ToString(), out index);

    private void Drag_Moved(object sender, PointerRoutedEventArgs e)
    {
        if (_sidebarDragging && SidebarSplitter.Parent is UIElement sidebarParent)
        {
            var width = e.GetCurrentPoint(sidebarParent).Position.X;
            SidebarColumn.Width = new GridLength(Math.Clamp(width, 180, 480));
            e.Handled = true;
            return;
        }

        if (_detailDragging && DetailSplitter.Parent is FrameworkElement parent)
        {
            var pointerX = e.GetCurrentPoint(parent).Position.X;
            var width = parent.ActualWidth - pointerX - 8;
            var room = parent.ActualWidth - SidebarColumn.ActualWidth - 16 - 280;
            var max = Math.Min(900, Math.Max(320, room));
            DetailWidth.Width = new GridLength(Math.Clamp(width, 320, max));
            e.Handled = true;
            if (_session.PlayerActive && !_inPip && !_placingPlayer)
            {
                PlacePlayer();
            }

            return;
        }

        if (!_columnDragging)
        {
            return;
        }

        var delta = e.GetCurrentPoint(ListHeader).Position.X - _columnStartX;
        var next = _columnStartWidth + (_columnSign * delta);
        var (min, maxColumn) = ColumnWidths.Limits(_columnTarget);
        next = Math.Clamp(next, min, maxColumn);
        var available = ListHeader.ActualWidth - ListHeader.Padding.Left - ListHeader.Padding.Right - (ListHeader.ColumnSpacing * 5);
        if (available > 0)
        {
            var others = 0.0;
            for (var index = 1; index <= 5; index++)
            {
                if (index != _columnTarget)
                {
                    others += ColumnWidths.Shared.Pixel(index);
                }
            }

            // Keep a readable title. If the list is too narrow, the column stays at its minimum.
            if (available - others - next < 120)
            {
                next = Math.Clamp(available - others - 120, min, maxColumn);
            }
        }

        ColumnWidths.Shared.SetPixel(_columnTarget, next);
        e.Handled = true;
    }

    private void Drag_Released(object sender, PointerRoutedEventArgs e)
    {
        var followPlayer = _detailDragging && _session.PlayerActive && !_inPip;
        if (!_sidebarDragging && !_detailDragging && !_columnDragging)
        {
            return;
        }

        _sidebarDragging = false;
        _detailDragging = false;
        _columnDragging = false;
        ReleasePointerCaptures();
        if (followPlayer && !_placingPlayer)
        {
            PlacePlayer();
        }
    }

    private void PlacePipWindow()
    {
        if (_playerWindow == null)
        {
            return;
        }

        var work = WorkArea();
        var saved = (int)Math.Round(_session.PipWidth);
        var fitted = FitPip(saved <= 0 ? 480 : saved, work);
        var x = work.X + work.Width - fitted.Width - 16;
        var y = work.Y + work.Height - fitted.Height - 16;
        _pipSizing = true;
        _playerWindow.AppWindow.MoveAndResize(new RectInt32(x, y, fitted.Width, fitted.Height));
        _pipSizing = false;
    }

    private void FitPipToAspect()
    {
        if (_pipSizing || _playerWindow == null)
        {
            return;
        }

        var work = WorkArea();
        var fitted = FitPip(_playerWindow.AppWindow.Size.Width, work);
        var size = _playerWindow.AppWindow.Size;
        if (size.Width != fitted.Width || size.Height != fitted.Height)
        {
            _pipSizing = true;
            _playerWindow.AppWindow.Resize(new SizeInt32(fitted.Width, fitted.Height));
            _pipSizing = false;
        }

        _session.SavePipWidth(fitted.Width);
    }

    private RectInt32 WorkArea()
    {
        if (App.Window == null)
        {
            return new RectInt32(0, 0, 1440, 900);
        }

        var area = DisplayArea.GetFromWindowId(App.Window.AppWindow.Id, DisplayAreaFallback.Primary);
        return area?.WorkArea ?? new RectInt32(0, 0, 1440, 900);
    }

    private static (int Width, int Height) FitPip(int width, RectInt32 work)
    {
        var maxWidth = Math.Max(320, work.Width / 2);
        var maxHeight = (int)Math.Floor(maxWidth * 9.0 / 16.0);
        if (maxHeight > work.Height)
        {
            maxHeight = Math.Max(180, work.Height);
            maxWidth = Math.Max(320, (int)Math.Floor(maxHeight * 16.0 / 9.0));
        }

        maxHeight = Math.Max(180, maxHeight);
        width = Math.Clamp(width, 320, maxWidth);
        var height = (int)Math.Floor(width * 9.0 / 16.0);
        if (height > maxHeight)
        {
            height = maxHeight;
            width = Math.Max(320, (int)Math.Floor(height * 16.0 / 9.0));
        }

        return (width, Math.Max(180, height));
    }

    private const int GwlExStyle = -20;
    private const int GwlpHwndParent = -8;
    private const nint WsExToolWindow = 0x80;
    private const nint WsExAppWindow = 0x40000;

    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW", SetLastError = true)]
    private static extern nint GetWindowLongPtr(nint hWnd, int nIndex);

    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW", SetLastError = true)]
    private static extern nint SetWindowLongPtr(nint hWnd, int nIndex, nint dwNewLong);
}

public sealed class SidebarItem
{
    public required string Key { get; init; }

    public required string Title { get; init; }

    public string? Detail { get; init; }

    public bool Header { get; init; }

    public double TitleOpacity => Header ? 0.7 : 1;

    public FontWeight TitleWeight => Header ? Microsoft.UI.Text.FontWeights.SemiBold : Microsoft.UI.Text.FontWeights.Normal;

    public Visibility DetailVisibility => string.IsNullOrEmpty(Detail) ? Visibility.Collapsed : Visibility.Visible;
}
