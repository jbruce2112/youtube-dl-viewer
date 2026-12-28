using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Input;
using Microsoft.UI.Text;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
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
    private bool _settingSlider;
    private bool _pointerOverChrome;
    private bool _fullScreen;
    private bool _handleDragging;
    private double _handleStart;
    private double _heightStart;
    private DispatcherTimer? _hideTimer;
    private MenuFlyout _menu = new();
    private bool _applyingUi;
    private bool _started;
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
    private bool _settingsOpen;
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
        _session.Changed += AskAboutMissingVideos;
        _session.JobsChanged += RefreshJobs;
        ActualThemeChanged += (_, _) =>
        {
            // Colors in the details are chosen when they are built.
            _renderedDetail = null;
            Refresh();
        };
        _session.Player.Clock += UpdatePlayerChrome;
        _session.ProgressNoted += UpdateProgressLine;
        SizeChanged += (_, _) =>
        {
            if (_session.PlayerActive && !_inPip && !_placingPlayer)
            {
                PlacePlayerSoon();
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
            if (App.Window != null)
            {
                // The title bar can have the focus too, and it is outside this page.
                App.Window.Content.PreviewKeyDown += Page_PreviewKeyDown;
                App.Window.Closed += (_, _) => Shutdown();
                App.Window.Activated += Window_Activated;
            }

            DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, () =>
            {
                _session.Startup();
                Refresh();
            });
        };
        Unloaded += (_, _) => Shutdown();
        // The slider marks these as handled, so handlers set in XAML would not run.
        PlayerSlider.AddHandler(PointerPressedEvent, new PointerEventHandler(Slider_Pressed), true);
        PlayerSlider.AddHandler(PointerReleasedEvent, new PointerEventHandler(Slider_Released), true);
        PlayerSlider.AddHandler(PointerCaptureLostEvent, new PointerEventHandler(Slider_Released), true);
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

    private void Shutdown()
    {
        _status?.Close();
        _session.Shutdown();
        CloseDuplicates();
        ClosePlayerWindow();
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
        if (string.IsNullOrEmpty(ServerUrlBox.Text))
        {
            ServerUrlBox.Text = _session.PendingServerURL ?? "";
        }
        var catalog = string.Join("\n", _session.CatalogChoices.Select(entry => entry.ArchivePath));
        if (_catalogSignature != catalog)
        {
            _catalogSignature = catalog;
            CatalogList.ItemsSource = _session.CatalogChoices.Select(entry => entry.ArchivePath).ToList();
        }
        CatalogPrompt.Visibility = _session.CatalogChoices.Count > 1 ? Visibility.Visible : Visibility.Collapsed;
        CatalogList.Visibility = CatalogPrompt.Visibility;
        OpenErrorText.Text = _session.OpenError ?? "";
        OpenButton.IsEnabled = !_session.Connecting;
        OpenButton.Content = _session.Connecting ? "Connecting…" : "Open library";

        if (App.Window is MainWindow)
        {
            try
            {
                ((MainWindow)App.Window).ShowTitle(_session.FolderTitle, _session.Subtitle);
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
        RefreshToolbar();
        WatchFilterLabel.Text = FilterTitle(_session.WatchFilter);
        AutomationProperties.SetName(WatchFilterButton, "Watch state: " + WatchFilterLabel.Text);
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
        RefreshJobs();

        BindLists();
        var showRows = _session.ShowRows;
        VideoList.Visibility = showRows && !_session.IsGrid ? Visibility.Visible : Visibility.Collapsed;
        ListHeader.Visibility = VideoList.Visibility;
        GridScroller.Visibility = showRows && _session.IsGrid ? Visibility.Visible : Visibility.Collapsed;
        EmptyState.Visibility = showRows ? Visibility.Collapsed : Visibility.Visible;
        EmptyTitle.Text = _session.EmptyTitle;
        EmptyDetail.Text = _session.EmptyDetail;
        EmptyAction.Content = _session.HasLibrary ? (_session.IsScanning ? "Stop" : "Show All Videos") : "Connect to a server…";
        RefreshScreens();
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

        var chosen = _session.Selection.ToHashSet();
        var wanted = _session.Rows.Where(row => chosen.Contains(row.Id)).Select(row => row.Id).ToHashSet();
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
        // Counts change all the time. A new list for that would scroll back to the top.
        if (Sidebar.ItemsSource is List<SidebarItem> shown && shown.Select(item => item.Key + item.Title).SequenceEqual(sidebar.Select(item => item.Key + item.Title)))
        {
            for (var i = 0; i < shown.Count; i++)
            {
                shown[i].Count = sidebar[i].Count;
            }
        }
        else
        {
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
            new() { Key = "library", Title = "Library", Header = true },
            new() { Key = "all", Title = "All Videos", Glyph = "\uE8B2" },
            new() { Key = "favorites", Title = "Favorites", Glyph = "\uEB51", Count = DisplayFormat.Decimal(_session.FavoriteCount) },
            new() { Key = "recent", Title = "Recent", Glyph = "\uE823", Count = DisplayFormat.Decimal(_session.RecentCount) },
            new() { Key = "collections", Title = "Collections", Header = true },
        };
        if (_session.Collections.Count == 0)
        {
            sidebar.Add(new SidebarItem { Key = "none", Title = "Subjects shared by at least three videos show up here.", Header = true });
        }

        foreach (var collection in _session.Collections)
        {
            sidebar.Add(new SidebarItem
            {
                Key = "collection:" + collection.Tag,
                Title = collection.Name,
                Count = DisplayFormat.Decimal(collection.Count),
            });
        }

        return sidebar;
    }

    private string SidebarKey()
    {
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

    /// <summary>Opens the files that are on this PC. Without any, the video plays in this window.</summary>
    private async void OpenOrPlay(Task<bool> opening, IReadOnlyList<long> ids)
    {
        if (!await opening)
        {
            await PlaySelection(ids, false);
        }
    }

    private async Task PlaySelection(IReadOnlyList<long> ids, bool fromStart)
    {
        PreparePlayer();
        await _session.PlayAsync(ids, fromStart);
    }

    /// <summary>The first video makes the player's window. The videos after it stay in that window.</summary>
    private void PreparePlayer()
    {
        if (_playerWindow != null)
        {
            return;
        }

        EnsurePlayerWindow();
        var host = new Grid { Background = new SolidColorBrush(Microsoft.UI.Colors.Black) };
        host.DoubleTapped += (_, _) =>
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
        MovePipByDragging(host);
        _playerRoot!.Children.Insert(0, host);
        if (PlayerChrome.Parent is Panel chromeParent)
        {
            chromeParent.Children.Remove(PlayerChrome);
        }

        _playerRoot.Children.Add(PlayerChrome);
        Canvas.SetZIndex(PlayerChrome, 1);
        _session.Player.Host = host;
    }

    private void UpdateProgressLine()
    {
        if (_progressLine != null && _session.Detail is VideoDetail detail)
        {
            _progressLine.Text = ProgressWords(detail);
        }
    }

    /// <summary>What the details were last built from.</summary>
    private object? _renderedDetail;

    private void RenderDetail()
    {
        // This runs with every change in the window. Building the details again loses a click that is under way and text that is selected.
        var detail = _session.Detail;
        var wanted = (_session.Selection.Count, detail, detail?.WatchStatus, detail?.WatchPosition, detail?.IsFavorite, _session.PlayerActive,
            detail != null && _session.Player.IsActive && _session.Player.VideoId == detail.Id,
            (_session.DetailComments, _session.DetailCommentsFetched, _session.FetchingOpenComments, _session.Collections, _session.VideoFolder));
        if (wanted.Equals(_renderedDetail))
        {
            return;
        }

        _renderedDetail = wanted;
        _progressLine = null;
        KeepFocus();
        DetailBody.Children.Clear();
        var several = _session.Selection.Count > 1;
        DetailEmpty.Visibility = several || detail == null ? Visibility.Visible : Visibility.Collapsed;
        DetailScroller.Visibility = several || detail == null ? Visibility.Collapsed : Visibility.Visible;
        DetailEmptyPlay.Visibility = several ? Visibility.Visible : Visibility.Collapsed;
        if (several)
        {
            DetailEmptyTitle.Text = $"{DisplayFormat.Decimal(_session.Selection.Count)} Videos Selected";
            DetailEmptyText.Text = "Play starts the first selected video in this window.";
            return;
        }

        if (detail == null)
        {
            DetailEmptyTitle.Text = _session.PlayerActive ? "Playing" : "No Video Selected";
            DetailEmptyText.Text = _session.PlayerActive
                ? "Select another video to read its details. This one keeps playing."
                : "Select a video. Double-click it to play it here.";
            return;
        }

        if (!_session.PlayerActive && ThumbnailImages.Key(detail.Id, detail.ThumbnailPath) is { } thumbnail)
        {
            DetailBody.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(8),
                HorizontalAlignment = HorizontalAlignment.Center,
                Child = new Poster { Thumbnail = thumbnail, MaxHeight = 240, Stretch = Stretch.Uniform },
            });
        }

        DetailBody.Children.Add(new TextBlock { Text = detail.Title, FontSize = 20, FontWeight = FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true });
        var playingThis = _session.Player.IsActive && _session.Player.VideoId == detail.Id;
        if (!playingThis && detail.ProgressFraction is double fraction)
        {
            DetailBody.Children.Add(new ProgressBar { Value = fraction * 100, Maximum = 100 });
        }

        _progressLine = new TextBlock { Text = ProgressWords(detail), Opacity = 0.7 };
        DetailBody.Children.Add(_progressLine);
        var actions = new WrapRow { Spacing = 8 };
        var play = MakeButton(detail.ResumePosition > 0 ? "Resume" : "Play", () => _ = PlaySelection([detail.Id], false), "\uE768");
        play.Style = (Style)Application.Current.Resources["AccentButtonStyle"];
        actions.Children.Add(play);
        // Without a folder on this PC there is no file to show.
        if (_session.VideoFolder != null)
        {
            actions.Children.Add(MakeButton("File Explorer", () => _session.Reveal([detail.Id]), "\uE8B7"));
        }

        var hasSource = !string.IsNullOrWhiteSpace(detail.WebpageUrl);
        if (hasSource)
        {
            actions.Children.Add(MakeButton(SourceTitle(detail.WebpageUrl!) == "Open on YouTube" ? "YouTube" : "Source", () => _session.OpenSource([detail.Id]), "\uE8A7"));
        }

        actions.Children.Add(MakeButton(detail.WatchStatus == WatchStatus.Watched ? "Mark as Unwatched" : "Mark as Watched", () => _session.Mark([detail.Id], detail.WatchStatus != WatchStatus.Watched)));
        actions.Children.Add(MakeButton(detail.IsFavorite ? "Favorited" : "Favorite", () => _session.SetFavorite([detail.Id], !detail.IsFavorite), detail.IsFavorite ? "\uEB52" : "\uEB51"));
        if (hasSource)
        {
            actions.Children.Add(MakeButton("Copy Link", () => _session.CopyLink([detail.Id])));
        }

        // Last, because it appears while the video plays and must not move the buttons before it.
        if (detail.ResumePosition > 0)
        {
            actions.Children.Add(MakeButton("Play from Start", () => _ = PlaySelection([detail.Id], true)));
        }

        DetailBody.Children.Add(actions);

        AddCapsules(detail);
        var facts = new StackPanel { Spacing = 6 };
        AddFact(facts, "Channel", string.IsNullOrEmpty(detail.Channel) ? detail.Uploader : detail.Channel);
        if (!string.IsNullOrEmpty(detail.Uploader) && detail.Uploader != detail.Channel && !string.IsNullOrEmpty(detail.Channel))
        {
            AddFact(facts, "Uploader", detail.Uploader);
        }

        if (DisplayFormat.IsoDay(detail.UploadDate ?? "") is string published)
        {
            AddFact(facts, "Published", published);
        }

        AddFact(facts, "Downloaded", detail.DownloadedLabel);
        if (detail.Duration != null)
        {
            AddFact(facts, "Duration", DisplayFormat.Duration(detail.Duration));
        }

        AddFact(facts, "Size", detail.Ext.ToUpperInvariant() + " · " + DisplayFormat.Bytes(detail.FileSize));
        AddFact(facts, "Resolution", detail.ResolutionLabel);
        AddFact(facts, "Codec", detail.CodecLabel);
        if (detail.ViewCount is long views)
        {
            AddFact(facts, "Views", views.ToString("N0"));
        }

        AddFact(facts, "Playlist", detail.Playlist);
        AddFact(facts, "Source", detail.Extractor);
        AddFact(facts, "Video ID", detail.VideoId);
        DetailBody.Children.Add(facts);
        if (!string.IsNullOrWhiteSpace(detail.VideoDescription))
        {
            AddHeading("Description");
            DetailBody.Children.Add(new TextBlock { Text = detail.VideoDescription, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true });
        }

        AddComments(detail.VideoId);
        DetailBody.Children.Add(new Border { Height = 1, Background = (Brush)Application.Current.Resources["DividerStrokeColorDefaultBrush"] });
        var file = new StackPanel { Spacing = 6 };
        AddFact(file, "File", detail.Filename);
        AddFact(file, "Modified", detail.FileModified.ToLocalTime().ToString("g"));
        AddFact(file, "Folder", detail.RelativeDirectory);
        AddFact(file, "Path", detail.Path);
        DetailBody.Children.Add(file);
    }

    private void AddHeading(string text) =>
        DetailBody.Children.Add(new TextBlock { Text = text, FontSize = 16, FontWeight = FontWeights.SemiBold });

    private void AddComments(string? youtubeId)
    {
        if (string.IsNullOrWhiteSpace(youtubeId))
        {
            return;
        }

        AddHeading("Comments");
        if (!_session.DetailCommentsFetched)
        {
            AddMuted(_session.FetchingOpenComments ? "Fetching comments…" : "Comments haven't been fetched yet.");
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

    private static void AddFact(StackPanel rows, string label, string? value)
    {
        if (string.IsNullOrWhiteSpace(value))
        {
            return;
        }

        var row = new Grid { ColumnSpacing = 12 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(88) });
        row.ColumnDefinitions.Add(new ColumnDefinition());
        row.Children.Add(new TextBlock { Text = label, Opacity = 0.7 });
        var words = new TextBlock { Text = value, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
        Grid.SetColumn(words, 1);
        row.Children.Add(words);
        rows.Children.Add(row);
    }

    private static string ProgressWords(VideoDetail detail) => detail.WatchStatus switch
    {
        WatchStatus.Watched => "Watched",
        WatchStatus.InProgress => "In progress · " + DisplayFormat.Duration(detail.WatchPosition)
            + (detail.Duration > 0 ? " of " + DisplayFormat.Duration(detail.Duration) : ""),
        _ => "Unwatched",
    };

    private void PlaySelected_Click(object sender, RoutedEventArgs e) => _ = PlaySelection([.. _session.Selection], false);

    private static Button MakeButton(string label, Action click, string? glyph = null)
    {
        var button = new Button { Content = label };
        if (glyph != null)
        {
            var words = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
            words.Children.Add(new FontIcon { Glyph = glyph, FontSize = 14 });
            words.Children.Add(new TextBlock { Text = label });
            button.Content = words;
            AutomationProperties.SetName(button, label);
        }

        button.Click += (_, _) => click();
        return button;
    }

    /// <summary>
    /// For events that come while the window is being laid out. Placing the player asks for a layout too,
    /// and one inside the other can end the app.
    /// </summary>
    private void PlacePlayerSoon()
    {
        if (_placeSoon)
        {
            return;
        }

        _placeSoon = true;
        DispatcherQueue.TryEnqueue(() =>
        {
            _placeSoon = false;
            if (_session.PlayerActive)
            {
                PlacePlayer();
            }
        });
    }

    private bool _placeSoon;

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
            if (_dialogOpen && !_inPip)
            {
                // The player lies over this window, so it would cover a part of the dialog. The sound goes on.
                _playerWindow.AppWindow.Hide();
                return;
            }

            if (!_playerWindow.AppWindow.IsVisible)
            {
                // The keyboard stays with the list.
                _playerWindow.AppWindow.Show(activateWindow: false);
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
                // The player alone covers the screen. Making the main window full screen too ended the app after a few times.
                rect = DisplayArea.GetFromWindowId(App.Window!.AppWindow.Id, DisplayAreaFallback.Nearest).OuterBounds;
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
            MovePlayerWindow(rect);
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
        Label(PauseButton, pauseLabel, pauseLabel + " (Space)");

        PipEnterIcon.Visibility = _inPip ? Visibility.Collapsed : Visibility.Visible;
        PipExitIcon.Visibility = _inPip ? Visibility.Visible : Visibility.Collapsed;
        var pipLabel = _inPip ? "Back in the window" : "Picture in picture";
        Label(PipButton, pipLabel, pipLabel);

        var showFullScreen = !_inPip;
        FullScreenButton.Visibility = showFullScreen ? Visibility.Visible : Visibility.Collapsed;
        FullScreenEnterIcon.Visibility = _fullScreen ? Visibility.Collapsed : Visibility.Visible;
        FullScreenLeaveIcon.Visibility = _fullScreen ? Visibility.Visible : Visibility.Collapsed;
        var fullLabel = _fullScreen ? "Leave full screen" : "Full screen";
        Label(FullScreenButton, fullLabel, fullLabel);
    }

    /// <summary>This runs all the time while a video plays. A tooltip that is open must not be replaced each time.</summary>
    private static void Label(Button button, string name, string tip)
    {
        if (AutomationProperties.GetName(button) != name || ToolTipService.GetToolTip(button) as string != tip)
        {
            AutomationProperties.SetName(button, name);
            ToolTipService.SetToolTip(button, tip);
        }
    }

    private void UpdatePlayerChrome()
    {
        if (!_session.PlayerActive)
        {
            return;
        }

        var times = _session.Player.Times;
        PlayerError.Text = _session.PlaybackError ?? "";
        PlayerError.Visibility = _session.PlaybackError == null ? Visibility.Collapsed : Visibility.Visible;
        PlayerTime.Text = DisplayFormat.Duration(_sliderDragging ? PlayerSlider.Value : times.Position);
        PlayerLength.Text = DisplayFormat.Duration(times.Duration);
        SyncTransportIcons();
        if (!_sliderDragging && times.Duration is > 0)
        {
            _settingSlider = true;
            PlayerSlider.Maximum = times.Duration.Value;
            PlayerSlider.Value = times.Position;
            _settingSlider = false;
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
        _session.PendingServerURL = ServerUrlBox.Text;
        _session.PendingToken = ServerTokenBox.Password;
        _session.ConfirmOpen();
        ServerTokenBox.Password = "";
        Refresh();
    }

    private void Rescan_Click(object sender, RoutedEventArgs e) => _session.Rescan();

    private void Stop_Click(object sender, RoutedEventArgs e) => _session.StopScan();

    private void Favorites_Click(object sender, RoutedEventArgs e) => _session.ShowFavorites(!_session.FavoritesOnly);

    /// <summary>A new menu for each click, because one with a chosen item takes no click the second time it opens.</summary>
    private void WatchFilter_Click(object sender, RoutedEventArgs e)
    {
        var menu = new MenuFlyout { Placement = FlyoutPlacementMode.BottomEdgeAlignedLeft };
        foreach (var filter in new[] { WatchFilter.All, WatchFilter.Unfinished, WatchFilter.InProgress, WatchFilter.Watched })
        {
            var item = new RadioMenuFlyoutItem { Text = FilterTitle(filter), GroupName = "watch", IsChecked = filter == _session.WatchFilter };
            item.Click += (_, _) => _session.WatchFilter = filter;
            menu.Items.Add(item);
        }

        menu.ShowAt(WatchFilterButton);
    }

    private static string FilterTitle(WatchFilter filter) => filter switch
    {
        WatchFilter.Unfinished => "Still to watch",
        WatchFilter.InProgress => "In progress",
        WatchFilter.Watched => "Watched",
        _ => "Show all",
    };

    private void ListLayout_Click(object sender, RoutedEventArgs e) => ShowLayout(grid: false);

    private void GridLayout_Click(object sender, RoutedEventArgs e) => ShowLayout(grid: true);

    /// <summary>Cards share the width, and each is high enough for its picture and three lines of text.</summary>
    private void GridScroller_SizeChanged(object sender, SizeChangedEventArgs e)
    {
        var width = GridScroller.ActualWidth - GridScroller.Padding.Left - GridScroller.Padding.Right;
        var gap = GridLayout.MinColumnSpacing;
        var columns = Math.Clamp(Math.Floor((width + gap) / (GridLayout.MinItemWidth + gap)), 1, GridLayout.MaximumRowsOrColumns);
        var picture = (width - gap * (columns - 1)) / columns - 20;
        GridLayout.MinItemHeight = Math.Ceiling(Math.Max(0, picture) * 9 / 16) + 84;
    }

    private void ShowLayout(bool grid)
    {
        _session.IsGrid = grid;
        // A click on the chosen half would switch it off.
        RefreshToolbar();
    }

    private void RefreshToolbar()
    {
        ListLayoutButton.IsChecked = !_session.IsGrid;
        GridLayoutButton.IsChecked = _session.IsGrid;
        var favorites = _session.FavoritesOnly;
        FavoritesIcon.Glyph = favorites ? "\uEB52" : "\uEB51";
        if (favorites)
        {
            FavoritesIcon.Foreground = new SolidColorBrush(Microsoft.UI.Colors.IndianRed);
        }
        else
        {
            FavoritesIcon.ClearValue(IconElement.ForegroundProperty);
        }

        var label = favorites ? "Showing favorites" : "Show favorites";
        AutomationProperties.SetName(FavoritesButton, label);
        ToolTipService.SetToolTip(FavoritesButton, label);
        foreach (var (button, title, column) in new[]
        {
            (TitleHeader, "Title", SortColumn.Title), (ProgressHeader, "Progress", SortColumn.Progress),
            (ChannelHeader, "Channel", SortColumn.Channel), (DateHeader, "Date", SortColumn.Date),
            (DurationHeader, "Duration", SortColumn.Duration), (SizeHeader, "Size", SortColumn.Size),
        })
        {
            // Recent keeps its own order.
            var sorted = !_session.RecentOnly && _session.Sort == column;
            button.Content = sorted ? title + (_session.SortDescending ? "  ↓" : "  ↑") : title;
            button.FontWeight = sorted ? FontWeights.SemiBold : FontWeights.Normal;
            AutomationProperties.SetName(button, title);
        }
    }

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

    private void Sidebar_ContainerContentChanging(ListViewBase sender, ContainerContentChangingEventArgs args)
    {
        // Containers are used again for other items.
        var header = !args.InRecycleQueue && args.Item is SidebarItem { Header: true };
        args.ItemContainer.IsEnabled = !header;
        args.ItemContainer.MinHeight = header ? 28 : 34;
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
                if (item.Key.StartsWith("collection:", StringComparison.Ordinal))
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
        // One that opened before takes no click when it opens again.
        _menu = new MenuFlyout();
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

        AddMenu("Open in External Player", () => OpenOrPlay(_session.OpenIn(_session.PreferredPlayer, ids), ids));
        AddMenu("Open with Default App", () => OpenOrPlay(_session.OpenIn(ExternalPlayer.SystemId, ids), ids));
        AddOpenWithMenu(ids);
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

    private void RefreshJobs() => JobsPanel.Show(_session.Jobs);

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
        if (_sliderDragging)
        {
            _sliderDragging = false;
            _session.Player.Seek(PlayerSlider.Value);
        }
    }

    /// <summary>While the slider is dragged, only the time beside it follows. The video moves when it is let go.</summary>
    private void Slider_Changed(object sender, Microsoft.UI.Xaml.Controls.Primitives.RangeBaseValueChangedEventArgs e)
    {
        if (_settingSlider)
        {
            return;
        }

        if (_sliderDragging)
        {
            PlayerTime.Text = DisplayFormat.Duration(e.NewValue);
        }
        else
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
        // The shortcut works from the player window too, and only one dialog can be open.
        if (_settingsOpen)
        {
            return;
        }

        _settingsOpen = true;
        var server = new TextBox { Header = "Index server", Text = _session.PendingServerURL ?? "", PlaceholderText = "http://server:8765" };
        var token = new PasswordBox { Header = "Access token", PlaceholderText = "Leave blank to keep the saved token" };
        var panel = new StackPanel { Spacing = 12, Width = 420 };
        AddPlayerSetting(panel);
        panel.Children.Add(new TextBlock { Text = "Video folder" });
        var folder = new TextBlock { TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
        var folderButtons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        Button? remove = null;
        void ShowFolder()
        {
            folder.Text = _session.VideoFolder ?? "Not chosen";
            remove!.Visibility = _session.VideoFolder == null ? Visibility.Collapsed : Visibility.Visible;
        }

        folderButtons.Children.Add(MakeButton("Choose Folder…", async () =>
        {
            if (await LibrarySession.PickFolder(WindowHandle) is { } picked)
            {
                _session.ChangeVideoFolder(picked);
                ShowFolder();
            }
        }));
        remove = MakeButton("Remove", () =>
        {
            _session.ChangeVideoFolder(null);
            ShowFolder();
        });
        folderButtons.Children.Add(remove);
        ShowFolder();
        panel.Children.Add(folder);
        panel.Children.Add(folderButtons);
        panel.Children.Add(new TextBlock
        {
            Text = "Optional. Videos play from the server. The folder is only for File Explorer, external players and Copy File Path.",
            TextWrapping = TextWrapping.Wrap,
            Opacity = 0.75,
        });
        panel.Children.Add(server);
        panel.Children.Add(token);
        panel.Children.Add(new TextBlock
        {
            Text = "The catalog, watch progress, and subjects live on the index server. The token stays on this PC. The xAI API key stays on the server. Leave the token blank to keep the one already saved.",
            TextWrapping = TextWrapping.Wrap,
            Opacity = 0.75,
        });
        var dialog = new ContentDialog
        {
            Title = "Settings",
            Content = new ScrollViewer { Content = panel },
            PrimaryButtonText = "Save",
            CloseButtonText = "Close",
            DefaultButton = ContentDialogButton.Primary,
            XamlRoot = XamlRoot,
        };
        var result = await ShowDialog(dialog);
        _settingsOpen = false;
        if (result == ContentDialogResult.Primary)
        {
            if (_session.ServerChanged(server.Text, token.Password))
            {
                _session.PendingServerURL = server.Text;
                _session.PendingToken = token.Password;
                _session.ConfirmOpen();
            }
        }

        Refresh();
    }

    private bool _dialogOpen;

    private async Task<ContentDialogResult> ShowDialog(ContentDialog dialog)
    {
        _dialogOpen = true;
        _fullScreen = false;
        PlacePlayer();
        try
        {
            return await dialog.ShowAsync();
        }
        finally
        {
            _dialogOpen = false;
            PlacePlayer();
        }
    }

    private void Error_Closed(InfoBar sender, InfoBarClosedEventArgs args) => _session.ErrorMessage = null;

    private void HandlePlaybackKey(KeyRoutedEventArgs e, XamlRoot? root)
    {
        if (HandleShortcut(e))
        {
            return;
        }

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
        _borderedPlayer = null;
        _playerRoot = root;
        _pipClose = close;
        if (!_trackingMainWindow && App.Window != null)
        {
            _trackingMainWindow = true;
            App.Window.AppWindow.Changed += (_, args) =>
            {
                if (_session.PlayerActive && !_inPip && !_placingPlayer && (args.DidPositionChange || args.DidSizeChange))
                {
                    PlacePlayerSoon();
                }
            };
        }
    }

    /// <summary>Whether the player window has its picture-in-picture border. Null before it was set up.</summary>
    private bool? _borderedPlayer;

    private void ConfigurePlayerPresenter()
    {
        if (_playerWindow?.AppWindow?.Presenter is not OverlappedPresenter presenter)
        {
            return;
        }

        if (_borderedPlayer == _inPip)
        {
            return;
        }

        _borderedPlayer = _inPip;
        _playerPlace = null;
        _pipPlaced = false;
        presenter.IsAlwaysOnTop = _inPip;
        presenter.IsResizable = _inPip;
        presenter.PreferredMinimumWidth = _inPip ? (int)Math.Round(320 * DisplayScale) : null;
        presenter.PreferredMinimumHeight = _inPip ? (int)Math.Round(180 * DisplayScale) : null;
        presenter.SetBorderAndTitleBar(_inPip, false);
        var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(_playerWindow);
        var owner = _inPip || App.Window == null
            ? 0
            : WinRT.Interop.WindowNative.GetWindowHandle(App.Window);
        SetWindowLongPtr(hwnd, GwlpHwndParent, owner);
        var style = GetWindowLongPtr(hwnd, GwlExStyle);
        style = (style | WsExToolWindow) & ~WsExAppWindow;
        SetWindowLongPtr(hwnd, GwlExStyle, style);
        SetWindowPos(hwnd, 0, 0, 0, 0, 0, SwpFrameChanged);
        if (_inPip)
        {
            SetWindowRgn(hwnd, 0, true);
        }
    }

    /// <summary>Where the borderless player window was put, or null when that is not known.</summary>
    private RectInt32? _playerPlace;

    /// <summary>
    /// Puts the player window on a part of the screen. Without a border, Windows still draws a thin light edge around it
    /// and the presenter puts that edge back when it is removed. So the window is made larger by the edge, and the edge is cut off.
    /// </summary>
    private void MovePlayerWindow(RectInt32 rect)
    {
        // Moving the window, even to where it is, takes the mouse away from the slider.
        if (_playerPlace == rect)
        {
            return;
        }

        _playerPlace = rect;
        var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(_playerWindow);
        var corner = default(PointInt32);
        ClientToScreen(hwnd, ref corner);
        GetClientRect(hwnd, out var inside);
        var outside = _playerWindow!.AppWindow;
        var left = Math.Max(0, corner.X - outside.Position.X);
        var top = Math.Max(0, corner.Y - outside.Position.Y);
        var across = Math.Max(0, outside.Size.Width - inside.Right);
        var down = Math.Max(0, outside.Size.Height - inside.Bottom);
        outside.MoveAndResize(new RectInt32(rect.X - left, rect.Y - top, rect.Width + across, rect.Height + down));
        // Windows owns the region from here on.
        SetWindowRgn(hwnd, CreateRectRgn(left, top, left + rect.Width, top + rect.Height), true);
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
    }

    private RectInt32 ElementScreenRect(FrameworkElement element)
    {
        var scale = element.XamlRoot?.RasterizationScale ?? 1;
        var root = App.Window?.Content as UIElement ?? element;
        var origin = element.TransformToVisual(root).TransformPoint(new Windows.Foundation.Point(0, 0));
        // The position of the window itself includes the invisible edge that resizes it.
        var window = default(PointInt32);
        ClientToScreen(WindowHandle, ref window);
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

    private bool _detailSized;

    /// <summary>In a small window the details leave more room for the list, until someone chooses their width.</summary>
    private void Columns_SizeChanged(object sender, SizeChangedEventArgs e)
    {
        var room = e.NewSize.Width - SidebarColumn.ActualWidth - 16;
        var width = _detailSized ? Math.Min(DetailWidth.Width.Value, room - 280) : Math.Min(500, room - 620);
        DetailWidth.Width = new GridLength(Math.Max(320, width));
    }

    private void ListHeader_SizeChanged(object sender, SizeChangedEventArgs e)
    {
        var columns = ColumnWidths.Shared;
        columns.Fit(ListHeader.ActualWidth - ListHeader.Padding.Left - ListHeader.Padding.Right - (ListHeader.ColumnSpacing * 5));
        foreach (var (index, edge) in new[] { (2, ColumnEdge2), (4, ColumnEdge4), (5, ColumnEdge5) })
        {
            edge.Visibility = columns.Hidden(index) ? Visibility.Collapsed : Visibility.Visible;
        }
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
            _detailSized = true;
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

    private bool _pipPlaced;

    /// <summary>Puts picture in picture in the corner when it opens. From then on it stays where it is moved to.</summary>
    private void PlacePipWindow()
    {
        if (_playerWindow == null || _pipPlaced)
        {
            return;
        }

        _pipPlaced = true;
        var work = WorkArea();
        var scale = DisplayScale;
        var fitted = FitPip((int)Math.Round(_session.PipWidth * scale), work, scale);
        var edge = (int)Math.Round(16 * scale);
        var x = work.X + work.Width - fitted.Width - edge;
        var y = work.Y + work.Height - fitted.Height - edge;
        _pipSizing = true;
        _playerWindow.AppWindow.MoveAndResize(new RectInt32(x, y, fitted.Width, fitted.Height));
        _pipSizing = false;
    }

    private double DisplayScale => XamlRoot?.RasterizationScale ?? 1;

    /// <summary>Picture in picture has no title bar, so the picture moves it.</summary>
    private void MovePipByDragging(UIElement picture)
    {
        (PointInt32 Pointer, PointInt32 Window)? start = null;
        picture.PointerPressed += (_, e) =>
        {
            if (_inPip && _playerWindow != null && e.GetCurrentPoint(picture).Properties.IsLeftButtonPressed && GetCursorPos(out var at))
            {
                start = (at, _playerWindow.AppWindow.Position);
                picture.CapturePointer(e.Pointer);
            }
        };
        picture.PointerMoved += (_, _) =>
        {
            if (start is { } from && _inPip && _playerWindow != null && GetCursorPos(out var at))
            {
                _playerWindow.AppWindow.Move(new PointInt32(from.Window.X + at.X - from.Pointer.X, from.Window.Y + at.Y - from.Pointer.Y));
            }
        };
        picture.PointerReleased += (_, e) =>
        {
            start = null;
            picture.ReleasePointerCapture(e.Pointer);
        };
        picture.PointerCaptureLost += (_, _) => start = null;
    }

    private void FitPipToAspect()
    {
        if (_pipSizing || _playerWindow == null)
        {
            return;
        }

        var work = WorkArea();
        var scale = DisplayScale;
        var fitted = FitPip(_playerWindow.AppWindow.Size.Width, work, scale);
        var size = _playerWindow.AppWindow.Size;
        if (size.Width != fitted.Width || size.Height != fitted.Height)
        {
            _pipSizing = true;
            _playerWindow.AppWindow.Resize(new SizeInt32(fitted.Width, fitted.Height));
            _pipSizing = false;
        }

        _session.SavePipWidth(fitted.Width / scale);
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

    private static (int Width, int Height) FitPip(int width, RectInt32 work, double scale)
    {
        int least = (int)Math.Round(320 * scale), lowest = (int)Math.Round(180 * scale);
        var maxWidth = Math.Max(least, work.Width / 2);
        var maxHeight = (int)Math.Floor(maxWidth * 9.0 / 16.0);
        if (maxHeight > work.Height)
        {
            maxHeight = Math.Max(lowest, work.Height);
            maxWidth = Math.Max(least, (int)Math.Floor(maxHeight * 16.0 / 9.0));
        }

        maxHeight = Math.Max(lowest, maxHeight);
        width = Math.Clamp(width, least, maxWidth);
        var height = (int)Math.Floor(width * 9.0 / 16.0);
        if (height > maxHeight)
        {
            height = maxHeight;
            width = Math.Max(least, (int)Math.Floor(height * 16.0 / 9.0));
        }

        return (width, Math.Max(lowest, height));
    }

    private const int GwlExStyle = -20;
    private const int GwlpHwndParent = -8;
    private const nint WsExToolWindow = 0x80;
    private const nint WsExAppWindow = 0x40000;

    /// <summary>SWP_FRAMECHANGED, without a change of place, size, order or focus.</summary>
    private const uint SwpFrameChanged = 0x37;

    [DllImport("user32.dll")]
    private static extern bool GetCursorPos(out PointInt32 point);

    [DllImport("user32.dll")]
    private static extern bool ClientToScreen(nint hWnd, ref PointInt32 point);

    private struct ClientRect
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    [DllImport("user32.dll")]
    private static extern bool GetClientRect(nint hWnd, out ClientRect rect);

    [DllImport("user32.dll")]
    private static extern int SetWindowRgn(nint hWnd, nint region, bool redraw);

    [DllImport("gdi32.dll")]
    private static extern nint CreateRectRgn(int left, int top, int right, int bottom);

    [DllImport("user32.dll")]
    private static extern bool SetWindowPos(nint hWnd, nint after, int x, int y, int width, int height, uint flags);

    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW", SetLastError = true)]
    private static extern nint GetWindowLongPtr(nint hWnd, int nIndex);

    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW", SetLastError = true)]
    private static extern nint SetWindowLongPtr(nint hWnd, int nIndex, nint dwNewLong);
}

public sealed class SidebarItem : INotifyPropertyChanged
{
    private string _count = "";

    public required string Key { get; init; }

    public required string Title { get; init; }

    public string Glyph { get; init; } = "";

    public string Count
    {
        get => _count;
        set
        {
            if (_count != value)
            {
                _count = value;
                PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(Count)));
            }
        }
    }

    /// <summary>The name of a section, or a note in one. It can't be chosen.</summary>
    public bool Header { get; init; }

    public double TitleSize => Header ? 12 : 14;

    public FontWeight TitleWeight => Header && Key != "none" ? Microsoft.UI.Text.FontWeights.SemiBold : Microsoft.UI.Text.FontWeights.Normal;

    public TextWrapping TitleWrapping => Header ? TextWrapping.Wrap : TextWrapping.NoWrap;

    public Visibility GlyphVisibility => Glyph.Length == 0 ? Visibility.Collapsed : Visibility.Visible;

    public override string ToString() => Title;

    public event PropertyChangedEventHandler? PropertyChanged;
}
