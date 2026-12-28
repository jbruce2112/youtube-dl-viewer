using System.Globalization;

namespace YouTubeDLViewer;

public sealed partial class LibrarySession
{
    private const string LibraryMissing = "The index server has no library yet. Add the archive folder on the server.";

    /// <summary>The startup file has changes that are not written yet.</summary>
    private bool _snapshotUnsaved;
    private Task _snapshotWrite = Task.CompletedTask;

    public void ShowArchivedComments(string youtubeId)
    {
        if (_archived.FirstOrDefault(item => item.Id == youtubeId) is not { } entry)
        {
            return;
        }

        _archivedComment = entry;
        Selection.Clear();
        _detail = null;
        ShowComments(null);
        MarkSelection();
        Raise(nameof(ArchivedComment));
        Changed?.Invoke();
        var generation = ++_detailGeneration;
        if (_store is { } store)
        {
            Attempt(() => LoadComments(store, entry.Id, generation));
        }
    }

    /// <param name="chosen">Someone just entered this server or folder, so a failure goes back to that form.</param>
    private async Task Connect(string url, string token, string? database, string? video, bool chosen)
    {
        var library = ++_library;
        StopWaitingForServer();
        try
        {
            var catalog = await IndexDirectory.Catalog(url, token);
            if (library != _library)
            {
                return;
            }

            ServerLibraries = catalog.Libraries;
            if (ChooseLibrary(catalog, database, video, out var choices) is not { } entry)
            {
                Connecting = false;
                CatalogChoices.Clear();
                CatalogChoices.AddRange(choices);
                OpenError = choices.Count == 0 ? LibraryMissing : "This server has more than one library. Choose one.";
                PendingServerURL = url;
                PendingToken = token;
                PendingVideoFolder = video;
                OpenVisible = true;
                Announce();
                return;
            }

            var remote = new RemoteIndex(url, token, entry.Database);
            var info = await remote.Info();
            if (library == _library)
            {
                await Attach(remote, info, url, token, video, chosen);
            }
        }
        catch (StoreError ex)
        {
            if (library != _library)
            {
                return;
            }

            Connecting = false;
            if (chosen || _snapshot == null)
            {
                OpenVisible = true;
                OpenError = ex.Message;
                PendingVideoFolder = video;
            }

            if (!chosen)
            {
                WaitForServer(url, token, database, video, FirstWait);
            }

            if (_snapshot != null && !chosen)
            {
                _indexUnavailable = true;
                _statusBanner = IndexUnavailableBanner;
            }

            Announce();
        }
    }

    private static AppDataCatalog.Entry? ChooseLibrary(
        AppDataCatalog catalog,
        string? database,
        string? video,
        out IReadOnlyList<AppDataCatalog.Entry> choices)
    {
        choices = catalog.Libraries;
        if (catalog.Libraries.FirstOrDefault(item => item.Database == database) is { } saved)
        {
            return saved;
        }

        if (!string.IsNullOrEmpty(video))
        {
            var folder = LibraryPath.Normalize(video);
            var same = catalog.Libraries.Where(item =>
                string.Equals(LibraryPath.Normalize(item.ArchivePath), folder, StringComparison.OrdinalIgnoreCase)).ToList();
            var matches = same.Count > 0 ? same : AppDataStore.Archives(LibraryPath.FolderName(video), catalog);
            if (matches.Count > 1)
            {
                choices = matches;
                return null;
            }

            if (matches.Count == 1)
            {
                return matches[0];
            }
        }

        return catalog.Libraries.Count == 1 ? catalog.Libraries[0] : null;
    }

