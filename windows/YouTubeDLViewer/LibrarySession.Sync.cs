using Microsoft.UI.Dispatching;

namespace YouTubeDLViewer;

/// <summary>
/// Keeps the window in step with the server: changes from other devices, a server that was away at launch, and
/// changes made here, which update their own rows.
/// </summary>
public sealed partial class LibrarySession
{
    private static readonly TimeSpan CheckEvery = TimeSpan.FromMinutes(5);
    private static readonly TimeSpan FirstWait = TimeSpan.FromSeconds(5);
    private static readonly TimeSpan LongestWait = TimeSpan.FromSeconds(60);

    private DispatcherQueueTimer? _changeTimer;
    private bool _checkingForChanges;

    /// <summary>The server's revision when the list on screen was read. Null until the library has opened.</summary>
    private IndexRevision? _listedRevision;

    /// <summary>The revision whose videos the collections and the thumbnails were last read for.</summary>
    private IndexRevision? _videosRevision;

    /// <summary>Counts the waits for a server that is away. A newer wait, or a connection, ends the one before it.</summary>
    private int _wait;
    private (string Url, string Token, string? Database, string? Video)? _waitingFor;

    private bool? _serverSubfolders;
    private Task _subfolderSave = Task.CompletedTask;

    /// <summary>Videos the last rescan found missing and kept. The window asks whether to remove them.</summary>
    public int? MissingVideos { get; private set; }

    /// <summary>The server keeps "Include subfolders" for every app. An older server gets this PC's choice with each rescan.</summary>
    public bool ServerKeepsSubfolders => _serverSubfolders != null;

    public bool IncludeSubfolders => _serverSubfolders ?? _settings.IncludeSubfolders;

    /// <summary>The window came to the front. Someone who comes back does not wait for the next check.</summary>
    public void WindowActivated()
    {
        if (_closed)
        {
            return;
        }

        if (_waitingFor is { } target)
        {
            WaitForServer(target.Url, target.Token, target.Database, target.Video, TimeSpan.Zero);
        }

        CheckForChanges();
    }

    public void SetIncludeSubfolders(bool included)
    {
        if (included == IncludeSubfolders)
        {
            return;
        }

        if (_serverSubfolders is not { } previous || _store is not { } store)
        {
            _settings.IncludeSubfolders = included;
            _settings.Save();
            return;
        }

        _serverSubfolders = included;
        var library = _library;
        _subfolderSave = Save(_subfolderSave);

        async Task Save(Task earlier)
        {
            await earlier;
            try
            {
                await store.SetIncludeSubfolders(included);
            }
            catch (StoreError ex)
            {
                if (library == _library)
                {
                    _serverSubfolders = previous;
                    ErrorMessage = ex.Message;
                }
            }
        }
    }

    public void KeepMissingVideos() => MissingVideos = null;

    /// <summary>The server removes them from the library. It does not touch any files.</summary>
    public void RemoveMissingVideos()
    {
        if (MissingVideos is int count)
        {
            Rescan(count);
        }
    }

    private void StartChangeChecks(DispatcherQueue queue)
    {
        _changeTimer = queue.CreateTimer();
        _changeTimer.Interval = CheckEvery;
        _changeTimer.Tick += (_, _) => CheckForChanges();
        _changeTimer.Start();
    }

    /// <summary>
    /// The server rescans by itself, and other devices change the library too. This asks for its revision, which is one
    /// small request, and reads the list again only when that shows a change.
    /// </summary>
    private void CheckForChanges()
    {
        if (_closed || _checkingForChanges || _isScanning || _videosRevision == null || _store is not { } store)
        {
            return;
        }

        _checkingForChanges = true;
        Attempt(async () =>
        {
            try
            {
                await ReadChanges(store);
            }
            catch (StoreError)
            {
                // An unreachable server is asked again next time.
            }
            finally
            {
                _checkingForChanges = false;
            }
        });
    }

    private async Task ReadChanges(RemoteIndex store)
    {
        var library = _library;
        // Otherwise the list would come back with an older position than the one shown here.
        await SaveWaitingWatches();
        var info = await store.Info();
        if (library != _library || _isScanning || _videosRevision is not { } videos)
        {
            return;
        }

        _serverSubfolders = info.IncludeSubfolders;
        _lastScan = info.Scan.FinishedAt;
        var newVideos = info.Revision.HasOtherVideos(videos);
        if (!newVideos && _listedRevision is { } listed && !info.Revision.HasOtherList(listed))
        {
            Raise(nameof(StatusLine));
            Changed?.Invoke();
            return;
        }

        if (newVideos)
        {
            ThumbnailImages.Reset(store.Thumbnail);
        }

        await ReloadNow();
        if (library != _library)
        {
            return;
        }

        if (newVideos)
        {
            await RefreshCollections();
            if (library != _library)
            {
                return;
            }

            _videosRevision = info.Revision;
            WatchGrouping(store, start: false);
        }

        await CaptureSnapshot();
        if (library == _library && Selection.Count == 1)
        {
            LoadDetail();
        }
    }

