using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Globalization;
using System.Net.Sockets;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Windows.Storage.Pickers;

namespace YouTubeDLViewer;

public sealed partial class LibrarySession : INotifyPropertyChanged
{
    private readonly AppSettings _settings;
    private readonly DispatcherQueue _queue;
    private readonly InlinePlayer _player;
    private readonly List<(string Path, WatchProgress Progress)> _pendingSamples = [];
    private readonly Dictionary<string, WatchProgress> _lastNoted = new(StringComparer.OrdinalIgnoreCase);
    private readonly object _watchSaveLock = new();
    private readonly object _snapshotGate = new();
    private (LibraryStore Store, string DatabasePath, string Path, WatchProgress Progress)? _queuedWatch;
    private Task? _watchSaveTask;
    private LibraryStore? _store;
    private ScanSession? _scanSession;
    private int _scanGeneration;
    private CancellationTokenSource? _groupCancel;
    private string? _appDataRoot;
    private bool _appDataIsDefault = true;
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
    private bool _groupingRunning;
    private bool _groupingQuiet;
    private int _groupGeneration;
    private string? _groupingNote;
    private BackgroundRetryList _groupingRetries = new();
    private DispatcherTimer? _groupingRetryTimer;
    private StartupSnapshot? _snapshot;
    private string? _databasePath;
    private bool _indexUnavailable;
    private readonly List<CommentArchiveEntry> _archived = [];
    private CommentArchiveEntry? _archivedComment;
    private SortColumn _sort = SortColumn.Date;
    private bool _sortDescending = true;
    private bool _openVisible = true;

    public LibrarySession(DispatcherQueue queue)
    {
        _queue = queue;
        _settings = AppSettings.Load();
        _player = new InlinePlayer(queue);
        _player.Sampled += OnSampled;
        _player.Changed += () =>
        {
            ThumbnailImages.SetPaused(_player.IsActive);
            Raise(nameof(PlayerActive));
            Raise(nameof(PlayingFromShare));
            Raise(nameof(PlaybackError));
            Raise(nameof(PlayerPaused));
            Raise(nameof(StatusLine));
            Changed?.Invoke();
        };
        IncludeSubfolders = _settings.IncludeSubfolders;
        _isGrid = _settings.Layout == "grid";
        _watchFilter = Enum.TryParse<WatchFilter>(_settings.WatchFilter, out var filter) ? filter : WatchFilter.All;
        _searchScope = Enum.TryParse<SearchScope>(_settings.SearchScope, out var scope) ? scope : SearchScope.All;
        _recentOnly = _settings.RecentOnly;
        _favoritesOnly = _recentOnly ? false : _settings.FavoritesOnly;
        PlayerHeight = _settings.PlayerHeight is >= 180 and <= 2000 ? _settings.PlayerHeight : 360;
        ApiKeyIsSet = SecretStore.ApiKey() != null;
    }

    public ObservableCollection<VideoItem> Rows { get; } = [];
    public ObservableCollection<VideoCollection> Collections { get; } = [];
    public List<long> Selection { get; } = [];
    public List<AppDataCatalog.Entry> CatalogChoices { get; } = [];

    public InlinePlayer Player => _player;
    public bool IncludeSubfolders { get; set; }
    public double PlayerHeight { get; set; }
    public string? PendingVideoFolder { get; private set; }
    public string? PendingAppData { get; private set; }
    public bool PendingUseDefault { get; private set; } = true;
    public AppDataCatalog.Entry? ChosenCatalog { get; set; }

    public bool OpenVisible
    {
        get => _openVisible;
        private set => Assign(ref _openVisible, value);
    }

    public bool HasLibrary => _store != null || _indexUnavailable || _snapshot != null;

    /// <summary>The shared index is open, so grouping and a rescan can write.</summary>
    public bool CanUseIndex => _store != null;

    public IReadOnlyList<CommentArchiveEntry> ArchivedComments => _archived;

    public CommentArchiveEntry? ArchivedComment => _archivedComment;

    public IReadOnlyList<SavedComment> DetailComments { get; private set; } = [];

    public bool DetailCommentsFetched { get; private set; }

    public double PipWidth => _settings.PipWidth >= 320 ? _settings.PipWidth : 480;

    private const string IndexUnavailableBanner =
        "The shared index isn't available. Showing the library from the last time it opened. Changes from this session are not saved.";

    private bool Searching => _searchText.Trim().Length > 0;
    public bool FolderMissing
    {
        get => _folderMissing;
        private set => Assign(ref _folderMissing, value);
    }

    public string? VideoFolder => _videoFolder;
    public string FolderTitle => string.IsNullOrEmpty(_videoFolder) ? "YouTube DL Viewer" : Path.GetFileName(_videoFolder.TrimEnd('\\', '/'));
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
    public bool GroupingRunning
    {
        get => _groupingRunning;
        private set => Assign(ref _groupingRunning, value);
    }

    public string? GroupingNote
    {
        get => _groupingNote;
        private set => Assign(ref _groupingNote, value);
    }

