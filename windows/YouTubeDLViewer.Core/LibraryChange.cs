namespace YouTubeDLViewer;

/// <summary>Something this app just stored on the server.</summary>
public abstract record LibraryChange
{
    public sealed record Watch(WatchProgress Progress) : LibraryChange;

    public sealed record Favorite(bool IsFavorite) : LibraryChange;

    public sealed record Viewed(DateTime At) : LibraryChange;
}

/// <summary>The newest watch date in the library before and after this app stored progress.</summary>
public sealed record StoredWatch(double Before, double After);

public static class RevisionChanges
{
    /// <summary>
    /// This app stored progress at <paramref name="at"/>. A change from another device that came first is still to be
    /// noticed, so the revision then stays as it was.
    /// </summary>
    public static IndexRevision Noting(this IndexRevision revision, StoredWatch? stored, DateTime? at)
    {
        if (stored != null)
        {
            return Differ(revision.NewestWatchUpdate, stored.Before) ? revision : revision with { NewestWatchUpdate = stored.After };
        }

        // An older server says nothing about other changes.
        return at is DateTime date
            ? revision with { NewestWatchUpdate = Math.Max(revision.NewestWatchUpdate, Seconds(date)) }
            : revision;
    }

    /// <summary>Whether a whole list read at <paramref name="earlier"/> can still be kept for the next launch.</summary>
    public static bool HasSameRows(this IndexRevision revision, IndexRevision earlier) =>
        !revision.HasOtherList(earlier) && revision.NewestThumbnailFetch == earlier.NewestThumbnailFetch;

    /// <summary>Whether videos were added, read again, or removed since <paramref name="earlier"/>.</summary>
    public static bool HasOtherVideos(this IndexRevision revision, IndexRevision earlier) =>
        revision.VideoCount != earlier.VideoCount || Differ(revision.NewestIndexedAt, earlier.NewestIndexedAt);

    /// <summary>
    /// Whether a list read at <paramref name="earlier"/> is out of date. Tags, comments and thumbnails arrive one at a time
    /// while the server fetches them, so they do not count.
    /// </summary>
    public static bool HasOtherList(this IndexRevision revision, IndexRevision earlier) =>
        revision.HasOtherVideos(earlier)
        || revision.FavoriteCount != earlier.FavoriteCount
        || revision.RecentCount != earlier.RecentCount
        || Differ(revision.NewestWatchUpdate, earlier.NewestWatchUpdate)
        || Differ(revision.NewestFavoriteUpdate, earlier.NewestFavoriteUpdate)
        || Differ(revision.NewestRecentView, earlier.NewestRecentView);

    /// <summary>
    /// The list after this app changed <paramref name="ids"/>, without reading it again. <paramref name="before"/> and
    /// <paramref name="after"/> are the server's revisions on either side of the change. Null when they show that anything
    /// else changed too.
    /// </summary>
    public static StartupSnapshot? Applying(
        this StartupSnapshot snapshot,
        LibraryChange change,
        IReadOnlyCollection<long> ids,
        IndexRevision before,
        IndexRevision after)
    {
        if (!SameList(snapshot.Revision, before))
        {
            return null;
        }

        var rows = snapshot.Rows.ToList();
        var wanted = ids.ToHashSet();
        var targets = Enumerable.Range(0, rows.Count).Where(index => wanted.Contains(rows[index].Id)).ToList();
        if (targets.Count != wanted.Count)
        {
            return null;
        }

        var expected = before;
        switch (change)
        {
            case LibraryChange.Watch(var progress):
                if (!IsNewest(after.NewestWatchUpdate, before.NewestWatchUpdate, progress.UpdatedAt))
                {
                    return null;
                }

                expected = expected with { NewestWatchUpdate = after.NewestWatchUpdate };
                foreach (var index in targets)
                {
                    rows[index] = rows[index] with { WatchStatus = progress.Status, WatchPosition = progress.Position };
                }

                break;
            case LibraryChange.Favorite(var isFavorite):
                var changed = targets.Count(index => rows[index].IsFavorite != isFavorite);
                expected = expected with
                {
                    FavoriteCount = expected.FavoriteCount + (isFavorite ? changed : -changed),
                    NewestFavoriteUpdate = after.NewestFavoriteUpdate,
                };
                foreach (var index in targets)
                {
                    rows[index] = rows[index] with { IsFavorite = isFavorite };
                }

                break;
            case LibraryChange.Viewed(var at):
                if (!IsNewest(after.NewestRecentView, before.NewestRecentView, at))
                {
                    return null;
                }

                foreach (var index in targets)
                {
                    rows[index] = rows[index] with { ViewedAt = Seconds(at) };
                }

                // The server keeps the newest views and drops the rest.
                var viewed = Enumerable.Range(0, rows.Count)
                    .Where(index => rows[index].ViewedAt > 0)
                    .OrderByDescending(index => rows[index].ViewedAt)
                    .ToList();
                if (viewed.Count < after.RecentCount)
                {
                    return null;
                }

                foreach (var index in viewed.Skip(after.RecentCount))
                {
                    rows[index] = rows[index] with { ViewedAt = 0 };
                }

                expected = expected with { NewestRecentView = after.NewestRecentView, RecentCount = after.RecentCount };
                break;
        }

        return expected != after
            ? null
            : new StartupSnapshot
            {
                Revision = after,
                DatabaseSize = after.Stamp,
                Rows = rows,
                Collections = snapshot.Collections,
                Scan = snapshot.Scan,
            };
    }

    /// <summary>
    /// The same list, apart from comments, which it does not show, and the last digits of a watch date that this app sent.
    /// </summary>
    private static bool SameList(IndexRevision known, IndexRevision current) =>
        !Differ(known.NewestWatchUpdate, current.NewestWatchUpdate)
        && known with
        {
            NewestWatchUpdate = current.NewestWatchUpdate,
            NewestCommentFetch = current.NewestCommentFetch,
            CommentCount = current.CommentCount,
        } == current;

    private static bool IsNewest(double stored, double earlier, DateTime? at) =>
        !Differ(stored, Math.Max(earlier, at is DateTime date ? Seconds(date) : 0));

    private static double Seconds(DateTime at) => (at.ToUniversalTime() - DateTime.UnixEpoch).TotalSeconds;

    /// <summary>A date loses its last digits between an app and the server.</summary>
    private static bool Differ(double a, double b) => Math.Abs(a - b) >= 0.001;
}
