using System.ComponentModel;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using Microsoft.UI.Dispatching;
using Windows.Storage.Pickers;

namespace YouTubeDLViewer;

/// <summary>
/// The open library and what the window shows of it. Everything here runs on the window's thread.
/// Requests to the server are awaited, and an answer that arrives after the library, the search or the selection
/// has changed is dropped.
/// </summary>
public sealed partial class LibrarySession : INotifyPropertyChanged
{
    private readonly AppSettings _settings;
    private readonly InlinePlayer _player;
    private readonly Dictionary<long, WatchProgress> _lastNoted = [];

    /// <summary>Watch positions that the server does not have yet, the newest for each video.</summary>
    private readonly Dictionary<long, WatchProgress> _unsavedWatch = [];

    /// <summary>Lasts until a video is played from here again, because the player sends one more reading when it stops.</summary>
    private HeldMark? _heldMark;
    private Task? _watchSaving;
    private Task _watchRequest = Task.CompletedTask;
    private RemoteIndex? _store;

    /// <summary>Counts connections. An answer for an earlier library is dropped.</summary>
    private int _library;
    private int _scanGeneration;
    private int _detailGeneration;
    private int _playRequest;
    private bool _reloadWanted;
    private Task? _reloading;
    private bool _closed;
    private string? _databaseName;
    private string? _storedRoot;
    private string? _videoFolder;
    private bool _folderMissing;
    private string _searchText = "";
    private SearchScope _searchScope = SearchScope.All;
    private WatchFilter _watchFilter = WatchFilter.All;
    private bool _favoritesOnly;
    private bool _recentOnly;
    private bool _isGrid;
    private string? _collectionTag;
    private bool _isScanning;
    private string? _statusBanner;
    private string? _errorMessage;
    private string? _openError;
    private int _libraryCount;
    private int _favoriteCount;
    private int _recentCount;
    private DateTime? _lastScan;
    private VideoDetail? _detail;
    private StartupSnapshot? _snapshot;
    private string? _databasePath;
    private bool _indexUnavailable;
    private SortColumn _sort = SortColumn.Date;
    private bool _sortDescending = true;
    private bool _openVisible = true;

    public LibrarySession(DispatcherQueue queue)
    {
        _settings = AppSettings.Load();
        _player = new InlinePlayer(queue);
        _player.Sampled += OnPlayerSampled;
        _player.Continue += ContinuePlayback;
        _player.Changed += () =>
        {
            if (_closed)
            {
                return;
            }

            Raise(nameof(PlayerActive));
            Raise(nameof(PlaybackError));
            Raise(nameof(PlayerPaused));
            Raise(nameof(StatusLine));
            Changed?.Invoke();
        };
        StartChangeChecks(queue);
        _isGrid = _settings.Layout == "grid";
        _watchFilter = Enum.TryParse<WatchFilter>(_settings.WatchFilter, out var filter) ? filter : WatchFilter.All;
        _searchScope = Enum.TryParse<SearchScope>(_settings.SearchScope, out var scope) ? scope : SearchScope.All;
        _recentOnly = _settings.RecentOnly;
        _favoritesOnly = _recentOnly ? false : _settings.FavoritesOnly;
        PlayerHeight = _settings.PlayerHeight is >= 180 and <= 2000 ? _settings.PlayerHeight : 360;
        PendingServerURL = _settings.IndexServerURL;
    }

    public RowList<VideoItem> Rows { get; } = [];
    public IReadOnlyList<VideoCollection> Collections { get; private set; } = [];
    public List<long> Selection { get; } = [];
    public List<AppDataCatalog.Entry> CatalogChoices { get; } = [];

    public InlinePlayer Player => _player;
    public double PlayerHeight { get; set; }
    public string? PendingVideoFolder { get; private set; }
    public string? PendingServerURL { get; set; }
    public string PendingToken { get; set; } = "";
    public AppDataCatalog.Entry? ChosenCatalog { get; set; }

    /// <summary>Waiting for the server that was just entered.</summary>
    public bool Connecting { get; private set; }

    public bool OpenVisible
    {
        get => _openVisible;
        private set => Assign(ref _openVisible, value);
    }

    public bool HasLibrary => _store != null || _indexUnavailable || _snapshot != null;

    /// <summary>The server is connected, so grouping and a rescan can start.</summary>
    public bool CanUseIndex => _store != null;

    public IReadOnlyList<SavedComment> DetailComments { get; private set; } = [];

    public bool DetailCommentsFetched { get; private set; }

    public double PipWidth => _settings.PipWidth >= 320 ? _settings.PipWidth : 480;

    private const string IndexUnavailableBanner =
        "The index server isn't available. Showing the library from the last time it opened. This app connects again when the server is back.";

    private bool Searching => _searchText.Trim().Length > 0;
    public bool FolderMissing
    {
        get => _folderMissing;
        private set => Assign(ref _folderMissing, value);
    }

    public string? VideoFolder => _videoFolder;
    public string FolderTitle => LibraryPath.FolderName(_storedRoot ?? "") is { Length: > 0 } name ? name : "YouTube DL Viewer";
    public string SearchText
    {
        get => _searchText;
        set
        {
            if (Set(ref _searchText, value))
            {
                Reload();
            }
        }
    }