    public bool ApiKeyIsSet { get; private set; }
    public bool ApiKeyFromEnvironment => SecretStore.ApiKeyIsEnvironment;
    public string AppDataDisplay => _appDataIsDefault ? AppDataStore.DefaultRoot() : _appDataRoot ?? AppDataStore.DefaultRoot();
    public bool AppDataIsDefault => _appDataIsDefault;
    public bool PlayerActive => _player.IsActive;
    public bool PlayingFromShare => _player.FromShare;
    public string? PlaybackError => _player.PlaybackError;
    public bool PlayerPaused => _player.IsPaused;
    public string SortLabel => _sort + (_sortDescending ? " ↓" : " ↑");
    public bool ThumbnailsPaused => _player.IsActive;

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
                return "No archive chosen";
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
            if (_player.IsActive)
            {
                if (_player.PlaybackError is string playbackError)
                {
                    return playbackError;
                }

                if (_player.FromShare)
                {
                    return _player.IsPaused ? "Paused from the share" : "Playing from the share";
                }

                return _player.IsPaused ? "Paused" : "Playing";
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

            return _store == null && _snapshot == null ? "Choose a folder to begin" : "Not scanned yet";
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
        _groupingRetries = BackgroundRetryList.Load(BackgroundRetryList.DefaultPath);
        if (string.IsNullOrEmpty(_settings.DatabaseName) || string.IsNullOrEmpty(_settings.StoredRoot))
        {
            PrepareOpen(null);
            return;
        }

        var root = string.IsNullOrEmpty(_settings.AppDataRoot) ? AppDataStore.DefaultRoot() : _settings.AppDataRoot;
        var database = Path.Combine(root, AppDataStore.LibrariesName, _settings.DatabaseName);
        _databasePath = database;
        var snapshot = StartupCache.Load(database);
        if (snapshot != null)
        {
            _appDataRoot = root;
            _appDataIsDefault = string.IsNullOrEmpty(_settings.AppDataRoot);
            _databaseName = _settings.DatabaseName;
            _storedRoot = _settings.StoredRoot;
            _videoFolder = _settings.VideoFolder;
            _folderMissing = string.IsNullOrEmpty(_videoFolder) || !Directory.Exists(_videoFolder);
            OpenVisible = false;
            ApplyStartupSnapshot(snapshot);
            Announce();
            _queue.TryEnqueue(DispatcherQueuePriority.Low, () => OpenIndex(
                database,
                root,
                string.IsNullOrEmpty(_settings.AppDataRoot),
                _settings.DatabaseName,
                _settings.StoredRoot,
                _settings.VideoFolder,
                persistSettings: false));
            return;
        }

        OpenIndex(
            database,
            root,
            string.IsNullOrEmpty(_settings.AppDataRoot),
            _settings.DatabaseName,
            _settings.StoredRoot,
            _settings.VideoFolder,
            persistSettings: false);
    }

    public void PrepareOpen(string? videoFolder)
    {
        PendingVideoFolder = videoFolder;
        PendingUseDefault = string.IsNullOrEmpty(_settings.AppDataRoot);
        PendingAppData = _settings.AppDataRoot;
        ChosenCatalog = null;
        CatalogChoices.Clear();
        OpenError = null;
        RefreshCatalogChoices();
        OpenVisible = true;
        Announce();
    }

    public void SetPendingDefault(bool useDefault)
    {
        PendingUseDefault = useDefault;
        RefreshCatalogChoices();
        Announce();
    }

    public void SetPendingAppData(string path)
    {
        PendingAppData = path;
        PendingUseDefault = false;
        RefreshCatalogChoices();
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
        RefreshCatalogChoices();
        Announce();
    }

    public async Task PickAppData(IntPtr window)
    {
        var folder = await PickFolder(window);
        if (folder == null)
        {
            return;
        }

        SetPendingAppData(folder);
    }

    public void ConfirmOpen()
    {
        if (string.IsNullOrWhiteSpace(PendingVideoFolder))
        {
            OpenError = "Choose the video folder first.";
            return;
        }

        var video = LibraryPath.Normalize(PendingVideoFolder);
        var useDefault = PendingUseDefault || string.IsNullOrWhiteSpace(PendingAppData);
        var root = useDefault ? AppDataStore.DefaultRoot() : LibraryPath.Normalize(PendingAppData!);
        if (IsInside(root, video))
        {
            OpenError = "Choose a folder that is not inside the video archive.";
            return;
        }

        try
        {
            EnsureAppData(root, useDefault);
        }
        catch (Exception ex)
        {
            OpenError = ex.Message;
            return;
        }

        var catalog = ReadCatalog(root);
        var folderName = LibraryPath.FolderName(video);
        var matches = catalog == null ? [] : AppDataStore.Archives(folderName, catalog).ToList();
        AppDataCatalog.Entry? entry = ChosenCatalog;
        var createEntry = false;
        if (entry == null)
        {
            if (matches.Count > 1)
            {
                CatalogChoices.Clear();
                CatalogChoices.AddRange(matches);
                OpenError = "More than one archive uses this folder name. Choose which index to open.";
                Announce();
                return;
            }

            if (matches.Count == 1)
            {
                entry = matches[0];
            }
            else
            {
                createEntry = true;
            }
        }

        string databasePath;
        string storedRoot;
        if (createEntry)
        {
            databasePath = AppDataStore.DatabasePath(video, root, createRoot: useDefault);
            storedRoot = video;
            AppDataStore.Record(video, root, createRoot: useDefault, playbackURL: null, updatePlaybackURL: true);
        }
        else
        {
            databasePath = Path.Combine(root, AppDataStore.LibrariesName, entry!.Database);
            storedRoot = entry.ArchivePath;
        }

        SwitchStore(databasePath, root, useDefault, Path.GetFileName(databasePath), storedRoot, video);
    }

    public void ShowFavorites(bool on)
    {
        DismissArchivedComments();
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
        DismissArchivedComments();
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
        DismissArchivedComments();
        _collectionTag = tag;
        if (tag != null)
        {
            _favoritesOnly = false;
            _recentOnly = false;
        }

        PersistBrowsing();
        Reload();
        Raise(nameof(CollectionName));
    }

