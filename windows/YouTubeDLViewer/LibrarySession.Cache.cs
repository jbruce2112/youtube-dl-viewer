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

    private void OpenIndex(
        string database,
        string root,
        bool useDefault,
        string databaseName,
        string storedRoot,
        string? video,
        bool persistSettings)
    {
        _databasePath = database;
        if (!File.Exists(database))
        {
            if (_snapshot != null && !StartupCache.DirectoryIsReachable(database))
            {
                HoldSnapshot(root, useDefault, databaseName, storedRoot, video);
                return;
            }

            DropSnapshot();
            PrepareOpen(video);
            OpenError = "The saved index is not in that app data folder.";
            return;
        }

        try
        {
            if (_player.IsActive)
            {
                _player.Stop();
            }

            FinishWatchPersist();
            _store?.Close();
            _store = new LibraryStore(database);
        }
        catch (Exception ex)
        {
            FinishWatchPersist();
            _store?.Close();
            _store = null;
            if (_snapshot != null && !StartupCache.DirectoryIsReachable(database))
            {
                HoldSnapshot(root, useDefault, databaseName, storedRoot, video);
                return;
            }

            DropSnapshot();
            PrepareOpen(video);
            OpenError = ex.Message;
            return;
        }

        _indexUnavailable = false;
        _appDataRoot = root;
        _appDataIsDefault = useDefault;
        _databaseName = databaseName;
        _storedRoot = storedRoot;
        _videoFolder = video;
        ThumbnailImages.LimitConcurrency = !string.IsNullOrEmpty(video) && !IndexDatabase.VolumeIsLocal(video);
        FolderMissing = string.IsNullOrEmpty(video) || !Directory.Exists(video);
        if (persistSettings)
        {
            _settings.VideoFolder = video;
            _settings.AppDataRoot = useDefault ? null : root;
            _settings.DatabaseName = databaseName;
            _settings.StoredRoot = storedRoot;
            _settings.Save();
            _collectionTag = null;
            Selection.Clear();
        }

        OpenVisible = false;
        OpenError = null;
        LoadArchivedComments();
        if (SnapshotIsCurrent())
        {
            ApplyStartupSnapshot(_snapshot!);
            ScheduleGroupingRetry();
            Announce();
            return;
        }

        Reload();
        RefreshCollections();
        CaptureSnapshot();
        ScheduleGroupingRetry();
        Announce();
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
            var size = StartupCache.ByteSize(_databasePath) ?? -1;
            return _snapshot.Matches(_store.IndexRevision(), size);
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
            if (StartupCache.ByteSize(_databasePath) is not long size)
            {
                return;
            }

            var snapshot = new StartupSnapshot
            {
                Revision = revision,
                DatabaseSize = size,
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
        long? size;
        try
        {
            size = StartupCache.ByteSize(databasePath);
        }
        catch (Exception)
        {
            size = null;
        }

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

            if (size is long measured)
            {
                _snapshot.DatabaseSize = measured;
            }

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
        _groupingRetryTimer?.Stop();
        _groupingRetryTimer = null;
        if (_store == null || SecretStore.ApiKey() == null || _groupingRunning || _groupingQuiet || _isScanning)
        {
            return;
        }

        var due = _groupingRetries.DueKeys();
        if (due.Count > 0)
        {
            StartGrouping(announce: false, only: due);
            return;
        }

        var wait = _groupingRetries.WaitSeconds();
        if (wait is not > 0)
        {
            return;
        }

        var timer = new Microsoft.UI.Xaml.DispatcherTimer { Interval = TimeSpan.FromSeconds(wait.Value) };
        timer.Tick += (_, _) =>
        {
            timer.Stop();
            if (ReferenceEquals(_groupingRetryTimer, timer))
            {
                _groupingRetryTimer = null;
            }

            ScheduleGroupingRetry();
        };
        _groupingRetryTimer = timer;
        timer.Start();
    }

    private void StartGrouping(bool announce, IReadOnlySet<string>? only)
    {
        if (_store == null || _isScanning || SecretStore.ApiKey() is not string key)
        {
            return;
        }

        if (_groupingRunning)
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
        var onlyCopy = only == null ? null : new HashSet<string>(only, StringComparer.Ordinal);
        _ = Task.Run(() => RunGrouping(store, key, generation, announce, onlyCopy, cancel.Token));
    }

    private void FinishGrouping(LibraryStore store, GroupingRun run, int generation, bool announce, bool saved)
    {
        if (Volatile.Read(ref _groupGeneration) != generation)
        {
            return;
        }

        SubjectProgress progress;
        try
        {
            progress = store.SubjectProgress();
        }
        catch (Exception)
        {
            progress = new SubjectProgress(0, 0);
        }

        var note = announce
            ? SubjectGrouping.FinishedNote(progress.Assigned, progress.Total, run.Deferred.Count)
            : null;
        _queue.TryEnqueue(() =>
        {
            if (Volatile.Read(ref _groupGeneration) != generation)
            {
                return;
            }

            _groupingQuiet = false;
            GroupingRunning = false;
            if (announce)
            {
                GroupingNote = note;
            }

            if (saved)
            {
                CaptureSnapshot();
            }

            RefreshCollections();
            Reload();
            ScheduleGroupingRetry();
        });
    }

    private void ForgetGroupedRetries(LibraryStore store, IReadOnlySet<string> due)
    {
        var fetchLimit = SubjectGrouping.BatchSize;
        var seen = new HashSet<string>(StringComparer.Ordinal);
        while (true)
        {
            var queue = store.SubjectQueue(fetchLimit);
            foreach (var item in queue)
            {
                seen.Add(item.Id.ToString(CultureInfo.InvariantCulture));
            }

            if (queue.Count < fetchLimit)
            {
                break;
            }

            fetchLimit += SubjectGrouping.BatchSize;
            if (fetchLimit > 4096)
            {
                break;
            }
        }

        var changed = false;
        foreach (var key in due)
        {
            if (seen.Contains(key))
            {
                continue;
            }

            _groupingRetries.Clear(key);
            changed = true;
        }

        if (changed)
        {
            _groupingRetries.Write(BackgroundRetryList.DefaultPath);
        }
    }

    private List<SubjectCandidate> NextSubjectBatch(LibraryStore store, GroupingRun run, IReadOnlySet<string>? only)
    {
        var fetchLimit = SubjectGrouping.BatchSize;
        while (true)
        {
            var queue = store.SubjectQueue(fetchLimit);
            var pending = queue.Where(item =>
            {
                var key = item.Id.ToString(CultureInfo.InvariantCulture);
                if (run.Deferred.Contains(item.Id) || _groupingRetries.IsWaiting(key))
                {
                    return false;
                }

                return only == null || only.Contains(key);
            }).Take(run.Limit).ToList();
            if (pending.Count > 0 || queue.Count < fetchLimit)
            {
                return pending;
            }

            fetchLimit += SubjectGrouping.BatchSize;
            if (fetchLimit > 4096)
            {
                return [];
            }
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