    public SearchScope SearchScope
    {
        get => _searchScope;
        set
        {
            if (Set(ref _searchScope, value))
            {
                _settings.SearchScope = value.ToString();
                _settings.Save();
                Reload();
            }
        }
    }

    public WatchFilter WatchFilter
    {
        get => _watchFilter;
        set
        {
            if (Set(ref _watchFilter, value))
            {
                _settings.WatchFilter = value.ToString();
                _settings.Save();
                Reload();
            }
        }
    }

    public bool FavoritesOnly => _favoritesOnly;
    public bool RecentOnly => _recentOnly;
    public bool IsGrid
    {
        get => _isGrid;
        set
        {
            if (Set(ref _isGrid, value))
            {
                _settings.Layout = value ? "grid" : "list";
                _settings.Save();
                Announce();
            }
        }
    }

    public string? CollectionTag => _collectionTag;
    public string? CollectionName => Collections.FirstOrDefault(item => item.Tag == _collectionTag)?.Name;
    public bool IsScanning
    {
        get => _isScanning;
        private set => Assign(ref _isScanning, value);
    }

    public string? ErrorMessage
    {
        get => _errorMessage;
        set
        {
            if (Set(ref _errorMessage, value))
            {
                Changed?.Invoke();
            }
        }
    }

    public string? OpenError
    {
        get => _openError;
        private set => Assign(ref _openError, value);
    }

    public int LibraryCount => _libraryCount;
    public int FavoriteCount => _favoriteCount;
    public int RecentCount => _recentCount;
    public VideoDetail? Detail => _detail;
    public bool PlayerActive => _player.IsActive;
    public string? PlaybackError => _player.PlaybackError;
    public bool PlayerPaused => _player.IsPaused;

    public string Subtitle
    {
        get
        {
            if (_isScanning)
            {
                return "Scanning…";
            }

            if (!HasLibrary)
            {
                return Connecting ? "Connecting…" : "No archive chosen";
            }

            if (_libraryCount == 0)
            {
                return "Empty index";
            }

            if (CollectionName is string name)
            {
                return $"{DisplayFormat.Decimal(Rows.Count)} in {name}";
            }

            if (_recentOnly)
            {
                return $"{DisplayFormat.Decimal(Rows.Count)} recent";
            }

            if (_favoritesOnly)
            {
                return $"{DisplayFormat.Decimal(Rows.Count)} favorites";
            }

            return $"{DisplayFormat.Decimal(_libraryCount)} videos";
        }
    }

    public string StatusLine
    {
        get
        {
            if (_player.IsActive && _player.PlaybackError is string playbackError)
            {
                return playbackError;
            }

            if (_isScanning && _scanProgress is ScanProgress progress)
            {
                var line = $"Scanning… {DisplayFormat.Decimal(progress.VideosFound)} videos · {DisplayFormat.Decimal(progress.SeenEntries)} items";
                return string.IsNullOrEmpty(progress.CurrentFile) ? line : line + " · " + progress.CurrentFile;
            }

            if (_indexUnavailable && _statusBanner != null)
            {
                return _statusBanner;
            }

            var trimmed = _searchText.Trim();
            if (trimmed.Length > 0 || _watchFilter != WatchFilter.All || _favoritesOnly || _recentOnly)
            {
                return $"{DisplayFormat.Decimal(Rows.Count)} shown · {DisplayFormat.Decimal(_libraryCount)} in the library";
            }

            if (_statusBanner != null)
            {
                return _statusBanner;
            }

            if (_lastScan is DateTime scan)
            {
                return "Indexed " + scan.ToLocalTime().ToString("g");
            }

            return _store == null && _snapshot == null ? "Connect to the index server to begin" : "Not scanned yet";
        }
    }

    private ScanProgress? _scanProgress;

    public event PropertyChangedEventHandler? PropertyChanged;
    public event Action? Changed;

    /// <summary>Watch position moved. The row already updated itself.</summary>
    public event Action? ProgressNoted;

    /// <summary>The list is being reordered. Selection changes from that are not user input.</summary>
    public bool HoldSelection => _holdSelection > 0;

    private int _holdSelection;

    private void HoldRows(Action action)
    {
        _holdSelection++;
        try
        {
            action();
        }
        finally
        {
            _holdSelection--;
        }
    }

    public void Startup()
    {
        ForgetShareLogin();
        if (string.IsNullOrWhiteSpace(_settings.IndexServerURL) || string.IsNullOrWhiteSpace(_settings.IndexServerToken))
        {
            PrepareOpen(_settings.VideoFolder);
            return;
        }

        OpenVisible = false;
        if (!string.IsNullOrEmpty(_settings.DatabaseName))
        {
            _databaseName = _settings.DatabaseName;
            _databasePath = IndexDirectory.SnapshotKey(_settings.IndexServerURL, _databaseName);
            _storedRoot = _settings.StoredRoot;
            UseVideoFolder(_settings.VideoFolder);
            if (StartupCache.Load(_databasePath) is { } snapshot)
            {
                ShowSnapshot(snapshot);
            }
        }

        Connecting = _snapshot == null;
        Announce();
        Attempt(() => Connect(_settings.IndexServerURL, _settings.IndexServerToken, _settings.DatabaseName, _settings.VideoFolder, chosen: false));
    }