    public void ShowEntireLibrary()
    {
        DismissArchivedComments();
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
        Raise(nameof(SortLabel));
        Changed?.Invoke();
    }

    public void Rescan()
    {
        if (_store == null || string.IsNullOrEmpty(_videoFolder) || _isScanning)
        {
            return;
        }

        if (!Directory.Exists(_videoFolder))
        {
            FolderMissing = true;
            ErrorMessage = "The archive folder isn't available.";
            return;
        }

        _scanGeneration++;
        var generation = _scanGeneration;
        _scanSession?.Cancel();
        var session = new ScanSession();
        _scanSession = session;
        IsScanning = true;
        _scanProgress = ScanProgress.Empty;
        Announce();
        var started = DateTime.UtcNow;
        var folder = _videoFolder;
        var stored = _storedRoot;
        var include = IncludeSubfolders;
        var store = _store;
        _ = Task.Run(() =>
        {
            try
            {
                var summary = LibraryScanner.Scan(
                    folder,
                    include,
                    store,
                    session,
                    stored,
                    progress => _queue.TryEnqueue(() =>
                    {
                        if (generation != _scanGeneration)
                        {
                            return;
                        }

                        _scanProgress = progress;
                        Raise(nameof(StatusLine));
                        if (progress.WroteRows)
                        {
                            Reload();
                        }
                    }));
                _queue.TryEnqueue(() => FinishScan(generation, summary, started));
            }
            catch (Exception ex)
            {
                _queue.TryEnqueue(() =>
                {
                    if (generation == _scanGeneration)
                    {
                        IsScanning = false;
                        ErrorMessage = ex.Message;
                        Announce();
                    }
                });
            }
        });
    }

    public void StopScan()
    {
        _scanSession?.Cancel();
        _scanGeneration++;
    }

    public void SelectOnly(long id)
    {
        DismissArchivedComments();
        Selection.Clear();
        Selection.Add(id);
        LoadDetail();
        MarkSelection();
        Changed?.Invoke();
    }

    public void ToggleSelected(long id)
    {
        DismissArchivedComments();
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
        DismissArchivedComments();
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
        DismissArchivedComments();
        Selection.Clear();
        Selection.AddRange(ids);
        LoadDetail();
        MarkSelection();
        Changed?.Invoke();
    }

    public async Task PlayAsync(IReadOnlyList<long> ids, bool fromStart)
    {
        ErrorMessage = null;
        var item = Rows.FirstOrDefault(row => ids.Contains(row.Id));
        if (item == null || _storedRoot == null)
        {
            return;
        }

        var resume = fromStart ? 0 : item.ResumePosition;
        var local = _videoFolder == null
            ? null
            : LibraryPath.LocalPath(item.IndexedPath, _storedRoot, _videoFolder);
        if (local != null && File.Exists(local))
        {
            try
            {
                _player.PlayFile(item.IndexedPath, local, resume);
                NoteViewed(item.Id);
            }
            catch (Exception)
            {
                ErrorMessage = "Couldn't play that video.";
            }

            return;
        }

        var relative = LibraryPath.RelativePath(item.IndexedPath, _storedRoot);
        var catalogUrl = CurrentPlaybackUrl();
        var root = catalogUrl == null ? null : NetworkPlayback.PlaybackRoot(null, catalogUrl);
        if (relative == null || root == null || NetworkPlayback.PlaybackUrl(root, relative) is not string mrl)
        {
            ErrorMessage = "That video isn't on this PC, and this library has no share address.";
            return;
        }

        var resolved = await ResolveShare(mrl);
        var (user, password) = CredentialsForOpenArchive();
        var failure = string.IsNullOrEmpty(user) && string.IsNullOrEmpty(password)
            ? "Add the share username and password in Settings."
            : "The video could not be played from the share.";
        var options = new List<string>();
        if (user != null && password != null)
        {
            options.AddRange(NetworkPlayback.CredentialOptions(user, password));
        }

        try
        {
            _player.PlayShare(item.IndexedPath, resolved, options, resume, failure);
            NoteViewed(item.Id);
        }
        catch (Exception)
        {
            ErrorMessage = failure;
        }
    }

    public void OpenExternal(IReadOnlyList<long> ids)
    {
        foreach (var path in LocalPaths(ids))
        {
            ShellActions.OpenExternalPlayer(path);
        }

        NoteViewed(ids);
    }

    public void OpenDefault(IReadOnlyList<long> ids)
    {
        foreach (var path in LocalPaths(ids))
        {
            ShellActions.OpenDefault(path);
        }

        NoteViewed(ids);
    }

    public void OpenWith(IntPtr window, IReadOnlyList<long> ids)
    {
        var path = LocalPaths(ids).FirstOrDefault();
        if (path == null)
        {
            ErrorMessage = "That file isn't on this PC.";
            return;
        }

        ShellActions.OpenWith(window, path);
        NoteViewed(ids);
    }

    public void Reveal(IReadOnlyList<long> ids)
    {
        var path = LocalPaths(ids).FirstOrDefault();
        if (path == null)
        {
            ErrorMessage = "That file isn't on this PC.";
            return;
        }

        ShellActions.Reveal(path);
    }

    public void OpenSource(IReadOnlyList<long> ids)
    {
        var url = Rows.FirstOrDefault(row => ids.Contains(row.Id))?.WebpageUrl;
        if (!string.IsNullOrWhiteSpace(url))
        {
            ShellActions.OpenLink(url);
        }
    }