    private async Task Attach(RemoteIndex remote, IndexLibraryInfo info, string url, string token, string? video, bool chosen)
    {
        var library = _library;
        var key = IndexDirectory.SnapshotKey(url, info.Database);
        if (key != _databasePath)
        {
            // Another library. Nothing of the one before it may stay on screen or be saved under the new name.
            _player.Stop();
            FlushSnapshot();
            _snapshot = null;
            _databasePath = key;
            _collectionTag = null;
            _listedRevision = null;
            _archivedComment = null;
            _archived.Clear();
            _unsavedWatch.Clear();
            _soundOnly = [];
            Collections = [];
            // The list reports its old selection while it empties. Those ids can be other videos in this library.
            HoldRows(() => Rows.Show([]));
            Selection.Clear();
        }

        _lastNoted.Clear();
        _scanGeneration++;
        _groupGeneration++;
        _videosRevision = null;
        MissingVideos = null;
        IsScanning = false;
        GroupingRunning = false;
        _store = remote;
        _indexUnavailable = false;
        _statusBanner = null;
        _databaseName = info.Database;
        _storedRoot = info.ArchivePath;
        UseVideoFolder(string.IsNullOrEmpty(video) ? _settings.VideoFolder : video);
        _settings.VideoFolder = _videoFolder;
        _settings.IndexServerURL = url;
        _settings.IndexServerToken = token;
        _settings.DatabaseName = info.Database;
        _settings.StoredRoot = info.ArchivePath;
        _settings.Save();
        PendingServerURL = url;
        PendingToken = "";
        Connecting = false;
        OpenVisible = false;
        OpenError = null;
        if (chosen)
        {
            ErrorMessage = null;
        }

        ThumbnailImages.Reset(remote.Thumbnail);
        Attempt(LoadSoundOnly);
        LoadDetail();
        if (_snapshot == null)
        {
            var saved = await Task.Run(() => StartupCache.Load(key));
            if (library != _library)
            {
                return;
            }

            if (saved != null)
            {
                ShowSnapshot(saved);
            }
        }

        // The server may have been away while these were noted.
        await SaveWaitingWatches();
        if (library != _library)
        {
            return;
        }

        Announce();
        if (_snapshot is not { } snapshot
            || !snapshot.Matches(info.Revision, info.Revision.Stamp)
            || SnapshotRows(snapshot) == null)
        {
            await ReloadNow();
            await RefreshCollections();
            await CaptureSnapshot();
        }

        if (library != _library)
        {
            return;
        }

        await LoadArchivedComments();
        if (library != _library)
        {
            return;
        }

        _videosRevision = _listedRevision ?? info.Revision;
        if (info.Revision.VideoCount == 0)
        {
            Rescan();
        }
        else
        {
            WatchGrouping(remote, start: false);
        }
    }

    private IReadOnlyList<VideoListRow>? SnapshotRows(StartupSnapshot snapshot) =>
        snapshot.DisplayedRows(_watchFilter, _favoritesOnly, _recentOnly, Searching, _collectionTag);

    private void ShowSnapshot(StartupSnapshot snapshot)
    {
        _snapshot = snapshot;
        ShowCounts(snapshot.Revision, snapshot.Scan);
        Collections = snapshot.Collections;
        if (SnapshotRows(snapshot) is { } listed)
        {
            ShowRowsOf(listed);
            _listedRevision = snapshot.Revision;
        }
    }

    /// <summary>Without a server, the last list can still be filtered. A search or a collection needs the server.</summary>
    private void ShowOfflineRows()
    {
        ShowRowsOf(_snapshot == null ? [] : SnapshotRows(_snapshot) ?? []);
        Announce();
    }

    private async Task CaptureSnapshot()
    {
        if (_store is not { } store || _databasePath == null)
        {
            return;
        }

        var library = _library;
        try
        {
            // Asked first, so a change that arrives during the read makes the next launch read the list again.
            var info = await store.Info();
            var listed = await store.List("", SearchScope.All);
            if (library != _library)
            {
                return;
            }

            _snapshot = new StartupSnapshot
            {
                Revision = info.Revision,
                DatabaseSize = info.Revision.Stamp,
                Rows = [.. listed],
                Collections = [.. Collections],
                Scan = info.Scan,
            };
            _snapshotUnsaved = true;
            FlushSnapshot();
        }
        catch (StoreError)
        {
            // The older startup list still works. The next launch reads the list again.
        }
    }

    private void PatchSnapshot(long id, WatchProgress progress)
    {
        if (_listedRevision is { } listed && progress.UpdatedAt is DateTime noted)
        {
            _listedRevision = listed with { NewestWatchUpdate = Math.Max(listed.NewestWatchUpdate, UnixSeconds(noted)) };
        }

        if (_snapshot is not { } snapshot)
        {
            return;
        }

        var index = snapshot.Rows.FindIndex(row => row.Id == id);
        if (index < 0)
        {
            return;
        }

        snapshot.Rows[index] = snapshot.Rows[index] with { WatchStatus = progress.Status, WatchPosition = progress.Position };
        if (progress.UpdatedAt is DateTime at)
        {
            var newest = Math.Max(snapshot.Revision.NewestWatchUpdate, UnixSeconds(at));
            snapshot.Revision = snapshot.Revision with { NewestWatchUpdate = newest };
            snapshot.DatabaseSize = snapshot.Revision.Stamp;
        }

        SaveSnapshotLater();
    }

