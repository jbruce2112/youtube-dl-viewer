using System.ComponentModel;
using System.Diagnostics;

namespace YouTubeDLViewer;

/// <summary>The library menu, the figures for the status window, sound-only files, and the external player.</summary>
public sealed partial class LibrarySession
{
    private HashSet<long> _soundOnly = [];
    private FrameStatus? _frames;
    private int _framesGeneration;

    /// <summary>The generation that is being followed. Zero when none is.</summary>
    private int _framesFollowed;
    private bool _framesWanted;

    /// <summary>Every library on the server. The menu shows when there is more than one.</summary>
    public IReadOnlyList<AppDataCatalog.Entry> ServerLibraries { get; private set; } = [];

    public string? DatabaseName => _databaseName;

    /// <summary>Names the open library. Null while no server is connected.</summary>
    public string? OpenLibraryKey => _store == null ? null : _databasePath;

    public static string LibraryTitle(AppDataCatalog.Entry entry) =>
        LibraryPath.FolderName(entry.ArchivePath) is { Length: > 0 } name ? name : entry.ArchivePath;

    public void OpenLibrary(string database)
    {
        if (database == _databaseName && _store != null)
        {
            return;
        }

        if (_settings.IndexServerURL is not { } url || _settings.IndexServerToken is not { } token)
        {
            return;
        }

        // The video folder belongs to one library, so each one keeps its own.
        var previous = _databaseName;
        var folder = _settings.VideoFolder;
        if (previous != null)
        {
            _settings.VideoFolders[previous] = folder;
        }

        _settings.VideoFolder = _settings.VideoFolders.GetValueOrDefault(database);
        Attempt(async () =>
        {
            await Connect(url, token, database, _settings.VideoFolder, chosen: false);
            if (_databaseName == previous)
            {
                _settings.VideoFolder = folder;
            }
        });
    }

    /// <summary>Null when no library is open.</summary>
    public async Task<LibraryStats?> Stats() => _store is { } store ? await store.Stats() : null;

    /// <summary>
    /// Asks the server once about the thumbnails it makes and the sound-only files, and goes on for as long as it is making
    /// some. A server too old to say leaves the film icon.
    /// </summary>
    private void WatchFrames(RemoteIndex store)
    {
        _framesWanted = true;
        if (_framesFollowed == _framesGeneration && _framesFollowed != 0)
        {
            return;
        }

        var generation = ++_framesGeneration;
        _framesFollowed = generation;
        Attempt(async () =>
        {
            try
            {
                await FollowFrames(store, generation);
            }
            catch (StoreError)
            {
                // The next look at the server asks again.
            }
            finally
            {
                if (generation == _framesGeneration)
                {
                    _framesFollowed = 0;
                }
            }
        });
    }

    private async Task FollowFrames(RemoteIndex store, int generation)
    {
        while (!_closed && (_framesWanted || _frames?.Running == true))
        {
            _framesWanted = false;
            var status = await store.Frames(_frames?.Newest ?? 0);
            if (generation != _framesGeneration)
            {
                return;
            }

            _frames = status;
            JobsChanged?.Invoke();
            _soundOnly = [.. status.SoundOnly ?? []];
            MarkSelection();
            ShowThumbnails(status.Ready ?? []);
            if (status.Running)
            {
                await Task.Delay(TimeSpan.FromSeconds(5));
            }

            if (generation != _framesGeneration)
            {
                return;
            }
        }
    }

    /// <summary>Puts thumbnails that the server just got into the list, without reading the list again.</summary>
    private void ShowThumbnails(IEnumerable<ThumbnailReady> ready)
    {
        var paths = new Dictionary<long, string>();
        foreach (var thumbnail in ready)
        {
            paths[thumbnail.Id] = thumbnail.ThumbnailPath;
        }

        if (paths.Count == 0)
        {
            return;
        }

        foreach (var item in Rows)
        {
            if (paths.TryGetValue(item.Id, out var path) && item.Row.ThumbnailPath != path)
            {
                item.ApplyThumbnail(path);
            }
        }

        if (_snapshot is { } snapshot)
        {
            for (var i = 0; i < snapshot.Rows.Count; i++)
            {
                if (paths.TryGetValue(snapshot.Rows[i].Id, out var path) && snapshot.Rows[i].ThumbnailPath != path)
                {
                    snapshot.Rows[i] = snapshot.Rows[i] with { ThumbnailPath = path };
                    SaveSnapshotLater();
                }
            }
        }

        if (_detail is { } detail && Selection.Count == 1 && Selection[0] == detail.Id
            && paths.TryGetValue(detail.Id, out var shown) && detail.ThumbnailPath != shown)
        {
            LoadDetail();
        }
    }

