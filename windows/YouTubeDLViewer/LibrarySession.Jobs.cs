namespace YouTubeDLViewer;

/// <summary>The work that the server does by itself: grouping by subject, and asking YouTube. This app shows it and can pause it.</summary>
public sealed partial class LibrarySession
{
    private int _groupGeneration;

    /// <summary>The generation that is being followed. Zero when none is.</summary>
    private int _groupFollowed;
    private int _youTubeGeneration;
    private int _youTubeFollowed;
    private bool _youTubeWanted;
    private double _youTubeNewest;

    /// <summary>Only the lines about the server's work changed. <see cref="Changed"/> draws the whole page again.</summary>
    public event Action? JobsChanged;

    public bool GroupingRunning { get; private set; }

    public string? GroupingNote { get; private set; }

    /// <summary>When the server's pause ends. Null when grouping is not paused.</summary>
    public double? GroupingPausedUntil { get; private set; }

    public bool GroupingKeyConfigured { get; private set; }

    /// <summary>Null until the server has answered.</summary>
    public YouTubeStatus? YouTube { get; private set; }

    /// <summary>Null when there is nothing to say.</summary>
    public string? YouTubeNote => YouTube switch
    {
        { PausedUntil: { } until } => PauseNote.YouTube(until),
        { Running: true } status => $"Server asking YouTube · {status.Completed} of {status.Total}",
        _ => YouTube?.Note,
    };

    public bool FetchingOpenComments => !DetailCommentsFetched && YouTube?.Current is { } current && current == _detail?.VideoId?.Trim();

    public void GroupNow()
    {
        if (_store is { } store && !GroupingRunning && !_isScanning)
        {
            WatchGrouping(store, start: true);
        }
    }

    public void PauseGrouping() => ChangeGroupingPause(store => store.PauseGrouping());

    public void ResumeGrouping() => ChangeGroupingPause(store => store.ResumeGrouping());

    public void FetchFromYouTube() => ChangeYouTube(store => store.StartYouTube());

    public void PauseYouTube() => ChangeYouTube(store => store.PauseYouTube());

    /// <summary>Forgets what the last connection said and stops following it.</summary>
    private void ResetJobs()
    {
        _groupGeneration++;
        _youTubeGeneration++;
        _youTubeWanted = false;
        _youTubeNewest = 0;
        GroupingRunning = false;
        GroupingNote = null;
        GroupingPausedUntil = null;
        GroupingKeyConfigured = false;
        YouTube = null;
    }

    private void ChangeGroupingPause(Func<RemoteIndex, Task<IndexGroupStatus>> change)
    {
        if (_store is not { } store)
        {
            return;
        }

        var generation = ++_groupGeneration;
        Attempt(async () =>
        {
            try
            {
                var status = await change(store);
                if (generation == _groupGeneration)
                {
                    ShowGrouping(status);
                }
            }
            finally
            {
                if (generation == _groupGeneration)
                {
                    WatchGrouping(store, start: false);
                }
            }
        });
    }

