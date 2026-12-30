namespace YouTubeDLViewer.Tests;

public class LibraryChangeTests
{
    private static readonly IndexRevision Start = new(3, 1, 1, 10, 100, 100, 100, 14, 15, 16, 17, 18);

    private static VideoListRow Row(long id, bool favorite = false, double viewed = 0) => new(
        id, $"/a/{id}.mp4", $"{id}.mp4", $"Video {id}", "", "", null, 0, null, 1, null, null,
        WatchStatus.Unwatched, 0, favorite, null, viewed);

    private static StartupSnapshot Snapshot() => new()
    {
        Revision = Start,
        DatabaseSize = Start.Stamp,
        Rows = [Row(1), Row(2, favorite: true), Row(3, viewed: 100)],
    };

    private static DateTime At(double seconds) => DateTime.UnixEpoch.AddSeconds(seconds);

    [Fact]
    public void OnlyWhatTheListShowsMakesItOutOfDate()
    {
        Assert.False(Start.HasOtherList(Start));
        Assert.False((Start with { NewestCommentFetch = 50, CommentCount = 9, NewestTagFetch = 60, NewestThumbnailFetch = 70 }).HasOtherList(Start));
        Assert.False((Start with { NewestWatchUpdate = 100.0001 }).HasOtherList(Start));
        Assert.True((Start with { NewestWatchUpdate = 101 }).HasOtherList(Start));
        Assert.True((Start with { FavoriteCount = 2 }).HasOtherList(Start));
        Assert.False((Start with { FavoriteCount = 2 }).HasOtherVideos(Start));
        Assert.True((Start with { VideoCount = 4 }).HasOtherVideos(Start));
        Assert.True((Start with { NewestIndexedAt = 11 }).HasOtherVideos(Start));
    }

    [Fact]
    public void OwnProgressDoesNotHideAChangeFromAnotherDevice()
    {
        // Nothing else changed, so this app is up to date.
        Assert.Equal(200, Start.Noting(new StoredWatch(100, 200), At(200)).NewestWatchUpdate);
        // Another device stored progress at 150.
        var behind = Start.Noting(new StoredWatch(150, 200), At(200));
        Assert.True((Start with { NewestWatchUpdate = 200 }).HasOtherList(behind));
        Assert.True((Start with { NewestWatchUpdate = 300 }).HasOtherList(behind.Noting(new StoredWatch(200, 300), At(300))));
        // An older server does not say what was there before.
        Assert.Equal(200, Start.Noting(null, At(200)).NewestWatchUpdate);
        Assert.Equal(100, Start.Noting(null, At(50)).NewestWatchUpdate);
    }

    [Fact]
    public void AWholeListIsKeptWhileItsRowsAreTheSame()
    {
        Assert.True((Start with { NewestCommentFetch = 50, NewestTagFetch = 60, NewestAssignment = 70 }).HasSameRows(Start));
        Assert.False((Start with { NewestThumbnailFetch = 70 }).HasSameRows(Start));
        Assert.False((Start with { NewestWatchUpdate = 101 }).HasSameRows(Start));
    }

    [Fact]
    public void AWatchMarkChangesItsOwnRows()
    {
        var change = new LibraryChange.Watch(new WatchProgress(WatchStatus.Watched, 0, At(200)));
        var after = Start with { NewestWatchUpdate = 200 };
        var result = Snapshot().Applying(change, [1, 3], Start, after);
        Assert.NotNull(result);
        Assert.Equal([WatchStatus.Watched, WatchStatus.Unwatched, WatchStatus.Watched], result.Rows.Select(row => row.WatchStatus));
        Assert.True(result.Matches(after, after.Stamp));

        // Another device stored a later one.
        Assert.Null(Snapshot().Applying(change, [1], Start, Start with { NewestWatchUpdate = 300 }));
        // Another device added a favorite in between.
        Assert.Null(Snapshot().Applying(change, [1], Start, after with { FavoriteCount = 2 }));
        // The list was already out of date.
        Assert.Null(Snapshot().Applying(change, [1], Start with { NewestWatchUpdate = 150 }, after));
        // The video is new here.
        Assert.Null(Snapshot().Applying(change, [9], Start, after));
    }

    [Fact]
    public void NewCommentsDoNotMakeAMarkReadTheListAgain()
    {
        var before = Start with { CommentCount = 40, NewestCommentFetch = 90, NewestWatchUpdate = 100.0002 };
        var after = before with { NewestWatchUpdate = 200 };
        var change = new LibraryChange.Watch(new WatchProgress(WatchStatus.Watched, 0, At(200)));
        Assert.Equal(after, Snapshot().Applying(change, [1], before, after)?.Revision);
    }

    [Fact]
    public void AFavoriteCountsOnlyTheRowsThatChanged()
    {
        var after = Start with { FavoriteCount = 2, NewestFavoriteUpdate = 200 };
        var result = Snapshot().Applying(new LibraryChange.Favorite(true), [1, 2], Start, after);
        Assert.Equal([true, true, false], result?.Rows.Select(row => row.IsFavorite));
        Assert.Null(Snapshot().Applying(new LibraryChange.Favorite(true), [1, 2], Start, after with { FavoriteCount = 3 }));
    }

    [Fact]
    public void AViewDropsTheOldestWhenTheServerDoes()
    {
        var change = new LibraryChange.Viewed(At(200));
        var kept = Snapshot().Applying(change, [1], Start, Start with { NewestRecentView = 200, RecentCount = 2 });
        Assert.Equal([200, 0, 100], kept?.Rows.Select(row => row.ViewedAt));
        var dropped = Snapshot().Applying(change, [1], Start, Start with { NewestRecentView = 200, RecentCount = 1 });
        Assert.Equal([200, 0, 0], dropped?.Rows.Select(row => row.ViewedAt));
    }

    [Fact]
    public void TheWholeLibraryIsNeverOfferedForRemoval()
    {
        Assert.True(new ScanSummary(5, 0, 5, 0, 0, false, false, 20).CanConfirmRemoval);
        Assert.False(new ScanSummary(0, 0, 0, 0, 0, false, false, 20).CanConfirmRemoval);
        Assert.False(new ScanSummary(5, 0, 5, 0, 0, true, false).CanConfirmRemoval);
    }
}