    public void CopyLink(IReadOnlyList<long> ids)
    {
        var url = Rows.FirstOrDefault(row => ids.Contains(row.Id))?.WebpageUrl;
        if (!string.IsNullOrWhiteSpace(url))
        {
            ShellActions.CopyText(url);
        }
    }

    public void CopyPaths(IReadOnlyList<long> ids)
    {
        var paths = LocalPaths(ids);
        if (paths.Count > 0)
        {
            ShellActions.CopyText(string.Join(Environment.NewLine, paths));
        }
    }

    public void Mark(IReadOnlyList<long> ids, bool watched)
    {
        if (_store == null)
        {
            return;
        }

        var progress = watched ? WatchRules.MarkWatched() : WatchRules.MarkUnwatched();
        foreach (var id in ids)
        {
            _store.SetWatch(id, progress);
            var item = Rows.FirstOrDefault(row => row.Id == id);
            if (item != null)
            {
                _lastNoted[LibraryPath.Normalize(item.IndexedPath)] = progress;
            }
        }

        CaptureSnapshot();
        Reload();
        LoadDetail();
    }

    public void SetFavorite(IReadOnlyList<long> ids, bool favorite)
    {
        if (_store == null)
        {
            return;
        }

        foreach (var id in ids)
        {
            _store.SetFavorite(id, favorite);
        }

        CaptureSnapshot();
        Reload();
        LoadDetail();
    }

    public void SaveApiKey(string key)
    {
        SecretStore.SaveApiKey(key);
        ApiKeyIsSet = SecretStore.ApiKey() != null;
        Raise(nameof(ApiKeyIsSet));
        ScheduleGroupingRetry();
    }

    public void RemoveApiKey()
    {
        SecretStore.RemoveApiKey();
        ApiKeyIsSet = SecretStore.ApiKey() != null;
        _groupingRetryTimer?.Stop();
        _groupingRetryTimer = null;
        Raise(nameof(ApiKeyIsSet));
    }

    public void SaveShare(string username, string? password)
    {
        if (_storedRoot == null)
        {
            ErrorMessage = "Open a library before saving a share login.";
            return;
        }

        var user = username.Trim();
        if (user.Length == 0)
        {
            return;
        }

        SecretStore.SaveSmbPassword(user, password);
        _settings.SmbUser = user;
        _settings.SmbArchive = _storedRoot;
        _settings.Save();
    }

    public void ClearShare()
    {
        SecretStore.ClearSmb(_settings.SmbUser);
        _settings.SmbUser = null;
        _settings.SmbArchive = null;
        _settings.Save();
    }

    public string SmbUser =>
        _storedRoot != null && string.Equals(_settings.SmbArchive, _storedRoot, StringComparison.OrdinalIgnoreCase)
            ? _settings.SmbUser ?? ""
            : "";