    /// <summary>Follows grouping on the server, which can already be running. Only a start from here reports a failure.</summary>
    private void WatchGrouping(RemoteIndex store, bool start)
    {
        if (!start && _groupFollowed == _groupGeneration && _groupFollowed != 0)
        {
            return;
        }

        var generation = ++_groupGeneration;
        _groupFollowed = generation;
        if (start)
        {
            GroupingRunning = true;
            GroupingNote = "Grouping subjects…";
            JobsChanged?.Invoke();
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
                    _groupFollowed = 0;
                    GroupingRunning = false;
                    JobsChanged?.Invoke();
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
            ShowGrouping(status);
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

    private void ShowGrouping(IndexGroupStatus status)
    {
        GroupingRunning = status.Running;
        GroupingPausedUntil = status.PausedUntil;
        GroupingKeyConfigured = status.KeyConfigured;
        GroupingNote = status switch
        {
            { PausedUntil: { } until } => PauseNote.Grouping(until),
            { Running: true } => $"Grouping subjects · {status.Assigned} of {status.Total}",
            { Note: { Length: > 0 } note } => note,
            { KeyConfigured: false } => "Add an xAI API key on the index server to group videos by subject.",
            _ => null,
        };
        JobsChanged?.Invoke();
    }

    private void ChangeYouTube(Func<RemoteIndex, Task<YouTubeStatus>> change)
    {
        if (_store is not { } store)
        {
            return;
        }

        var generation = ++_youTubeGeneration;
        Attempt(async () =>
        {
            try
            {
                var status = await change(store);
                if (generation == _youTubeGeneration)
                {
                    ShowYouTube(status);
                }
            }
            finally
            {
                if (generation == _youTubeGeneration)
                {
                    WatchYouTube(store);
                }
            }
        });
    }

    /// <summary>Asks the server once, and goes on for as long as it is asking YouTube.</summary>
    private void WatchYouTube(RemoteIndex store)
    {
        _youTubeWanted = true;
        if (_youTubeFollowed == _youTubeGeneration && _youTubeFollowed != 0)
        {
            return;
        }

        var generation = ++_youTubeGeneration;
        _youTubeFollowed = generation;
        Attempt(async () =>
        {
            try
            {
                await FollowYouTube(store, generation);
            }
            finally
            {
                if (generation == _youTubeGeneration)
                {
                    _youTubeFollowed = 0;
                }
            }
        });
    }

    private async Task FollowYouTube(RemoteIndex store, int generation)
    {
        var failures = 0;
        while (!_closed && (_youTubeWanted || YouTube?.Running == true))
        {
            _youTubeWanted = false;
            try
            {
                var status = await store.YouTubeStatus();
                if (generation != _youTubeGeneration)
                {
                    return;
                }

                failures = 0;
                ShowYouTube(status);
                await ShowFinished(store, status.Finished ?? []);
            }
            catch (StoreError ex)
            {
                if (generation != _youTubeGeneration)
                {
                    return;
                }

                // A few tries cover a dropped request. An older server says so in the sidebar.
                if (++failures >= 5)
                {
                    ShowYouTube(new YouTubeStatus(false, 0, 0, null, ex.IsServerUnavailable ? null : ex.Message, null, null));
                    return;
                }

                _youTubeWanted = true;
            }

            if (YouTube?.Running == true || failures > 0)
            {
                await Task.Delay(TimeSpan.FromSeconds(3));
            }

            if (generation != _youTubeGeneration)
            {
                return;
            }
        }
    }

    private void ShowYouTube(YouTubeStatus status)
    {
        var fetching = FetchingOpenComments;
        YouTube = status;
        JobsChanged?.Invoke();
        if (fetching != FetchingOpenComments)
        {
            Changed?.Invoke();
        }
    }

    /// <summary>Shows the comments that have arrived for the open video.</summary>
    private async Task ShowFinished(RemoteIndex store, IReadOnlyList<YouTubeFinished> videos)
    {
        var arrived = videos.Where(video => video.At > _youTubeNewest).ToList();
        if (arrived.Count == 0)
        {
            return;
        }

        _youTubeNewest = arrived.Max(video => video.At);
        // New tags give the server videos to group.
        WatchGrouping(store, start: false);
        var generation = _detailGeneration;
        if (DetailCommentsFetched || _detail?.VideoId?.Trim() is not { Length: > 0 } open || arrived.All(video => video.YoutubeId != open))
        {
            return;
        }

        var comments = await store.Comments(open);
        if (generation == _detailGeneration)
        {
            ShowComments(comments);
            Changed?.Invoke();
        }
    }

    private async Task FetchFirst(RemoteIndex store, string youtubeId)
    {
        try
        {
            await store.FetchFirst(youtubeId);
        }
        catch (StoreError)
        {
            // An older server can't do this. The video then waits for its turn.
        }

        if (store == _store)
        {
            WatchYouTube(store);
        }
    }
}
