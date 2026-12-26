using System.Globalization;

namespace YouTubeDLViewer;

public sealed partial class LibrarySession
{
    public void ShowArchivedComments(string youtubeId)
    {
        var entry = _archived.FirstOrDefault(item => item.Id == youtubeId);
        if (entry == null)
        {
            return;
        }

        _archivedComment = entry;
        Selection.Clear();
        _detail = null;
        LoadComments(entry.Id);
        MarkSelection();
        Raise(nameof(ArchivedComment));
        Changed?.Invoke();
    }

    private void Connect(string url, string token, string? database, string? video, bool persist)
    {
        try
        {
            var catalog = IndexDirectory.Catalog(url, token);
            AppDataCatalog.Entry? entry = null;
            if (!string.IsNullOrEmpty(database))
            {
                entry = catalog.Libraries.FirstOrDefault(item => item.Database == database);
            }

            if (entry == null && !string.IsNullOrEmpty(video))
            {
                var normalized = LibraryPath.Normalize(video);
                entry = catalog.Libraries.FirstOrDefault(item =>
                    string.Equals(LibraryPath.Normalize(item.ArchivePath), normalized, StringComparison.OrdinalIgnoreCase));
                if (entry == null)
                {
                    var matches = AppDataStore.Archives(LibraryPath.FolderName(video), catalog).ToList();
                    if (matches.Count == 1)
                    {
                        entry = matches[0];
                    }
                    else if (matches.Count > 1)
                    {
                        _queue.TryEnqueue(() =>
                        {
                            CatalogChoices.Clear();
                            CatalogChoices.AddRange(matches);
                            OpenError = "More than one archive uses this folder name. Choose which library to open.";
                            OpenVisible = true;
                            Announce();
                        });
                        return;
                    }
                }
            }

            if (entry == null && catalog.Libraries.Count == 1)
            {
                entry = catalog.Libraries[0];
            }

            if (entry == null)
            {
                _queue.TryEnqueue(() =>
                {
                    CatalogChoices.Clear();
                    CatalogChoices.AddRange(catalog.Libraries);
                    OpenVisible = true;
                    OpenError = catalog.Libraries.Count == 0
                        ? "The index server has no library yet. Add one from the Mac."
                        : "This server has more than one library. Choose one.";
                    Announce();
                });
                return;
            }

            var infoClient = new RemoteIndex(url, token, entry.Database);
            IndexLibraryInfo info;
            try
            {
                info = infoClient.Info();
            }
            catch
            {
                infoClient.Dispose();
                throw;
            }

            var key = IndexDirectory.SnapshotKey(url, entry.Database);
            _queue.TryEnqueue(() => Attach(infoClient, info, key, video, persist));
        }
        catch (Exception ex)
        {
            _queue.TryEnqueue(() =>
            {
                _store = null;
                if (!string.IsNullOrEmpty(database))
                {
                    var key = IndexDirectory.SnapshotKey(url, database);
                    var snapshot = StartupCache.Load(key);
                    if (snapshot != null)
                    {
                        _databasePath = key;
                        _databaseName = database;
                        ApplyStartupSnapshot(snapshot);
                        _indexUnavailable = true;
                        OpenVisible = false;
                        _statusBanner = IndexUnavailableBanner;
                        Announce();
                        return;
                    }
                }

                OpenVisible = true;
                OpenError = ex.Message;
                Announce();
            });
        }
    }

    private void Attach(RemoteIndex remote, IndexLibraryInfo info, string snapshotKey, string? video, bool persist)
    {
        if (_player.IsActive)
        {
            _player.Stop();
        }

        FinishWatchPersist();
        _store?.Close();
        _store = remote;
        _indexUnavailable = false;
        _databasePath = snapshotKey;
        _databaseName = info.Database;
        _storedRoot = info.ArchivePath;
        _videoFolder = string.IsNullOrEmpty(video) ? _settings.VideoFolder : video;
        _playbackUrl = info.PlaybackURL;
        ServerKeyConfigured = info.KeyConfigured;
        ApiKeyIsSet = info.KeyConfigured;
        FolderMissing = !string.IsNullOrEmpty(_videoFolder) && !Directory.Exists(_videoFolder);
        if (persist)
        {
            _settings.VideoFolder = _videoFolder;
            _settings.IndexServerURL = PendingServerURL ?? _settings.IndexServerURL;
            _settings.DatabaseName = info.Database;
            _settings.StoredRoot = info.ArchivePath;
            _settings.Save();
            _collectionTag = null;
            Selection.Clear();
        }

        var loaded = StartupCache.Load(snapshotKey);
        if (loaded != null)
        {
            ApplyStartupSnapshot(loaded);
        }

        OpenVisible = false;
        OpenError = null;
        LoadArchivedComments();
        if (SnapshotIsCurrent())
        {
            ApplyStartupSnapshot(_snapshot!);
            ScheduleGroupingRetry();
            Announce();
            if (_libraryCount == 0 && !_isScanning)
            {
                Rescan();
            }

            return;
        }

        Reload();
        RefreshCollections();
        CaptureSnapshot();
        ScheduleGroupingRetry();
        Announce();
        if (_libraryCount == 0 && !_isScanning)
        {
            Rescan();
        }
    }