    /// <summary>
    /// The file holds the whole list, so small changes are written together every few minutes and when the app closes.
    /// If the app is killed first, the next launch sees an old revision and reads the list again.
    /// </summary>
    private void SaveSnapshotLater()
    {
        if (_snapshotUnsaved)
        {
            return;
        }

        _snapshotUnsaved = true;
        Attempt(async () =>
        {
            await Task.Delay(TimeSpan.FromMinutes(5));
            FlushSnapshot();
        });
    }

    private void FlushSnapshot()
    {
        if (!_snapshotUnsaved || _snapshot is not { } snapshot || _databasePath is not { } key)
        {
            return;
        }

        _snapshotUnsaved = false;
        // The rows can change while the file is written, so it is written from a copy. The writes stay in order.
        var copy = new StartupSnapshot
        {
            Revision = snapshot.Revision,
            DatabaseSize = snapshot.DatabaseSize,
            Rows = [.. snapshot.Rows],
            Collections = snapshot.Collections,
            Scan = snapshot.Scan,
        };
        _snapshotWrite = _snapshotWrite.ContinueWith(_ => StartupCache.Save(copy, key), TaskScheduler.Default);
    }

    private void FinishSnapshotSave(TimeSpan limit)
    {
        FlushSnapshot();
        _snapshotWrite.Wait(limit);
    }

    private async Task LoadArchivedComments()
    {
        if (_store is not { } store)
        {
            return;
        }

        var library = _library;
        var listed = await store.ArchivedComments();
        if (library != _library)
        {
            return;
        }

        _archived.Clear();
        _archived.AddRange(listed);
        if (_archivedComment is { } open && _archived.All(item => item.Id != open.Id))
        {
            DismissArchivedComments();
        }

        Changed?.Invoke();
    }

    private async Task LoadComments(RemoteIndex store, string? youtubeId, int generation)
    {
        var id = youtubeId?.Trim() ?? "";
        var comments = id.Length == 0 ? null : await store.Comments(id);
        if (generation == _detailGeneration)
        {
            ShowComments(comments);
            Changed?.Invoke();
        }
    }

    /// <summary>Null when this video's comments have not been fetched.</summary>
    private void ShowComments(IReadOnlyList<SavedComment>? comments)
    {
        DetailComments = comments?.Take(30).ToList() ?? [];
        DetailCommentsFetched = comments != null;
    }

    private void DismissArchivedComments()
    {
        if (_archivedComment != null)
        {
            _archivedComment = null;
            ShowComments(null);
        }
    }

    /// <summary>Follows grouping on the server, which can already be running. Only a start from here reports a failure.</summary>
    private void WatchGrouping(RemoteIndex store, bool start)
    {
        if (_groupingRunning)
        {
            return;
        }

        var generation = ++_groupGeneration;
        if (start)
        {
            GroupingRunning = true;
            GroupingNote = "Grouping subjects…";
            Changed?.Invoke();
        }

        Attempt(async () =>
        {
            try
            {
                await FollowGrouping(store, start, generation);
            }
            catch (StoreError ex)
            {
                if (generation == _groupGeneration && start)
                {
                    GroupingNote = ex.Message;
                }
            }
            finally
            {
                if (generation == _groupGeneration)
                {
                    GroupingRunning = false;
                    Changed?.Invoke();
                }
            }
        });
    }

    private async Task FollowGrouping(RemoteIndex store, bool start, int generation)
    {
        var status = start ? await store.StartGrouping() : await store.GroupingStatus();
        var assigned = status.Assigned;
        var grouped = false;
        while (generation == _groupGeneration)
        {
            GroupingRunning = status.Running;
            if (status.Running)
            {
                GroupingNote = "Grouping subjects · " + status.Assigned.ToString(CultureInfo.InvariantCulture)
                    + " of " + status.Total.ToString(CultureInfo.InvariantCulture);
            }
            else if (!string.IsNullOrEmpty(status.Note))
            {
                GroupingNote = status.Note;
            }

            Changed?.Invoke();
            if (status.Assigned != assigned || (grouped && !status.Running))
            {
                assigned = status.Assigned;
                await RefreshCollections();
                if (_collectionTag != null)
                {
                    Reload();
                }
            }

            if (!status.Running)
            {
                break;
            }

            grouped = true;
            await Task.Delay(TimeSpan.FromSeconds(1));
            status = await store.GroupingStatus();
        }

        if (grouped && generation == _groupGeneration)
        {
            await CaptureSnapshot();
        }
    }

    private static double UnixSeconds(DateTime at) => (at.ToUniversalTime() - DateTime.UnixEpoch).TotalSeconds;
}