    /// <summary>The server was away when the app connected, so this asks until it is back.</summary>
    private void WaitForServer(string url, string token, string? database, string? video, TimeSpan firstWait)
    {
        var wait = ++_wait;
        _waitingFor = (url, token, database, video);
        Attempt(async () =>
        {
            var pause = firstWait;
            while (true)
            {
                await Task.Delay(pause);
                if (wait != _wait || _closed)
                {
                    return;
                }

                try
                {
                    await IndexDirectory.Catalog(url, token);
                    break;
                }
                catch (StoreError)
                {
                    pause = pause < FirstWait ? FirstWait : pause * 2 < LongestWait ? pause * 2 : LongestWait;
                }
            }

            if (wait == _wait && !_closed)
            {
                await Connect(url, token, database, video, chosen: false);
            }
        });
    }

    private void StopWaitingForServer()
    {
        _wait++;
        _waitingFor = null;
    }

    private Task SaveWaitingWatches()
    {
        if (_store is { } store && !_closed && _unsavedWatch.Count > 0 && _watchSaving is not { IsCompleted: false })
        {
            _watchSaving = SaveWatches(store, _library);
        }

        return _watchSaving ?? Task.CompletedTask;
    }

    /// <summary>Stores a change on the server and shows it. A failure is shown in the window.</summary>
    private void Change(LibraryChange change, IReadOnlyList<long> ids, Func<RemoteIndex, long, Task> write)
    {
        if (_store is not { } store)
        {
            ErrorMessage = StoreError.ServerUnavailable().Message;
            return;
        }

        var library = _library;
        Attempt(async () =>
        {
            await Apply(store, change, ids, write);
            if (library == _library && Selection.Count == 1 && ids.Contains(Selection[0]))
            {
                LoadDetail();
            }
        });
    }

    /// <summary>
    /// The whole list is read again only when the server's revision says that something else changed too, such as from
    /// another device.
    /// </summary>
    private async Task Apply(RemoteIndex store, LibraryChange change, IReadOnlyList<long> ids, Func<RemoteIndex, long, Task> write)
    {
        if (ids.Count == 0)
        {
            return;
        }

        var library = _library;
        var before = await RevisionOf(store);
        var stored = true;
        try
        {
            foreach (var id in ids)
            {
                await write(store, id);
                if (library != _library)
                {
                    return;
                }
            }
        }
        catch (StoreError ex)
        {
            if (library != _library)
            {
                return;
            }

            ErrorMessage = ex.Message;
            stored = false;
            if (ex.IsServerUnavailable)
            {
                // Reading the list would only fail as well. The next check shows whatever did get stored.
                return;
            }
        }

        var after = await RevisionOf(store);
        if (library != _library)
        {
            return;
        }

        if (stored && before != null && after != null && _snapshot?.Applying(change, ids, before, after) is { } snapshot)
        {
            _snapshot = snapshot;
            SaveSnapshotLater();
            if (_listedRevision is { } listed && !before.HasOtherList(listed))
            {
                _listedRevision = after;
            }

            _favoriteCount = after.FavoriteCount;
            _recentCount = after.RecentCount;
            ShowChange(change, ids);
            return;
        }

        await ReloadNow();
        await CaptureSnapshot();
    }

    private static async Task<IndexRevision?> RevisionOf(RemoteIndex store)
    {
        try
        {
            return (await store.Info()).Revision;
        }
        catch (StoreError)
        {
            return null;
        }
    }

    private void ShowChange(LibraryChange change, IReadOnlyList<long> ids)
    {
        var changed = ids.ToHashSet();
        // A row that is not listed may belong there now, and Recent has its own order and length.
        if (change is LibraryChange.Viewed ? _recentOnly : Rows.Count(row => changed.Contains(row.Id)) != changed.Count)
        {
            Reload();
            return;
        }

        if (change is not LibraryChange.Viewed)
        {
            foreach (var item in Rows.Where(row => changed.Contains(row.Id)))
            {
                switch (change)
                {
                    case LibraryChange.Watch(var progress):
                        item.ApplyWatch(progress.Status, progress.Position, item.IsFavorite);
                        break;
                    case LibraryChange.Favorite(var isFavorite):
                        item.ApplyWatch(item.WatchStatus, item.WatchPosition, isFavorite);
                        break;
                }
            }

            var kept = Rows
                .Where(row => !changed.Contains(row.Id) || (Matches(row.WatchStatus) && (!_favoritesOnly || row.IsFavorite)))
                .ToList();
            HoldRows(() => Rows.Show(Sorted(kept)));
            if (!Searching)
            {
                var listed = kept.Select(row => row.Id).ToHashSet();
                if (Selection.RemoveAll(id => !listed.Contains(id)) > 0)
                {
                    LoadDetail();
                }
            }

            MarkSelection();
        }

        Announce();
        if (_reloading != null)
        {
            // The list that is being read right now may be from before the change.
            Reload();
        }
    }
}