    public void SaveIncludeSubfolders()
    {
        _settings.IncludeSubfolders = IncludeSubfolders;
        _settings.Save();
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

    public async Task SwitchAppDataAsync(string? folder, bool useDefault)
    {
        if (_player.IsActive)
        {
            _player.Stop();
        }

        var destination = useDefault ? AppDataStore.DefaultRoot() : LibraryPath.Normalize(folder ?? "");
        if (!useDefault && _videoFolder != null && IsInside(destination, LibraryPath.Normalize(_videoFolder)))
        {
            ErrorMessage = "Choose a folder that is not inside the video archive.";
            return;
        }

        var source = _appDataRoot ?? AppDataStore.DefaultRoot();
        if (!useDefault && string.Equals(source, destination, StringComparison.OrdinalIgnoreCase))
        {
            return;
        }

        try
        {
            if (!useDefault)
            {
                if (!Directory.Exists(destination))
                {
                    throw new StoreError(AppDataStore.UnavailableMessage);
                }

                FinishWatchPersist();
                _store?.Close();
                _store = null;
                var copy = AppDataStore.CopyMissingLibraries(source, destination);
                _statusBanner = copy.Copied > 0
                    ? $"App data folder updated. Copied {copy.Copied} indexes that folder did not already have."
                    : "App data folder updated. An index already there was left as it is.";
            }
            else
            {
                FinishWatchPersist();
                _store?.Close();
                _store = null;
                _statusBanner = "Using the index stored on this PC. Progress saved only in the other folder stays there.";
            }
        }
        catch (Exception ex)
        {
            ErrorMessage = "Couldn't copy the index to that folder. " + ex.Message;
            ReopenCurrent();
            return;
        }

        _settings.AppDataRoot = useDefault ? null : destination;
        _settings.Save();
        if (_videoFolder != null)
        {
            PendingVideoFolder = _videoFolder;
            PendingUseDefault = useDefault;
            PendingAppData = useDefault ? null : destination;
            ConfirmOpen();
        }
    }

    public void RevealAppData() => ShellActions.Reveal(AppDataDisplay);

    public async Task ChangeAppDataAsync(IntPtr window)
    {
        var folder = await PickFolder(window);
        if (folder == null)
        {
            return;
        }

        await SwitchAppDataAsync(folder, false);
    }

    public Task UseLocalAppDataAsync() => SwitchAppDataAsync(null, true);

    public void GroupNow()
    {
        if (_store == null || SecretStore.ApiKey() == null)
        {
            ErrorMessage = "Save an xAI API key in Settings before grouping. Quit grouping on the Mac and the phone first.";
            return;
        }

        if (_groupingRunning || _isScanning)
        {
            return;
        }

        StartGrouping(announce: true, only: null);
    }

    public void StopGrouping()
    {
        _groupCancel?.Cancel();
        Interlocked.Increment(ref _groupGeneration);
        _groupingQuiet = false;
        _groupingRetryTimer?.Stop();
        _groupingRetryTimer = null;
        GroupingRunning = false;
        GroupingNote = "Grouping stopped. Subjects already saved stay in the index.";
    }

    public void Shutdown()
    {
        _scanSession?.Cancel();
        _groupCancel?.Cancel();
        _groupingRetryTimer?.Stop();
        _player.Stop();
        FlushSamples();
        FinishWatchPersist();
        lock (_snapshotGate)
        {
            if (_snapshot != null && _databasePath != null && _store != null)
            {
                StartupCache.Save(_snapshot, _databasePath);
            }
        }

        _store?.Close();
        _store = null;
        _player.Dispose();
        SavePlayerHeight();
    }

    public string EmptyTitle
    {
        get
        {
            if (!HasLibrary)
            {
                return "Choose your archive";
            }

            if (_isScanning)
            {
                return "Scanning archive";
            }

            if (_searchText.Trim().Length > 0)
            {
                return "No matches";
            }

            if (_recentOnly && _collectionTag == null && _watchFilter == WatchFilter.All)
            {
                return "No recent videos";
            }

            if (_favoritesOnly && _collectionTag == null && _watchFilter == WatchFilter.All)
            {
                return "No favorites";
            }

            if (_collectionTag != null || _watchFilter != WatchFilter.All || _favoritesOnly || _recentOnly)
            {
                return CollectionName ?? "Nothing matches";
            }

            return "No videos found";
        }
    }

    public string EmptyDetail
    {
        get
        {
            if (!HasLibrary)
            {
                return "Pick the folder where youtube-dl or yt-dlp saved the videos, then confirm where the shared index lives.";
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
                return "This folder doesn't have any video files yet. Rescan reads the folder. It does not run on its own.";
            }

            return $"{DisplayFormat.Decimal(_libraryCount)} videos are indexed.";
        }
    }

    public bool ShowRows => Rows.Count > 0;

    private void FinishScan(int generation, ScanSummary summary, DateTime started)
    {
        if (generation != _scanGeneration)
        {
            return;
        }

        IsScanning = false;
        _scanProgress = null;
        var elapsed = DisplayFormat.Elapsed((DateTime.UtcNow - started).TotalSeconds);
        _statusBanner = summary.Cancelled
            ? $"Scan stopped · {DisplayFormat.Decimal(summary.Updated)} updated"
            : summary.IoErrors > 0
                ? $"Scan finished in {elapsed} with errors · {DisplayFormat.Decimal(summary.Updated)} updated. Missing files were left in the index."
                : $"Scan finished in {elapsed} · {DisplayFormat.Decimal(summary.Updated)} updated · {DisplayFormat.Decimal(summary.Removed)} removed";
        Reload();
        RefreshCollections();
        CaptureSnapshot();
        LoadDetail();
        FlushSamples();
        ScheduleGroupingRetry();
        Announce();
    }

    private void Reload()
    {
        if (SnapshotIsCurrent())
        {
            ApplyStartupSnapshot(_snapshot!);
            MarkSelection();
            Announce();
            return;
        }

        if (_store == null)
        {
            if (_indexUnavailable && _snapshot != null && _snapshot.DisplayedRows(_watchFilter, _favoritesOnly, _recentOnly, Searching, _collectionTag) != null)
            {
                ApplyStartupSnapshot(_snapshot);
                MarkSelection();
                Announce();
                return;
            }

            Rows.Clear();
            Announce();
            return;
        }

        try
        {
            var listed = _store.List(_searchText, _searchScope, _watchFilter, _collectionTag, _favoritesOnly, _recentOnly);
            _libraryCount = _store.Count();
            _favoriteCount = _store.FavoriteCount();
            _recentCount = _store.RecentCount();
            var info = _store.ScanInfo();
            _lastScan = info.FinishedAt;
            ReplaceRows(listed);
        }
        catch (Exception ex)
        {
            ErrorMessage = ex.Message;
        }

        MarkSelection();
        Announce();
    }

    private void MarkSelection()
    {
        var chosen = Selection.ToHashSet();
        foreach (var row in Rows)
        {
            row.SetSelected(chosen.Contains(row.Id));
        }
    }

    private bool ApplySort()
    {
        if (_recentOnly)
        {
            return Reorder(Rows.OrderByDescending(row => row.ViewedAt).ThenBy(row => row.Id).ToList());
        }

        var sorted = _sort switch
        {
            SortColumn.Title => Order(Rows, row => row.Title, text: true),
            SortColumn.Channel => Order(Rows, row => row.Channel, text: true),
            SortColumn.Duration => Order(Rows, row => row.DurationSort, text: false),
            SortColumn.Size => Order(Rows, row => row.SizeSort, text: false),
            SortColumn.Progress => Order(Rows, row => row.ProgressSort, text: false),
            _ => Order(Rows, row => row.DateSort, text: false),
        };
        return Reorder(sorted.ToList());
    }

    /// <summary>Same objects, new order. Clearing the list would drop the selection and rebuild the window.</summary>
    private bool Reorder(List<VideoItem> sorted)
    {
        if (sorted.Count == Rows.Count)
        {
            var same = true;
            for (var i = 0; i < sorted.Count; i++)
            {
                if (!ReferenceEquals(Rows[i], sorted[i]))
                {
                    same = false;
                    break;
                }
            }

            if (same)
            {
                return false;
            }
        }

        var changed = false;
        HoldRows(() =>
        {
            var sameItems = sorted.Count == Rows.Count && sorted.All(Rows.Contains);
            if (!sameItems)
            {
                Rows.Clear();
                foreach (var row in sorted)
                {
                    Rows.Add(row);
                }

                changed = true;
                return;
            }

            for (var target = 0; target < sorted.Count; target++)
            {
                if (ReferenceEquals(Rows[target], sorted[target]))
                {
                    continue;
                }

                var current = Rows.IndexOf(sorted[target]);
                if (current >= 0)
                {
                    Rows.Move(current, target);
                    changed = true;
                }
            }
        });
        return changed;
    }

    private IEnumerable<VideoItem> Order<T>(IEnumerable<VideoItem> rows, Func<VideoItem, T> key, bool text)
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

    private void RefreshCollections()
    {
        Collections.Clear();
        if (_store == null)
        {
            return;
        }

        try
        {
            _store.RefreshLocalTags();
            foreach (var collection in _store.SubjectCollections())
            {
                Collections.Add(collection);
            }

            if (_collectionTag != null && Collections.All(item => item.Tag != _collectionTag))
            {
                _collectionTag = null;
                Reload();
            }
        }
        catch (Exception ex)
        {
            ErrorMessage = ex.Message;
        }

        Raise(nameof(CollectionName));
    }

    private void LoadDetail()
    {
        if (_store == null || Selection.Count != 1)
        {
            _detail = null;
            if (_archivedComment == null)
            {
                DetailComments = [];
                DetailCommentsFetched = false;
            }

            Raise(nameof(Detail));
            Changed?.Invoke();
            return;
        }

        try
        {
            _detail = _store.Detail(Selection[0]);
            LoadComments(_detail?.VideoId);
        }
        catch (Exception ex)
        {
            ErrorMessage = ex.Message;
            _detail = null;
            DetailComments = [];
            DetailCommentsFetched = false;
        }

        Raise(nameof(Detail));
        Changed?.Invoke();
    }

    private void NoteViewed(long id) => NoteViewed([id]);

    private void NoteViewed(IReadOnlyList<long> ids)
    {
        if (_store == null || ids.Count == 0)
        {
            return;
        }

        var now = DateTime.UtcNow;
        for (var i = 0; i < ids.Count; i++)
        {
            _store.RecordView(ids[i], now.AddSeconds(-i));
        }

        _recentCount = _store.RecentCount();
        CaptureSnapshot();
        if (_recentOnly)
        {
            Reload();
        }
        else
        {
            Raise(nameof(RecentCount));
            Raise(nameof(Subtitle));
        }
    }

    private void OnSampled(string path, WatchProgress progress)
    {
        if (_store == null)
        {
            return;
        }

        if (_isScanning)
        {
            _pendingSamples.Add((path, progress));
            return;
        }

        ApplySample(path, progress);
    }

    private void FlushSamples()
    {
        foreach (var sample in _pendingSamples.ToArray())
        {
            ApplySample(sample.Path, sample.Progress);
        }

        _pendingSamples.Clear();
    }

    private void ApplySample(string path, WatchProgress progress)
    {
        if (_store == null || _databasePath == null)
        {
            return;
        }

        var normalized = LibraryPath.Normalize(path);
        if (_lastNoted.TryGetValue(normalized, out var previous)
            && previous.Status == progress.Status
            && Math.Abs(previous.Position - progress.Position) < 5)
        {
            return;
        }

        _lastNoted[normalized] = progress;
        QueueWatchPersist(_store, _databasePath, normalized, progress);
        var item = Rows.FirstOrDefault(row => string.Equals(LibraryPath.Normalize(row.IndexedPath), normalized, StringComparison.OrdinalIgnoreCase));
        if (item == null)
        {
            return;
        }

        var statusChanged = item.WatchStatus != progress.Status;
        if (_detail?.Id == item.Id)
        {
            _detail.WatchStatus = progress.Status;
            _detail.WatchPosition = progress.Position;
        }

        if (!Matches(progress.Status))
        {
            Rows.Remove(item);
            if (Selection.Contains(item.Id))
            {
                Selection.Remove(item.Id);
            }

            LoadDetail();
            return;
        }

        item.ApplyWatch(progress.Status, progress.Position, item.IsFavorite);
        var reordered = ApplySort();
        if (statusChanged || reordered)
        {
            Changed?.Invoke();
            return;
        }

        ProgressNoted?.Invoke();
    }

    /// <summary>
    /// The shared index and the startup list live on the network. Writing them from the clock
    /// would stop the window whenever the share is busy with playback.
    /// </summary>
    private void QueueWatchPersist(LibraryStore store, string databasePath, string path, WatchProgress progress)
    {
        lock (_watchSaveLock)
        {
            _queuedWatch = (store, databasePath, path, progress);
            if (_watchSaveTask is { IsCompleted: false })
            {
                return;
            }

            _watchSaveTask = Task.Run(DrainWatchPersist);
        }
    }

    private void DrainWatchPersist()
    {
        while (true)
        {
            (LibraryStore Store, string DatabasePath, string Path, WatchProgress Progress) job;
            lock (_watchSaveLock)
            {
                if (_queuedWatch == null)
                {
                    return;
                }

                job = _queuedWatch.Value;
                _queuedWatch = null;
            }

            try
            {
                if (job.Store.SetWatch(job.Path, job.Progress))
                {
                    PatchStartupWatch(job.DatabasePath, job.Path, job.Progress);
                }
            }
            catch (Exception)
            {
            }
        }
    }

    private void FinishWatchPersist()
    {
        Task? running;
        lock (_watchSaveLock)
        {
            running = _watchSaveTask;
        }

        try
        {
            running?.Wait();
        }
        catch (Exception)
        {
        }

        (LibraryStore Store, string DatabasePath, string Path, WatchProgress Progress)? leftover;
        lock (_watchSaveLock)
        {
            leftover = _queuedWatch;
            _queuedWatch = null;
        }

        if (leftover is not { } job)
        {
            return;
        }

        try
        {
            if (job.Store.SetWatch(job.Path, job.Progress))
            {
                PatchStartupWatch(job.DatabasePath, job.Path, job.Progress);
            }
        }
        catch (Exception)
        {
        }
    }

    private bool Matches(WatchStatus status) => _watchFilter switch
    {
        WatchFilter.Unfinished => status != WatchStatus.Watched,
        WatchFilter.InProgress => status == WatchStatus.InProgress,
        WatchFilter.Watched => status == WatchStatus.Watched,
        _ => true,
    };

    private void SwitchStore(string databasePath, string root, bool useDefault, string databaseName, string storedRoot, string video)
    {
        _databasePath = databasePath;
        var snapshot = StartupCache.Load(databasePath);
        if (snapshot != null)
        {
            ApplyStartupSnapshot(snapshot);
        }
        else
        {
            _snapshot = null;
        }

        OpenIndex(databasePath, root, useDefault, databaseName, storedRoot, video, persistSettings: true);
    }

    private void ReopenCurrent()
    {
        if (_databaseName == null || _appDataRoot == null || _storedRoot == null || _videoFolder == null)
        {
            return;
        }

        var path = Path.Combine(_appDataRoot, AppDataStore.LibrariesName, _databaseName);
        if (File.Exists(path))
        {
            SwitchStore(path, _appDataRoot, _appDataIsDefault, _databaseName, _storedRoot, _videoFolder);
        }
    }

    private void RefreshCatalogChoices()
    {
        CatalogChoices.Clear();
        ChosenCatalog = null;
        if (string.IsNullOrWhiteSpace(PendingVideoFolder))
        {
            return;
        }

        var root = PendingUseDefault || string.IsNullOrWhiteSpace(PendingAppData)
            ? AppDataStore.DefaultRoot()
            : PendingAppData;
        var catalog = ReadCatalog(root!);
        if (catalog == null)
        {
            return;
        }

        CatalogChoices.AddRange(AppDataStore.Archives(LibraryPath.FolderName(PendingVideoFolder), catalog));
        if (CatalogChoices.Count == 1)
        {
            ChosenCatalog = CatalogChoices[0];
        }
    }

    private static AppDataCatalog? ReadCatalog(string root)
    {
        try
        {
            return AppDataStore.LoadCatalog(root);
        }
        catch (Exception)
        {
            return null;
        }
    }

    private static void EnsureAppData(string root, bool useDefault)
    {
        if (!Directory.Exists(root))
        {
            if (!useDefault)
            {
                throw new StoreError(AppDataStore.UnavailableMessage);
            }

            return;
        }

        var libraries = Path.Combine(root, AppDataStore.LibrariesName);
        if (!IndexDatabase.VolumeIsLocal(root) && !Directory.Exists(libraries))
        {
            throw new StoreError(AppDataStore.UnavailableMessage);
        }
    }

    private string? CurrentPlaybackUrl()
    {
        if (_appDataRoot == null || _databaseName == null)
        {
            return null;
        }

        return ReadCatalog(_appDataRoot)?.Libraries.FirstOrDefault(entry => entry.Database == _databaseName)?.PlaybackURL;
    }

    private (string? User, string? Password) CredentialsForOpenArchive()
    {
        if (_storedRoot == null || !string.Equals(_settings.SmbArchive, _storedRoot, StringComparison.OrdinalIgnoreCase))
        {
            return (null, null);
        }

        var user = _settings.SmbUser?.Trim();
        if (string.IsNullOrEmpty(user))
        {
            return (null, null);
        }

        return (user, SecretStore.SmbPassword(user));
    }

    private static async Task<string> ResolveShare(string url)
    {
        const string prefix = "smb://";
        if (!url.StartsWith(prefix, StringComparison.OrdinalIgnoreCase))
        {
            return url;
        }

        var rest = url[prefix.Length..];
        var slash = rest.IndexOf('/');
        var host = slash < 0 ? rest : rest[..slash];
        if (System.Net.IPAddress.TryParse(host, out var parsed) && parsed.AddressFamily == System.Net.Sockets.AddressFamily.InterNetwork)
        {
            return url;
        }

        try
        {
            using var client = new TcpClient();
            var connect = client.ConnectAsync(host, 445);
            var finished = await Task.WhenAny(connect, Task.Delay(2000));
            if (finished != connect)
            {
                return url;
            }

            await connect;
            if (client.Client.RemoteEndPoint is System.Net.IPEndPoint end
                && end.Address.AddressFamily == AddressFamily.InterNetwork)
            {
                return prefix + end.Address + (slash < 0 ? "" : rest[slash..]);
            }
        }
        catch (Exception)
        {
            return url;
        }

        return url;
    }

    /// <summary>
    /// Thumbnail file on this PC. The index keeps the archive path, which is the Mac path for a shared library.
    /// </summary>
    public string? ThumbnailFile(string? storedPath)
    {
        if (string.IsNullOrWhiteSpace(storedPath))
        {
            return null;
        }

        if (!string.IsNullOrEmpty(_storedRoot) && !string.IsNullOrEmpty(_videoFolder))
        {
            var local = LibraryPath.LocalPath(storedPath, _storedRoot, _videoFolder);
            if (!string.IsNullOrEmpty(local))
            {
                return local;
            }
        }

        return storedPath;
    }

    private List<string> LocalPaths(IReadOnlyList<long> ids)
    {
        var paths = new List<string>();
        if (_videoFolder == null || _storedRoot == null)
        {
            return paths;
        }

        foreach (var item in Rows.Where(row => ids.Contains(row.Id)))
        {
            var local = LibraryPath.LocalPath(item.IndexedPath, _storedRoot, _videoFolder);
            if (local != null && File.Exists(local))
            {
                paths.Add(local);
            }
        }

        return paths;
    }

    private void RunGrouping(LibraryStore store, string key, int generation, bool announce, HashSet<string>? only, CancellationToken cancel)
    {
        var run = new GroupingRun();
        var saved = false;
        if (only != null)
        {
            ForgetGroupedRetries(store, only);
            only = _groupingRetries.DueKeys();
            if (only.Count == 0)
            {
                FinishGrouping(store, run, generation, announce, saved);
                return;
            }
        }

        try
        {
            while (!cancel.IsCancellationRequested && Volatile.Read(ref _groupGeneration) == generation)
            {
                if (run.WaitSeconds > 0 && cancel.WaitHandle.WaitOne(TimeSpan.FromSeconds(run.WaitSeconds)))
                {
                    return;
                }

                if (cancel.IsCancellationRequested || Volatile.Read(ref _groupGeneration) != generation)
                {
                    return;
                }

                var batch = NextSubjectBatch(store, run, only);
                if (batch.Count == 0)
                {
                    break;
                }

                var known = store.KnownSubjectNames(120);
                var busy = false;
                var matched = new List<SubjectAssignment>();
                try
                {
                    var body = SubjectGrouping.RequestBody(batch, known);
                    var text = PostGrouping(key, body, cancel);
                    if (!string.IsNullOrEmpty(text))
                    {
                        var ids = batch.Select(item => item.Id).ToHashSet();
                        matched = SubjectGrouping.Assignments(text).Where(item => ids.Contains(item.Id)).ToList();
                        if (matched.Count > 0)
                        {
                            store.SaveSubjectAssignments(matched, batch);
                            saved = true;
                            foreach (var assignment in matched)
                            {
                                _groupingRetries.Clear(assignment.Id.ToString(CultureInfo.InvariantCulture));
                            }

                            _groupingRetries.Write(BackgroundRetryList.DefaultPath);
                        }
                    }
                }
                catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException or IOException)
                {
                    busy = !cancel.IsCancellationRequested;
                }

                var before = run.Deferred.ToHashSet();
                var step = run.Record(batch.Select(item => item.Id).ToList(), matched.Count, busy);
                var parked = run.Deferred.Where(id => !before.Contains(id)).ToList();
                if (parked.Count > 0)
                {
                    foreach (var id in parked)
                    {
                        _groupingRetries.Park(id.ToString(CultureInfo.InvariantCulture));
                    }

                    _groupingRetries.Write(BackgroundRetryList.DefaultPath);
                }

                if (step == GroupingRun.Step.Advance)
                {
                    _queue.TryEnqueue(RefreshCollections);
                }
            }
        }
        catch (Exception ex)
        {
            if (announce)
            {
                _queue.TryEnqueue(() => ErrorMessage = ex.Message);
            }
        }

        FinishGrouping(store, run, generation, announce, saved);
    }

