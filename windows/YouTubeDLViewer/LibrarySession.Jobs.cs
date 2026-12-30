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

    private IndexGroupStatus? _grouping;

    /// <summary>A start from here that failed.</summary>
    private string? _groupingProblem;

    /// <summary>Null until the server has answered.</summary>
    private YouTubeStatus? _youTube;

    /// <summary>
    /// Each job starts by itself, and a rescan starts all of them. So there is a button only to pause one that runs,
    /// to end a pause, and to try again after a problem.
    /// </summary>
    public IReadOnlyList<ServerJob> Jobs => [YouTubeJob, FrameJob, GroupingJob];

    private ServerJob YouTubeJob => _youTube switch
    {
        { PausedUntil: { } until } => new("YouTube fetch", PauseNote.YouTube(until), null, true, "Resume", FetchFromYouTube),
        { Running: true } status => new("YouTube fetch", $"Server asking YouTube · {status.Completed} of {status.Total}",
            Share(status.Completed, status.Total), false, "Pause", PauseYouTube),
        { NeedsAttention: true, Note: { } note } => new("YouTube fetch", note, null, true, "Try Again", FetchFromYouTube),
        _ => new("YouTube fetch", _youTube?.Note, null, false),
    };

    private ServerJob FrameJob => _frames is { Running: true } status
        ? new("thumbnails", $"Server making thumbnails · {status.Completed} of {status.Total}", Share(status.Completed, status.Total), false)
        : new("thumbnails", _frames?.IdleNote, null, _frames?.HasProblem == true);

    private ServerJob GroupingJob => _grouping switch
    {
        _ when _groupingProblem != null => new("grouping", _groupingProblem, null, true, "Try Again", GroupNow),
        { PausedUntil: { } until } => new("grouping", PauseNote.Grouping(until), null, true, "Resume", ResumeGrouping),
        { Running: true } status => new("grouping", $"Grouping subjects · {status.Assigned} of {status.Total}",
            Share(status.Assigned, status.Total), false, "Pause", PauseGrouping),
        { KeyConfigured: false } status => new("grouping",
            status.Note ?? "Add an xAI API key on the index server to group videos by subject.", null, true),
        { IsSettled: false, Note: { } note } => new("grouping", note, null, true, "Try Again", GroupNow),
        _ => new("grouping", _grouping?.Note, null, false),
    };

    private static double Share(int done, int total) => LibraryStats.Fraction(done, Math.Max(total, 1));

    public bool FetchingOpenComments => !DetailCommentsFetched && _youTube?.Current is { } current && current == _detail?.VideoId?.Trim();

    private void GroupNow()
    {
        if (_store is { } store && _grouping?.Running != true && !_isScanning)
        {
            WatchGrouping(store, start: true);
        }
    }

    private void PauseGrouping() => ChangeGroupingPause(store => store.PauseGrouping());

    private void ResumeGrouping() => ChangeGroupingPause(store => store.ResumeGrouping());

    private void FetchFromYouTube() => ChangeYouTube(store => store.StartYouTube());

    private void PauseYouTube() => ChangeYouTube(store => store.PauseYouTube());

    /// <summary>Forgets what the last connection said and stops following it.</summary>
    private void ResetJobs()
    {
        _groupGeneration++;
        _youTubeGeneration++;
        _framesGeneration++;
        _framesWanted = false;
        _youTubeWanted = false;
        _youTubeNewest = 0;
        _grouping = null;
        _groupingProblem = null;
        _youTube = null;
        _frames = null;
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
                    _groupingProblem = ex.Message;
                }
            }
            finally
            {
                if (generation == _groupGeneration)
                {
                    _groupFollowed = 0;
                    if (_grouping is { Running: true } status)
                    {
                        // The server stopped answering.
                        _grouping = status with { Running = false };
                    }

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
        _grouping = status;
        _groupingProblem = null;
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
        while (!_closed && (_youTubeWanted || _youTube?.Running == true))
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
                    ShowYouTube(new YouTubeStatus(false, 0, 0, null, ex.IsServerUnavailable ? null : ex.Message, true, null, null));
                    return;
                }

                _youTubeWanted = true;
            }

            if (_youTube?.Running == true || failures > 0)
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
        _youTube = status;
        JobsChanged?.Invoke();
        if (fetching != FetchingOpenComments)
        {
            Changed?.Invoke();
        }
    }

    /// <summary>Shows the thumbnails that have arrived, and the comments for the open video.</summary>
    private async Task ShowFinished(RemoteIndex store, IReadOnlyList<YouTubeFinished> videos)
    {
        var arrived = videos.Where(video => video.At > _youTubeNewest).ToList();
        if (arrived.Count == 0)
        {
            return;
        }

        _youTubeNewest = arrived.Max(video => video.At);
        ShowThumbnails(arrived.SelectMany(video => video.Thumbnails ?? []));
        // New tags give the server videos to group, and a download that found nothing gives it a thumbnail to make.
        WatchGrouping(store, start: false);
        WatchFrames(store);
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