    public void PrepareOpen(string? videoFolder)
    {
        StopWaitingForServer();
        PendingVideoFolder = videoFolder;
        ChosenCatalog = null;
        CatalogChoices.Clear();
        OpenError = null;
        OpenVisible = true;
        Announce();
    }

    /// <summary>Uses another video folder at once. Null uses none.</summary>
    public void ChangeVideoFolder(string? folder)
    {
        UseVideoFolder(folder == null ? null : LibraryPath.Normalize(folder));
        PendingVideoFolder = _videoFolder;
        _settings.VideoFolder = _videoFolder;
        _settings.Save();
        Announce();
    }

    public async Task PickVideoFolder(IntPtr window)
    {
        var folder = await PickFolder(window);
        if (folder == null)
        {
            return;
        }

        PendingVideoFolder = folder;
        Announce();
    }

    public void ConfirmOpen()
    {
        var url = (PendingServerURL ?? "").Trim();
        var token = string.IsNullOrWhiteSpace(PendingToken) ? _settings.IndexServerToken : PendingToken.Trim();
        if (string.IsNullOrWhiteSpace(url) || string.IsNullOrWhiteSpace(token))
        {
            OpenError = "Add the index server address and token.";
            Announce();
            return;
        }

        if (!url.StartsWith("http://", StringComparison.OrdinalIgnoreCase)
            && !url.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
        {
            OpenError = "The index server address needs to start with http:// or https://.";
            Announce();
            return;
        }

        PendingToken = "";
        OpenError = null;
        Connecting = true;
        Announce();
        var video = string.IsNullOrWhiteSpace(PendingVideoFolder) ? null : LibraryPath.Normalize(PendingVideoFolder);
        // Another folder can mean another library, so the last one is not assumed.
        var last = string.Equals(video, _settings.VideoFolder, StringComparison.OrdinalIgnoreCase) || video == null
            ? _settings.DatabaseName
            : null;
        Attempt(() => Connect(url, token, ChosenCatalog?.Database ?? last, video, chosen: true));
    }

    /// <summary>True when Save in Settings has to connect again.</summary>
    public bool ServerChanged(string url, string token) =>
        _store == null
        || !string.IsNullOrWhiteSpace(token)
        || !string.Equals(url.Trim(), _settings.IndexServerURL, StringComparison.Ordinal);

    public void ShowFavorites(bool on)
    {
        _favoritesOnly = on;
        if (on)
        {
            _recentOnly = false;
            _collectionTag = null;
        }

        PersistBrowsing();
        Reload();
    }

    public void ShowRecent(bool on)
    {
        _recentOnly = on;
        if (on)
        {
            _favoritesOnly = false;
            _collectionTag = null;
        }

        PersistBrowsing();
        Reload();
    }

    public void ShowCollection(string? tag)
    {
        _collectionTag = tag;
        if (tag != null)
        {
            _favoritesOnly = false;
            _recentOnly = false;
        }

        PersistBrowsing();
        Raise(nameof(CollectionName));
        Reload();
    }

    public void ShowEntireLibrary()
    {
        _favoritesOnly = false;
        _recentOnly = false;
        _collectionTag = null;
        _watchFilter = WatchFilter.All;
        _searchText = "";
        PersistBrowsing();
        Raise(nameof(WatchFilter));
        Raise(nameof(SearchText));
        Reload();
    }

    public SortColumn Sort => _sort;

    public bool SortDescending => _sortDescending;

    public void ToggleSort(SortColumn column)
    {
        if (_sort == column)
        {
            _sortDescending = !_sortDescending;
        }
        else
        {
            _sort = column;
            _sortDescending = column is SortColumn.Date or SortColumn.Duration or SortColumn.Size;
        }

        ApplySort();
        Changed?.Invoke();
    }

    /// <param name="confirmedRemovals">How many missing videos someone agreed to remove.</param>
    public void Rescan(int? confirmedRemovals = null)
    {
        if (_store is { } store && !_isScanning)
        {
            Attempt(() => Scan(store, confirmedRemovals));
        }
    }

    private async Task Scan(RemoteIndex store, int? confirmedRemovals)
    {
        var generation = ++_scanGeneration;
        var started = DateTime.UtcNow;
        IsScanning = true;
        MissingVideos = null;
        _scanProgress = ScanProgress.Empty;
        Announce();
        try
        {
            var status = await store.StartRescan(confirmedRemovals);
            while (generation == _scanGeneration && status.Running)
            {
                await Task.Delay(400);
                status = await store.RescanStatus();
                if (generation == _scanGeneration && status.Progress is { } progress)
                {
                    _scanProgress = progress;
                    Raise(nameof(StatusLine));
                    Changed?.Invoke();
                    if (progress.WroteRows)
                    {
                        Reload();
                    }
                }
            }

            if (generation != _scanGeneration)
            {
                return;
            }

            var askAboutMissing = status.Summary is { CanConfirmRemoval: true };
            if (!string.IsNullOrEmpty(status.Error) && !askAboutMissing)
            {
                ErrorMessage = status.Error;
            }
            else if (status.Summary is { } summary)
            {
                _statusBanner = Banner(summary, started);
            }

            EndScan();
            ThumbnailImages.Reset(store.Thumbnail);
            await ReloadNow();
            await RefreshCollections();
            await CaptureSnapshot();
            LoadDetail();
            if (generation != _scanGeneration)
            {
                return;
            }

            _videosRevision = _listedRevision;
            Attempt(LoadSoundOnly);
            WatchGrouping(store, start: false);
            WatchYouTube(store);
            if (askAboutMissing)
            {
                // Asked last, because the answer can start another rescan.
                MissingVideos = status.Summary?.Withheld;
                Changed?.Invoke();
            }
        }
        finally
        {
            if (generation == _scanGeneration && _isScanning)
            {
                EndScan();
            }
        }
    }

    private void EndScan()
    {
        IsScanning = false;
        _scanProgress = null;
        Announce();
    }

    public void StopScan()
    {
        _scanGeneration++;
        EndScan();
        if (_store is { } store)
        {
            var generation = _scanGeneration;
            Attempt(async () =>
            {
                await store.StopRescan();
                if (generation != _scanGeneration)
                {
                    return;
                }

                // The rescan stored videos before it stopped.
                await ReloadNow();
                await RefreshCollections();
                await CaptureSnapshot();
                if (generation == _scanGeneration)
                {
                    _videosRevision = _listedRevision;
                }
            });
        }
    }

    public void SelectOnly(long id)
    {
        Selection.Clear();
        Selection.Add(id);
        LoadDetail();
        MarkSelection();
        Changed?.Invoke();
    }

    public void ToggleSelected(long id)
    {
        if (!Selection.Remove(id))
        {
            Selection.Add(id);
        }

        LoadDetail();
        MarkSelection();
        Changed?.Invoke();
    }

    public void SelectRange(long id, IReadOnlyList<VideoItem> ordered)
    {
        var anchor = Selection.Count == 0 ? id : Selection[0];
        var start = IndexOf(ordered, anchor);
        var end = IndexOf(ordered, id);
        if (start < 0 || end < 0)
        {
            SelectOnly(id);
            return;
        }

        if (start > end)
        {
            (start, end) = (end, start);
        }

        Selection.Clear();
        for (var i = start; i <= end; i++)
        {
            Selection.Add(ordered[i].Id);
        }

        LoadDetail();
        MarkSelection();
        Changed?.Invoke();
    }

    public void SyncSelection(IEnumerable<long> ids)
    {
        Selection.Clear();
        Selection.AddRange(ids);
        LoadDetail();
        MarkSelection();
        Changed?.Invoke();
    }

    /// <summary>Asks the server for an address and plays it in this window. Of several videos, the first one plays.</summary>
    public async Task PlayAsync(IReadOnlyList<long> ids, bool fromStart)
    {
        ErrorMessage = null;
        if (Chosen(ids).FirstOrDefault() is not { } video)
        {
            return;
        }

        if (await Stream(video.Id, fromStart ? 0 : null))
        {
            NoteViewed([video.Id]);
        }
    }

    private sealed record ChosenVideo(long Id, string IndexedPath, double ResumePosition, string? WebpageUrl);

    /// <summary>
    /// These videos in the order of the list. A search can hide the selected video while its details stay open, so that one counts too.
    /// </summary>
    private List<ChosenVideo> Chosen(IReadOnlyList<long> ids)
    {
        var chosen = Rows
            .Where(row => ids.Contains(row.Id))
            .Select(row => new ChosenVideo(row.Id, row.IndexedPath, row.ResumePosition, row.WebpageUrl))
            .ToList();
        if (_detail is { } detail && ids.Contains(detail.Id) && chosen.All(video => video.Id != detail.Id))
        {
            chosen.Add(new ChosenVideo(detail.Id, detail.Path, detail.ResumePosition, detail.WebpageUrl));
        }

        return chosen;
    }

    private void ContinuePlayback(long id, double position) => Attempt(() => Stream(id, position));

    /// <summary>
    /// Where to go on with a video. Another device may have played it since the list was read, so the server says.
    /// </summary>
    private async Task<double> CurrentPosition(RemoteIndex store, long id)
    {
        // Otherwise the server would answer with an older position than the one that was just reached here.
        await SaveWaitingWatches();
        var stored = await store.Detail(id);
        return _unsavedWatch.TryGetValue(id, out var waiting) ? waiting.ResumePosition : stored?.ResumePosition ?? 0;
    }

    /// <param name="position">Null to go on where the video was left.</param>
    private async Task<bool> Stream(long id, double? position)
    {
        if (_store is not { } store)
        {
            ErrorMessage = StoreError.ServerUnavailable().Message;
            return false;
        }

        // The newest request wins, however long the server takes over each one.
        var request = ++_playRequest;
        try
        {
            var start = position ?? await CurrentPosition(store, id);
            var url = await store.PlaybackUrl(id);
            if (request != _playRequest || _closed)
            {
                return false;
            }

            // This first sends the last reading of the video before it.
            _player.Play(id, url, start);
            _heldMark = null;
            return true;
        }
        catch (StoreError ex)
        {
            if (request == _playRequest)
            {
                ErrorMessage = ex.Message;
            }

            return false;
        }
    }

    /// <summary>False when none of these files is on this PC, so the caller plays the video in this window.</summary>
    public Task<bool> OpenWith(IntPtr window, IReadOnlyList<long> ids) =>
        OpenFiles([.. ids.Take(1)], path => ShellActions.OpenWith(window, path));

    private async Task<bool> OpenFiles(IReadOnlyList<long> ids, Action<string> open)
    {
        var paths = await LocalPaths(ids);
        if (paths.Count == 0)
        {
            return false;
        }

        try
        {
            foreach (var path in paths)
            {
                open(path);
            }

            NoteViewed(ids);
        }
        catch (Exception ex) when (ex is Win32Exception or IOException or COMException)
        {
            ErrorMessage = ex.Message;
        }

        return true;
    }

    public void Reveal(IReadOnlyList<long> ids) => Attempt(async () =>
    {
        if ((await LocalPaths(ids)).FirstOrDefault() is { } path)
        {
            ShellActions.Reveal(path);
        }
        else
        {
            ErrorMessage = "That file isn't on this PC.";
        }
    });

    public void OpenSource(IReadOnlyList<long> ids)
    {
        var url = Chosen(ids).FirstOrDefault()?.WebpageUrl;
        if (!string.IsNullOrWhiteSpace(url))
        {
            Attempt(() =>
            {
                ShellActions.OpenLink(url);
                return Task.CompletedTask;
            });
        }
    }

    public void CopyLink(IReadOnlyList<long> ids)
    {
        var url = Chosen(ids).FirstOrDefault()?.WebpageUrl;
        if (!string.IsNullOrWhiteSpace(url))
        {
            ShellActions.CopyText(url);
        }
    }

    public void CopyPaths(IReadOnlyList<long> ids) => Attempt(async () =>
    {
        var paths = await LocalPaths(ids);
        if (paths.Count > 0)
        {
            ShellActions.CopyText(string.Join(Environment.NewLine, paths));
        }
        else
        {
            ErrorMessage = "That file isn't on this PC.";
        }
    });

    public void Mark(IReadOnlyList<long> ids, bool watched)
    {
        var progress = watched ? WatchRules.MarkWatched() : WatchRules.MarkUnwatched();
        HeldMark? held = null;
        if (_store != null && _player.IsActive && ids.Contains(_player.VideoId))
        {
            var (position, duration) = _player.Times;
            _heldMark = held = new HeldMark(_player.VideoId, WatchRules.Finished(position, duration));
        }

        Change(new LibraryChange.Watch(progress), ids, async (store, id) =>
        {
            // A position that is still waiting to be saved is older than this.
            _unsavedWatch.Remove(id);
            try
            {
                await store.SetWatch(id, progress);
            }
            catch (StoreError)
            {
                // The mark is not stored, so the place in the video counts again.
                if (ReferenceEquals(_heldMark, held))
                {
                    _heldMark = null;
                }

                throw;
            }

            _lastNoted[id] = progress;
        });
    }

    public void SetFavorite(IReadOnlyList<long> ids, bool favorite) =>
        Change(new LibraryChange.Favorite(favorite), ids, (store, id) => store.SetFavorite(id, favorite));

    private void ForgetShareLogin()
    {
        if (_settings.SmbUser is not { } user)
        {
            return;
        }

        _settings.SmbUser = null;
        _settings.Save();
        if (user.Trim().Length > 0)
        {
            _ = Task.Run(() => SecretStore.ClearSmb(user));
        }
    }

    public void SavePlayerHeight()
    {
        _settings.PlayerHeight = PlayerHeight;
        _settings.Save();
    }

    public void SavePipWidth(double width)
    {
        if (width < 320 || Math.Abs(_settings.PipWidth - width) < 1)
        {
            return;
        }

        _settings.PipWidth = width;
        _settings.Save();
    }

    /// <summary>The app is closing. The last position and the startup list are written before this returns, but it does not wait long.</summary>
    public void Shutdown()
    {
        if (_closed)
        {
            return;
        }

        _closed = true;
        _player.Close(TimeSpan.FromSeconds(2));
        FinishWatchSaves(TimeSpan.FromSeconds(3));
        FinishSnapshotSave(TimeSpan.FromSeconds(3));
        _library++;
        _scanGeneration++;
        _groupGeneration++;
        _youTubeGeneration++;
        _store = null;
        SavePlayerHeight();
    }

    public string EmptyTitle
    {
        get
        {
            if (!HasLibrary)
            {
                return Connecting ? "Connecting to the index server…" : "No Library";
            }

            if (_isScanning)
            {
                return "Scanning Archive";
            }

            if (_searchText.Trim().Length > 0)
            {
                return "No Matches";
            }

            if (_recentOnly && _collectionTag == null && _watchFilter == WatchFilter.All)
            {
                return "No Recent Videos";
            }

            if (_favoritesOnly && _collectionTag == null && _watchFilter == WatchFilter.All)
            {
                return "No Favorites";
            }

            if (_collectionTag != null || _watchFilter != WatchFilter.All || _favoritesOnly || _recentOnly)
            {
                return CollectionName ?? "Nothing Matches";
            }

            return "No Videos Found";
        }
    }

    public string EmptyDetail
    {
        get
        {
            if (!HasLibrary)
            {
                return "Enter the index server address and token. Videos play from the server.";
            }

            if (_recentOnly && _searchText.Trim().Length == 0 && _watchFilter == WatchFilter.All && _collectionTag == null)
            {
                return "Play a video and it shows up here.";
            }

            if (_favoritesOnly && _searchText.Trim().Length == 0 && _watchFilter == WatchFilter.All && _collectionTag == null)
            {
                return "Favorite a video and it shows up here.";
            }

            if (_libraryCount == 0)
            {
                return "The index server has not scanned this archive yet. Rescan asks the server to read it.";
            }

            return $"{DisplayFormat.Decimal(_libraryCount)} videos are indexed.";
        }
    }

    public bool ShowRows => Rows.Count > 0;

    private static string Banner(ScanSummary summary, DateTime started)
    {
        var elapsed = DisplayFormat.Elapsed((DateTime.UtcNow - started).TotalSeconds);
        return summary.Cancelled
            ? $"Scan stopped · {DisplayFormat.Decimal(summary.Updated)} updated"
            : summary.IoErrors > 0
                ? $"Scan finished in {elapsed} with errors · {DisplayFormat.Decimal(summary.Updated)} updated. Missing files were left in the index."
                : summary.Withheld is int kept
                    ? $"Scan finished in {elapsed} · {DisplayFormat.Decimal(summary.Updated)} updated · {DisplayFormat.Decimal(kept)} missing videos were kept"
                    : $"Scan finished in {elapsed} · {DisplayFormat.Decimal(summary.Updated)} updated · {DisplayFormat.Decimal(summary.Removed)} removed";
    }

    private void Reload() => Attempt(ReloadNow);

    /// <summary>
    /// Reads the list again. Letters typed in quick succession become one request, and only one runs at a time.
    /// The task ends once the list on screen is the one that was asked for last.
    /// </summary>
    private Task ReloadNow()
    {
        if (_store == null)
        {
            ShowOfflineRows();
            return Task.CompletedTask;
        }

        _reloadWanted = true;
        return _reloading ??= RunReloads();
    }

    private async Task RunReloads()
    {
        try
        {
            while (_reloadWanted)
            {
                _reloadWanted = false;
                await Task.Delay(80);
                if (!_reloadWanted)
                {
                    await ReadList();
                }
            }
        }
        finally
        {
            _reloading = null;
        }
    }

    private async Task ReadList()
    {
        if (_store is not { } store)
        {
            return;
        }

        var library = _library;
        var asked = (_searchText, _searchScope, _watchFilter, _collectionTag, _favoritesOnly, _recentOnly);
        IndexLibraryInfo info;
        IReadOnlyList<VideoListRow> listed;
        try
        {
            info = await store.Info();
            listed = await store.List(_searchText, _searchScope, _watchFilter, _collectionTag, _favoritesOnly, _recentOnly);
        }
        catch (StoreError ex)
        {
            if (library == _library)
            {
                ErrorMessage = ex.Message;
            }

            return;
        }

        if (library != _library)
        {
            return;
        }

        if (asked != (_searchText, _searchScope, _watchFilter, _collectionTag, _favoritesOnly, _recentOnly))
        {
            _reloadWanted = true;
            return;
        }

        ShowCounts(info.Revision, info.Scan);
        _listedRevision = info.Revision;
        if (!Searching && _watchFilter == WatchFilter.All && _collectionTag == null && !_favoritesOnly && !_recentOnly)
        {
            _wholeList = (info.Revision, listed);
        }

        ShowRowsOf(listed);
        Announce();
    }

    private void ShowCounts(IndexRevision revision, ScanInfo scan)
    {
        _libraryCount = revision.VideoCount;
        _favoriteCount = revision.FavoriteCount;
        _recentCount = revision.RecentCount;
        _lastScan = scan.FinishedAt;
    }

    /// <summary>Rows that did not change stay the same objects, so their thumbnails and the scroll position stay.</summary>
    private void ShowRowsOf(IReadOnlyList<VideoListRow> listed)
    {
        var shown = new Dictionary<long, VideoItem>();
        foreach (var item in Rows)
        {
            shown[item.Id] = item;
        }

        var items = new List<VideoItem>(listed.Count);
        foreach (var row in listed)
        {
            if (shown.TryGetValue(row.Id, out var item)
                && item.Row with { WatchStatus = row.WatchStatus, WatchPosition = row.WatchPosition, IsFavorite = row.IsFavorite } == row)
            {
                if (item.Row != row)
                {
                    item.ApplyWatch(row.WatchStatus, row.WatchPosition, row.IsFavorite);
                }

                items.Add(item);
            }
            else
            {
                items.Add(new VideoItem(row));
            }
        }

        HoldRows(() => Rows.Show(Sorted(items)));

        // A search that hides the chosen video leaves its details open, as on the Mac.
        if (!Searching)
        {
            var valid = listed.Select(row => row.Id).ToHashSet();
            if (Selection.RemoveAll(id => !valid.Contains(id)) > 0)
            {
                LoadDetail();
            }
        }

        MarkSelection();
    }

    private void MarkSelection()
    {
        var chosen = Selection.ToHashSet();
        foreach (var row in Rows)
        {
            row.SetSelected(chosen.Contains(row.Id));
            row.SetSoundOnly(_soundOnly.Contains(row.Id));
        }
    }

    private bool ApplySort()
    {
        var changed = false;
        HoldRows(() => changed = Rows.Show(Sorted(Rows)));
        return changed;
    }

    private IReadOnlyList<VideoItem> Sorted(IReadOnlyList<VideoItem> rows)
    {
        if (_recentOnly)
        {
            return rows.OrderByDescending(row => row.ViewedAt).ThenBy(row => row.Id).ToList();
        }

        return _sort switch
        {
            SortColumn.Title => Order(rows, row => row.Title, text: true),
            SortColumn.Channel => Order(rows, row => row.Channel, text: true),
            SortColumn.Duration => Order(rows, row => row.DurationSort, text: false),
            SortColumn.Size => Order(rows, row => row.SizeSort, text: false),
            SortColumn.Progress => Order(rows, row => row.ProgressSort, text: false),
            _ => Order(rows, row => row.DateSort, text: false),
        };
    }

    private List<VideoItem> Order<T>(IReadOnlyList<VideoItem> rows, Func<VideoItem, T> key, bool text)
        where T : IComparable<T>
    {
        var list = rows.ToList();
        list.Sort((a, b) =>
        {
            var result = text
                ? StrCmpLogicalW(key(a)?.ToString() ?? "", key(b)?.ToString() ?? "")
                : key(a).CompareTo(key(b));
            if (result == 0)
            {
                result = string.Compare(a.IndexedPath, b.IndexedPath, StringComparison.OrdinalIgnoreCase);
            }

            return _sortDescending ? -result : result;
        });
        return list;
    }

    private async Task RefreshCollections()
    {
        if (_store is not { } store)
        {
            return;
        }

        var library = _library;
        var listed = await store.SubjectCollections();
        if (library != _library)
        {
            return;
        }

        Collections = listed;
        if (_collectionTag != null && listed.All(item => item.Tag != _collectionTag))
        {
            _collectionTag = null;
            Reload();
        }

        Raise(nameof(CollectionName));
        Changed?.Invoke();
    }

    /// <summary>Reads the chosen video again. The details on screen stay until the new ones arrive.</summary>
    private void LoadDetail()
    {
        var generation = ++_detailGeneration;
        if (_store is not { } store || Selection.Count != 1)
        {
            _detail = null;
            ShowComments(null);
            Raise(nameof(Detail));
            Changed?.Invoke();
            return;
        }

        var id = Selection[0];
        Attempt(async () =>
        {
            try
            {
                var detail = await store.Detail(id);
                if (generation != _detailGeneration)
                {
                    return;
                }

                if (_detail?.Id != id)
                {
                    ShowComments(null);
                }

                _detail = detail;
                Raise(nameof(Detail));
                Changed?.Invoke();
                await LoadComments(store, detail?.VideoId, generation);
            }
            catch (StoreError)
            {
                if (generation != _detailGeneration)
                {
                    return;
                }

                // The details of another video would look as if they belong to this one.
                if (_detail?.Id != id)
                {
                    _detail = null;
                    ShowComments(null);
                    Raise(nameof(Detail));
                    Changed?.Invoke();
                }

                throw;
            }
        });
    }

    /// <summary>The first id is the most recently viewed.</summary>
    private void NoteViewed(IReadOnlyList<long> ids)
    {
        if (_store is not { } store || ids.Count == 0)
        {
            return;
        }

        Attempt(async () =>
        {
            var now = DateTime.UtcNow;
            // Stored oldest first, so each one is the newest view when it is recorded.
            for (var i = ids.Count - 1; i >= 0; i--)
            {
                var at = now.AddSeconds(-i);
                await Apply(store, new LibraryChange.Viewed(at), [ids[i]], (remote, id) => remote.RecordView(id, at));
            }
        });
    }

    private void OnPlayerSampled(long id, WatchProgress progress)
    {
        if (_heldMark?.Drops(id, progress) != true)
        {
            OnSampled(id, progress);
        }
    }

    private void OnSampled(long id, WatchProgress progress)
    {
        if (_store == null
            || (_lastNoted.TryGetValue(id, out var previous)
                && previous.Status == progress.Status
                && Math.Abs(previous.Position - progress.Position) < (_closed ? 1 : 5)))
        {
            return;
        }

        _lastNoted[id] = progress;
        SaveWatch(id, progress);
        PatchSnapshot(id, progress);
        if (_closed)
        {
            return;
        }

        if (_detail?.Id == id)
        {
            _detail.WatchStatus = progress.Status;
            _detail.WatchPosition = progress.Position;
        }

        if (Rows.FirstOrDefault(row => row.Id == id) is not { } item)
        {
            ProgressNoted?.Invoke();
            return;
        }

        if (!Matches(progress.Status))
        {
            HoldRows(() => Rows.Remove(item));
            if (Selection.Remove(id))
            {
                LoadDetail();
            }

            Announce();
            return;
        }

        var statusChanged = item.WatchStatus != progress.Status;
        item.ApplyWatch(progress.Status, progress.Position, item.IsFavorite);

        // The other columns do not change while a video plays.
        var reordered = _sort == SortColumn.Progress && !_recentOnly && ApplySort();
        if (statusChanged || reordered)
        {
            Changed?.Invoke();
            return;
        }

        ProgressNoted?.Invoke();
    }

    private void SaveWatch(long id, WatchProgress progress)
    {
        _unsavedWatch[id] = progress;
        _ = SaveWaitingWatches();
    }

    /// <summary>One request at a time, so an older position cannot arrive after a newer one.</summary>
    private async Task SaveWatches(RemoteIndex store, int library)
    {
        try
        {
            while (library == _library && !_closed && _unsavedWatch.Count > 0)
            {
                var (id, progress) = _unsavedWatch.First();
                var request = store.SetWatch(id, progress);
                _watchRequest = request;
                var stored = await request;
                if (library == _library)
                {
                    NoteStored(stored, progress.UpdatedAt);
                }

                if (library == _library && _unsavedWatch.TryGetValue(id, out var newest) && newest == progress)
                {
                    _unsavedWatch.Remove(id);
                }
            }
        }
        catch (StoreError ex)
        {
            // Without a server the position is kept, and goes along with the next one. A refusal would only be repeated.
            if (library == _library && !ex.IsServerUnavailable)
            {
                _unsavedWatch.Clear();
            }
        }
    }

    /// <summary>Blocks, so it may only be used while the app closes. These requests do not need the window's thread.</summary>
    private void FinishWatchSaves(TimeSpan limit)
    {
        if (_store is not { } store)
        {
            return;
        }

        var running = _watchRequest;
        var left = _unsavedWatch.ToList();
        _unsavedWatch.Clear();
        Task.Run(async () =>
        {
            try
            {
                await running.ConfigureAwait(false);
            }
            catch (StoreError)
            {
            }

            try
            {
                foreach (var (id, progress) in left)
                {
                    await store.SetWatch(id, progress).ConfigureAwait(false);
                }
            }
            catch (StoreError)
            {
            }
        }).Wait(limit);
    }

    private bool Matches(WatchStatus status) => _watchFilter switch
    {
        WatchFilter.Unfinished => status != WatchStatus.Watched,
        WatchFilter.InProgress => status == WatchStatus.InProgress,
        WatchFilter.Watched => status == WatchStatus.Watched,
        _ => true,
    };

    /// <summary>The files that are on this PC. A folder on a sleeping disk or a share can take seconds to answer.</summary>
    private Task<List<string>> LocalPaths(IReadOnlyList<long> ids)
    {
        if (_videoFolder is not { Length: > 0 } folder || _storedRoot is not { } root)
        {
            return Task.FromResult(new List<string>());
        }

        var stored = Chosen(ids).Select(video => video.IndexedPath).ToList();
        return Task.Run(() => stored
            .Select(path => LibraryPath.LocalPath(path, root, folder))
            .OfType<string>()
            .Where(File.Exists)
            .ToList());
    }

    private void UseVideoFolder(string? folder)
    {
        _videoFolder = folder;
        FolderMissing = false;
        if (!string.IsNullOrEmpty(folder))
        {
            Attempt(async () =>
            {
                var missing = !await Task.Run(() => Directory.Exists(folder));
                if (folder == _videoFolder && missing != FolderMissing)
                {
                    FolderMissing = missing;
                    Changed?.Invoke();
                }
            });
        }
    }

    /// <summary>Runs work that nobody waits for. A failure is shown in the window instead of ending the app.</summary>
    private async void Attempt(Func<Task> work)
    {
        try
        {
            await work();
        }
        catch (Exception ex)
        {
            if (!_closed)
            {
                ErrorMessage = ex.Message;
            }
        }
    }

    private void PersistBrowsing()
    {
        _settings.FavoritesOnly = _favoritesOnly;
        _settings.RecentOnly = _recentOnly;
        _settings.WatchFilter = _watchFilter.ToString();
        _settings.Save();
        Raise(nameof(FavoritesOnly));
        Raise(nameof(RecentOnly));
        Raise(nameof(CollectionTag));
    }

    public static async Task<string?> PickFolder(IntPtr window)
    {
        var picker = new FolderPicker();
        picker.FileTypeFilter.Add("*");
        WinRT.Interop.InitializeWithWindow.Initialize(picker, window);
        var folder = await picker.PickSingleFolderAsync();
        return folder?.Path;
    }

    private static int IndexOf(IReadOnlyList<VideoItem> rows, long id)
    {
        for (var i = 0; i < rows.Count; i++)
        {
            if (rows[i].Id == id)
            {
                return i;
            }
        }

        return -1;
    }

    private void Announce()
    {
        Raise(nameof(HasLibrary));
        Raise(nameof(FolderTitle));
        Raise(nameof(Subtitle));
        Raise(nameof(StatusLine));
        Raise(nameof(ShowRows));
        Raise(nameof(EmptyTitle));
        Raise(nameof(EmptyDetail));
        Raise(nameof(LibraryCount));
        Raise(nameof(FavoriteCount));
        Raise(nameof(RecentCount));
        Raise(nameof(VideoFolder));
        Changed?.Invoke();
    }

    private void Assign<T>(ref T field, T value, [CallerMemberName] string? name = null) =>
        Set(ref field, value, name);

    private bool Set<T>(ref T field, T value, [CallerMemberName] string? name = null)
    {
        if (EqualityComparer<T>.Default.Equals(field, value))
        {
            return false;
        }

        field = value;
        Raise(name!);
        return true;
    }

    private void Raise(string name) => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));

    [DllImport("shlwapi.dll", CharSet = CharSet.Unicode)]
    private static extern int StrCmpLogicalW(string left, string right);
}