    private void HoldSnapshot(string root, bool useDefault, string databaseName, string storedRoot, string? video)
    {
        _store = null;
        _indexUnavailable = true;
        _appDataRoot = root;
        _appDataIsDefault = useDefault;
        _databaseName = databaseName;
        _storedRoot = storedRoot;
        _videoFolder = video;
        FolderMissing = string.IsNullOrEmpty(video) || !Directory.Exists(video);
        OpenVisible = false;
        OpenError = null;
        _statusBanner = IndexUnavailableBanner;
        Announce();
    }

    private void DropSnapshot()
    {
        lock (_snapshotGate)
        {
            _snapshot = null;
        }
        _indexUnavailable = false;
        _statusBanner = null;
        Rows.Clear();
        Collections.Clear();
        _libraryCount = 0;
        _favoriteCount = 0;
        _recentCount = 0;
        _lastScan = null;
        _archived.Clear();
        _archivedComment = null;
        DetailComments = [];
        DetailCommentsFetched = false;
    }

    private void ApplyStartupSnapshot(StartupSnapshot snapshot)
    {
        IReadOnlyList<VideoCollection> collections;
        IReadOnlyList<VideoListRow>? listed;
        lock (_snapshotGate)
        {
            _snapshot = snapshot;
            _libraryCount = snapshot.Revision.VideoCount;
            _favoriteCount = snapshot.Revision.FavoriteCount;
            _recentCount = snapshot.Revision.RecentCount;
            _lastScan = snapshot.Scan.FinishedAt;
            collections = snapshot.Collections.ToList();
            listed = snapshot.DisplayedRows(_watchFilter, _favoritesOnly, _recentOnly, Searching, _collectionTag);
        }

        Collections.Clear();
        foreach (var collection in collections)
        {
            Collections.Add(collection);
        }

        if (listed == null)
        {
            return;
        }

        ReplaceRows(listed);
    }

    private void ReplaceRows(IReadOnlyList<VideoListRow> listed)
    {
        var selected = Selection.ToHashSet();
        HoldRows(() =>
        {
            Rows.Clear();
            foreach (var row in listed)
            {
                Rows.Add(new VideoItem(row, ThumbnailFile(row.ThumbnailPath)));
            }

            ApplySort();
        });
        Selection.RemoveAll(id => Rows.All(row => row.Id != id));
        if (Selection.Count == 0)
        {
            foreach (var id in selected)
            {
                if (Rows.Any(row => row.Id == id))
                {
                    Selection.Add(id);
                }
            }
        }
    }

    private bool SnapshotIsCurrent()
    {
        if (_store == null || _databasePath == null)
        {
            return false;
        }

        lock (_snapshotGate)
        {
            if (_snapshot == null
                || _snapshot.DisplayedRows(_watchFilter, _favoritesOnly, _recentOnly, Searching, _collectionTag) == null)
            {
                return false;
            }
        }

        try
        {
            var revision = _store.IndexRevision();
            return _snapshot.Matches(revision, revision.Stamp);
        }
        catch (Exception)
        {
            return false;
        }
    }

    private void CaptureSnapshot()
    {
        if (_store == null || _databasePath == null)
        {
            return;
        }

        try
        {
            var listed = _store.List("", SearchScope.All).ToList();
            var revision = _store.IndexRevision();
            var snapshot = new StartupSnapshot
            {
                Revision = revision,
                DatabaseSize = revision.Stamp,
                Rows = listed,
                Collections = Collections.ToList(),
                Scan = _store.ScanInfo(),
            };
            lock (_snapshotGate)
            {
                _snapshot = snapshot;
                _libraryCount = revision.VideoCount;
                _favoriteCount = revision.FavoriteCount;
                _recentCount = revision.RecentCount;
                _lastScan = snapshot.Scan.FinishedAt;
                StartupCache.Save(snapshot, _databasePath);
            }
        }
        catch (Exception)
        {
        }
    }

    private void PatchStartupWatch(string databasePath, string normalizedPath, WatchProgress progress)
    {
        lock (_snapshotGate)
        {
            if (_snapshot == null || _databasePath == null
                || !string.Equals(_databasePath, databasePath, StringComparison.OrdinalIgnoreCase))
            {
                return;
            }

            var index = _snapshot.Rows.FindIndex(row =>
                string.Equals(LibraryPath.Normalize(row.Path), normalizedPath, StringComparison.OrdinalIgnoreCase));
            if (index < 0)
            {
                return;
            }

            var row = _snapshot.Rows[index];
            _snapshot.Rows[index] = row with { WatchStatus = progress.Status, WatchPosition = progress.Position };
            if (progress.UpdatedAt is DateTime at)
            {
                var revision = _snapshot.Revision;
                _snapshot.Revision = revision with { NewestWatchUpdate = Math.Max(revision.NewestWatchUpdate, UnixSeconds(at)) };
            }

            _snapshot.DatabaseSize = _snapshot.Revision.Stamp;

            StartupCache.Save(_snapshot, databasePath);
        }
    }