    public string PreferredPlayer
    {
        get
        {
            var players = Players;
            if (_settings.PreferredPlayer is { } saved)
            {
                return players.Any(player => player.Id == saved) ? saved : ExternalPlayer.SystemId;
            }

            return players.Any(player => player.Id == ExternalPlayer.VlcId) ? ExternalPlayer.VlcId : ExternalPlayer.SystemId;
        }

        set
        {
            _settings.PreferredPlayer = value;
            _settings.Save();
        }
    }

    public IReadOnlyList<ExternalPlayer> Players => ExternalPlayer.Options(_settings.CustomPlayerPath);

    public void UseCustomPlayer(string path)
    {
        _settings.CustomPlayerPath = path;
        PreferredPlayer = ExternalPlayer.CustomId;
    }

    /// <summary>False when none of these files is on this PC, so the caller plays the video in this window.</summary>
    public async Task<bool> OpenIn(string playerId, IReadOnlyList<long> ids)
    {
        var videos = await LocalVideos(ids);
        if (videos.Count == 0)
        {
            return false;
        }

        var program = Players.FirstOrDefault(player => player.Id == playerId)?.Path;
        try
        {
            if (program == null && ExternalPlayer.DefaultFor(videos[0].Path) is { } usual && ExternalPlayer.IsVlc(usual))
            {
                program = usual;
            }

            if (program == null)
            {
                foreach (var video in videos)
                {
                    ShellActions.OpenDefault(video.Path);
                }
            }
            else if (ExternalPlayer.IsVlc(program))
            {
                FollowVlc(program, await WithCurrentPositions(videos));
            }
            else
            {
                var start = new ProcessStartInfo { FileName = program, UseShellExecute = false };
                foreach (var video in videos)
                {
                    start.ArgumentList.Add(video.Path);
                }

                Process.Start(start)?.Dispose();
            }

            NoteViewed(ids);
        }
        catch (Exception ex) when (ex is Win32Exception or IOException)
        {
            ErrorMessage = ex.Message;
        }

        return true;
    }

    /// <summary>
    /// Another device may have played these since the list was read. VLC can play the files without the server, so this
    /// does not wait long for it.
    /// </summary>
    private async Task<IReadOnlyList<LocalVideo>> WithCurrentPositions(List<LocalVideo> videos)
    {
        if (_store is not { } store)
        {
            return videos;
        }

        var current = videos.ToList();
        var open = true;
        async Task Ask()
        {
            try
            {
                for (var index = 0; open && index < videos.Count; index++)
                {
                    var position = await CurrentPosition(store, videos[index].Id);
                    if (open)
                    {
                        current[index] = videos[index] with { Resume = position };
                    }
                }
            }
            catch (StoreError)
            {
            }
        }

        await Task.WhenAny(Ask(), Task.Delay(TimeSpan.FromSeconds(2)));
        open = false;
        return current;
    }

    private void FollowVlc(string program, IReadOnlyList<LocalVideo> videos)
    {
        // Ids belong to one library. Once another one is open, VLC plays on without being read.
        var library = _databasePath;
        Attempt(() => VlcPlayer.Play(program, videos, (id, progress) =>
        {
            if (_closed || library != _databasePath)
            {
                return false;
            }

            OnSampled(id, progress);
            return true;
        }));
    }

    private Task<List<LocalVideo>> LocalVideos(IReadOnlyList<long> ids)
    {
        if (_videoFolder is not { Length: > 0 } folder || _storedRoot is not { } root)
        {
            return Task.FromResult(new List<LocalVideo>());
        }

        var chosen = Chosen(ids);
        return Task.Run(() => chosen
            .Select(row => (row.Id, Path: LibraryPath.LocalPath(row.IndexedPath, root, folder), row.ResumePosition))
            .Where(row => row.Path != null && File.Exists(row.Path))
            .Select(row => new LocalVideo(row.Id, row.Path!, row.ResumePosition))
            .ToList());
    }
}