    private static string? PostGrouping(string key, byte[] body, CancellationToken cancel)
    {
        using var client = new HttpClient { Timeout = TimeSpan.FromMinutes(2) };
        using var request = new HttpRequestMessage(HttpMethod.Post, SubjectGrouping.Endpoint);
        request.Headers.Authorization = new System.Net.Http.Headers.AuthenticationHeaderValue("Bearer", key);
        request.Content = new ByteArrayContent(body);
        request.Content.Headers.ContentType = new System.Net.Http.Headers.MediaTypeHeaderValue("application/json");
        using var response = client.Send(request, cancel);
        var bytes = response.Content.ReadAsByteArrayAsync(cancel).GetAwaiter().GetResult();
        if (!response.IsSuccessStatusCode)
        {
            throw new HttpRequestException("The grouping request was not accepted (" + (int)response.StatusCode + ").");
        }

        return SubjectGrouping.OutputText(bytes);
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

    private static async Task<string?> PickFolder(IntPtr window)
    {
        var picker = new FolderPicker();
        picker.FileTypeFilter.Add("*");
        WinRT.Interop.InitializeWithWindow.Initialize(picker, window);
        var folder = await picker.PickSingleFolderAsync();
        return folder?.Path;
    }

    private static bool IsInside(string folder, string archive)
    {
        var chosen = LibraryPath.Normalize(folder);
        var root = LibraryPath.Normalize(archive);
        return string.Equals(chosen, root, StringComparison.OrdinalIgnoreCase)
            || chosen.StartsWith(root + "\\", StringComparison.OrdinalIgnoreCase)
            || chosen.StartsWith(root + "/", StringComparison.OrdinalIgnoreCase);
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
        Raise(nameof(AppDataDisplay));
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