    private void LoadArchivedComments()
    {
        _archived.Clear();
        if (_store == null)
        {
            return;
        }

        try
        {
            _archived.AddRange(_store.ArchivedComments());
            if (_archivedComment != null && _archived.All(item => item.Id != _archivedComment.Id))
            {
                _archivedComment = null;
                DetailComments = [];
                DetailCommentsFetched = false;
            }
        }
        catch (Exception ex)
        {
            ErrorMessage = ex.Message;
        }
    }

    private void LoadComments(string? youtubeId)
    {
        var id = youtubeId?.Trim() ?? "";
        if (_store == null || id.Length == 0)
        {
            DetailComments = [];
            DetailCommentsFetched = false;
            return;
        }

        var comments = _store.Comments(id);
        if (comments == null)
        {
            DetailComments = [];
            DetailCommentsFetched = false;
            return;
        }

        DetailComments = comments.Take(30).ToList();
        DetailCommentsFetched = true;
    }

    private void DismissArchivedComments()
    {
        if (_archivedComment == null)
        {
            return;
        }

        _archivedComment = null;
        DetailComments = [];
        DetailCommentsFetched = false;
    }

    private void ScheduleGroupingRetry()
    {
        StartGrouping(announce: false, only: null);
    }

    private void StartGrouping(bool announce, IReadOnlySet<string>? only)
    {
        _ = only;
        if (_store == null || _isScanning || _groupingRunning)
        {
            return;
        }

        _groupCancel?.Cancel();
        var generation = Interlocked.Increment(ref _groupGeneration);
        var cancel = new CancellationTokenSource();
        _groupCancel = cancel;
        if (announce)
        {
            _groupingQuiet = false;
            GroupingRunning = true;
            GroupingNote = "Grouping subjects…";
        }
        else
        {
            _groupingQuiet = true;
        }

        var store = _store;
        _ = Task.Run(() => WatchGrouping(store, generation, announce, cancel.Token));
    }

    private void WatchGrouping(RemoteIndex store, int generation, bool announce, CancellationToken cancel)
    {
        try
        {
            if (announce)
            {
                store.StartGrouping();
            }

            var lastAssigned = -1;
            while (!cancel.IsCancellationRequested && Volatile.Read(ref _groupGeneration) == generation)
            {
                var status = store.GroupingStatus();
                var changed = status.Assigned != lastAssigned;
                lastAssigned = status.Assigned;
                _queue.TryEnqueue(() =>
                {
                    if (Volatile.Read(ref _groupGeneration) != generation)
                    {
                        return;
                    }

                    GroupingRunning = status.Running;
                    ServerKeyConfigured = status.KeyConfigured;
                    ApiKeyIsSet = status.KeyConfigured;
                    if (status.Running)
                    {
                        GroupingNote = "Grouping subjects · " + status.Assigned.ToString(CultureInfo.InvariantCulture)
                            + " of " + status.Total.ToString(CultureInfo.InvariantCulture);
                    }
                    else if (!string.IsNullOrEmpty(status.Note))
                    {
                        GroupingNote = status.Note;
                    }

                    if (changed)
                    {
                        RefreshCollections();
                        CaptureSnapshot();
                        if (_collectionTag != null)
                        {
                            Reload();
                        }
                    }
                });
                if (!status.Running)
                {
                    break;
                }

                if (cancel.WaitHandle.WaitOne(TimeSpan.FromSeconds(1)))
                {
                    return;
                }
            }
        }
        catch (Exception ex)
        {
            _queue.TryEnqueue(() =>
            {
                if (Volatile.Read(ref _groupGeneration) != generation)
                {
                    return;
                }

                GroupingRunning = false;
                GroupingNote = ex.Message;
            });
        }
        finally
        {
            _queue.TryEnqueue(() =>
            {
                if (Volatile.Read(ref _groupGeneration) == generation)
                {
                    GroupingRunning = false;
                    _groupingQuiet = false;
                }
            });
        }
    }

    private static double UnixSeconds(DateTime at)
    {
        var utc = at.Kind switch
        {
            DateTimeKind.Local => at.ToUniversalTime(),
            DateTimeKind.Utc => at,
            _ => DateTime.SpecifyKind(at, DateTimeKind.Utc),
        };
        return (utc - DateTime.UnixEpoch).TotalSeconds;
    }
}
