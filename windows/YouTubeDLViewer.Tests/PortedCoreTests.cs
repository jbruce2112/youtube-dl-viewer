using System.Globalization;
using System.Text;
using System.Text.Json;
using YouTubeDLViewer;

namespace YouTubeDLViewer.Tests;

public class FormatTests
{
    [Fact]
    public void DurationUsesClockLabels()
    {
        Assert.Equal("—", Format.Duration(null));
        Assert.Equal("—", Format.Duration(-1));
        Assert.Equal("—", Format.Duration(double.NaN));
        Assert.Equal("0:00", Format.Duration(0));
        Assert.Equal("1:05", Format.Duration(65));
        Assert.Equal("3:32", Format.Duration(212));
        Assert.Equal("1:01:01", Format.Duration(3661));
    }

    [Fact]
    public void UploadDateSortsAtNoonUtc()
    {
        var dated = Format.SortDate("20091025", 10);
        Assert.Equal("2009-10-25", dated.Label);
        Assert.True(dated.IsUploadDate);
        var instant = DateTime.UnixEpoch.AddSeconds(dated.Time);
        Assert.Equal(new DateTime(2009, 10, 25, 12, 0, 0, DateTimeKind.Utc), instant);

        var fallback = Format.SortDate(null, 1_700_000_000);
        Assert.False(fallback.IsUploadDate);
        Assert.Equal(1_700_000_000, fallback.Time);
        Assert.Equal(10, fallback.Label.Length);

        var invalid = Format.SortDate("20091340", 10);
        Assert.False(invalid.IsUploadDate);
        Assert.Equal(10, invalid.Time);
    }

    [Fact]
    public void BytesUseDecimalFileUnits()
    {
        Assert.Equal("Zero KB", Format.Bytes(0));
        Assert.Equal("1 byte", Format.Bytes(1));
        Assert.Equal("2 bytes", Format.Bytes(2));
        Assert.Equal("2 KB", Format.Bytes(1500));
        Assert.Equal("1 KB", Format.Bytes(1000));
        Assert.DoesNotContain("KiB", Format.Bytes(1_500_000));
        Assert.DoesNotContain("MiB", Format.Bytes(1_500_000));
        Assert.EndsWith(" MB", Format.Bytes(1_500_000));
        var number = (1_500_000d / 1_000_000d).ToString("0.#", CultureInfo.CurrentCulture);
        Assert.Equal(number + " MB", Format.Bytes(1_500_000));
    }
}

public class TopicTagTests
{
    [Fact]
    public void DerivedTagsKeepTitlePhrasesAndDropStopwords()
    {
        var tags = TopicTags.Derived(
            "The Climate Change Explained",
            "A short note about climate and https://example.com/watch");
        var keys = tags.Select(tag => tag.Key).ToHashSet(StringComparer.Ordinal);
        Assert.Contains("climate", keys);
        Assert.Contains("climate change", keys);
        Assert.DoesNotContain("the", keys);
        Assert.DoesNotContain("change", keys);
        Assert.DoesNotContain("https", keys);
        Assert.Equal("foo fighters", TopicTags.Normalize("Foo Fighters")?.Key);
        Assert.Null(TopicTags.Normalize("https://youtu.be/abc"));
    }
}

public class YouTubeTagLineTests
{
    [Fact]
    public void ParsesJsonAndNa()
    {
        var parsed = YouTubeTagLine.Parse("abc\t[\"Foo Fighters\",\"live\"]");
        Assert.NotNull(parsed);
        Assert.Equal("abc", parsed.Value.Id);
        Assert.Equal(["Foo Fighters", "live"], parsed.Value.Tags);
        var empty = YouTubeTagLine.Parse("abc\tNA");
        Assert.NotNull(empty);
        Assert.Empty(empty.Value.Tags);
        Assert.Null(YouTubeTagLine.Parse("not a tag line"));
        Assert.True(YouTubeTagLine.IsPermanentFailure("ERROR: [youtube] abc: Video unavailable"));
        Assert.False(YouTubeTagLine.IsPermanentFailure("ERROR: unable to download webpage"));
    }
}

public class ScannerAndDetailTests
{
    [Fact]
    public void ScanIndexesInfoJsonAndSkipsHiddenAndNonVideo()
    {
        var root = TempRoot();
        var archive = Path.Combine(root, "archive");
        Directory.CreateDirectory(archive);
        var database = Path.Combine(root, "index.sqlite");
        try
        {
            var video = Path.Combine(archive, "clip.mp4");
            File.WriteAllText(video, "not a real video");
            File.WriteAllText(Path.Combine(archive, "clip.info.json"), """
                {
                  "id": "ddddddddddd",
                  "title": "Emerald Lecture",
                  "description": "He said \"quantum bananas\" while discussing parrot habitat.",
                  "channel": "Ada Lovelace",
                  "uploader": "Ada",
                  "upload_date": "20091025",
                  "duration": 212,
                  "view_count": 42,
                  "tags": ["physics"],
                  "categories": ["Education"],
                  "playlist_title": "Autumn Term",
                  "webpage_url": "https://www.youtube.com/watch?v=ddddddddddd",
                  "extractor_key": "Youtube"
                }
                """);
            File.WriteAllText(Path.Combine(archive, "clip.jpg"), "thumb");
            File.WriteAllText(Path.Combine(archive, "notes.txt"), "ignore me");
            var hidden = Path.Combine(archive, "secret.mp4");
            File.WriteAllText(hidden, "hidden video");
            File.SetAttributes(hidden, FileAttributes.Hidden);
            File.WriteAllText(Path.Combine(archive, ".dot.mp4"), "dot video");

            using var store = new LibraryStore(database);
            var summary = LibraryScanner.Scan(archive, includeSubfolders: true, store, new ScanSession());
            Assert.Equal(1, summary.VideosFound);
            Assert.Equal(1, summary.Updated);
            Assert.Equal(0, summary.Unchanged);
            Assert.Equal(0, summary.Removed);
            Assert.True(summary.Pruned);
            Assert.False(summary.Cancelled);
            Assert.Equal(1, store.Count());
            Assert.Equal(6, store.UserVersion);

            var row = Assert.Single(store.List("", SearchScope.All));
            Assert.Equal("clip.mp4", row.Filename);
            Assert.Equal("Emerald Lecture", row.Title);
            Assert.DoesNotContain("secret", row.Filename, StringComparison.OrdinalIgnoreCase);
            Assert.DoesNotContain("notes", row.Path, StringComparison.OrdinalIgnoreCase);

            var detail = store.Detail(row.Id);
            Assert.NotNull(detail);
            Assert.Equal("Emerald Lecture", detail.Title);
            Assert.Equal("Ada Lovelace", detail.Channel);
            Assert.Equal("Ada", detail.Uploader);
            Assert.Equal("20091025", detail.UploadDate);
            Assert.Equal(212, detail.Duration);
            Assert.Contains("quantum bananas", detail.VideoDescription, StringComparison.Ordinal);
            Assert.Equal(["physics", "Education"], detail.Tags);
            Assert.Equal("Autumn Term", detail.Playlist);
            Assert.Equal(42, detail.ViewCount);
            Assert.Equal("https://www.youtube.com/watch?v=ddddddddddd", detail.WebpageUrl);
            Assert.Equal("ddddddddddd", detail.VideoId);
            Assert.Equal("Youtube", detail.Extractor);
            Assert.True(detail.HasInfoJson);
            Assert.Equal("clip.mp4", detail.Filename);
            Assert.Equal("", detail.RelativeDirectory);
            Assert.EndsWith("clip.jpg", detail.ThumbnailPath);
            Assert.Equal(WatchStatus.Unwatched, detail.WatchStatus);
            Assert.False(detail.IsFavorite);

            Assert.True(File.Exists(video));
            Assert.True(File.Exists(Path.Combine(archive, "notes.txt")));
            Assert.True(File.Exists(hidden));
            Assert.True(File.Exists(Path.Combine(archive, ".dot.mp4")));

            var again = LibraryScanner.Scan(archive, includeSubfolders: true, store, new ScanSession());
            Assert.Equal(0, again.Updated);
            Assert.Equal(1, again.Unchanged);
            Assert.Equal(0, again.Removed);
            Assert.Equal(6, store.UserVersion);
        }
        finally
        {
            Delete(root);
        }
    }

    [Fact]
    public void CatalogRootIsStoredAndAWindowsPathDoesNotReplaceIt()
    {
        var root = TempRoot();
        var archive = Path.Combine(root, "archive");
        Directory.CreateDirectory(archive);
        var database = Path.Combine(root, "index.sqlite");
        try
        {
            File.WriteAllText(Path.Combine(archive, "clip.mp4"), "clip");
            File.WriteAllText(Path.Combine(archive, "clip.jpg"), "thumb");
            Directory.CreateDirectory(Path.Combine(archive, "Nested"));
            File.WriteAllText(Path.Combine(archive, "Nested", "Other.mkv"), "x");
            const string stored = "/Volumes/media/videos/youtube-dl";

            using var store = new LibraryStore(database);
            var summary = LibraryScanner.Scan(archive, true, store, new ScanSession(), stored);
            Assert.Equal(2, summary.VideosFound);
            Assert.True(summary.Pruned);
            var rows = store.List("", SearchScope.All);
            Assert.Equal(
                [stored + "/Nested/Other.mkv", stored + "/clip.mp4"],
                rows.Select(row => row.Path).OrderBy(path => path, StringComparer.Ordinal));
            var clip = store.Detail(rows.Single(row => row.Filename == "clip.mp4").Id);
            Assert.NotNull(clip);
            Assert.Equal(stored + "/clip.jpg", clip.ThumbnailPath);
            Assert.Equal("", clip.RelativeDirectory);
            var nested = store.Detail(rows.Single(row => row.Filename == "Other.mkv").Id);
            Assert.Equal("Nested", nested!.RelativeDirectory);
            Assert.Equal(stored, store.ScanInfo().RootPath);

            var again = LibraryScanner.Scan(archive, true, store, new ScanSession(), stored);
            Assert.Equal(0, again.Updated);
            Assert.Equal(2, again.Unchanged);
            Assert.Equal(0, again.Removed);

            File.Delete(Path.Combine(archive, "Nested", "Other.mkv"));
            var pruned = LibraryScanner.Scan(archive, true, store, new ScanSession(), stored);
            Assert.Equal(1, pruned.Removed);
            Assert.Equal([stored + "/clip.mp4"], store.List("", SearchScope.All).Select(row => row.Path));
            Assert.True(File.Exists(Path.Combine(archive, "clip.mp4")));
            Assert.True(File.Exists(Path.Combine(archive, "clip.jpg")));
        }
        finally
        {
            Delete(root);
        }
    }

    [Fact]
    public void CancelAndMissingFolderDoNotPrune()
    {
        var root = TempRoot();
        var archive = Path.Combine(root, "archive");
        Directory.CreateDirectory(archive);
        var database = Path.Combine(root, "index.sqlite");
        try
        {
            File.WriteAllText(Path.Combine(archive, "clip.mp4"), "clip");
            using var store = new LibraryStore(database);
            var indexed = LibraryScanner.Scan(archive, true, store, new ScanSession());
            Assert.Equal(1, indexed.VideosFound);
            Assert.NotNull(store.ScanInfo().FinishedAt);

            var session = new ScanSession();
            session.Cancel();
            var stopped = LibraryScanner.Scan(archive, true, store, session);
            Assert.True(stopped.Cancelled);
            Assert.False(stopped.Pruned);
            Assert.Equal(0, stopped.Removed);
            Assert.Equal(1, store.Count());
            Assert.True(File.Exists(Path.Combine(archive, "clip.mp4")));

            var missing = Path.Combine(root, "no-such-folder");
            var error = Assert.Throws<ScanError>(() => LibraryScanner.Scan(missing, true, store, new ScanSession()));
            Assert.Contains("no-such-folder", error.Message, StringComparison.OrdinalIgnoreCase);
            Assert.Equal(1, store.Count());
            Assert.False(Directory.Exists(missing));
        }
        finally
        {
            Delete(root);
        }
    }

    private static string TempRoot() =>
        Path.Combine(Path.GetTempPath(), "ytv-" + Guid.NewGuid().ToString("N"));

    private static void Delete(string path)
    {
        if (!Directory.Exists(path))
        {
            return;
        }

        foreach (var entry in Directory.EnumerateFileSystemEntries(path, "*", SearchOption.AllDirectories))
        {
            File.SetAttributes(entry, FileAttributes.Normal);
        }

        File.SetAttributes(path, FileAttributes.Normal);
        Directory.Delete(path, recursive: true);
    }
}

public class WatchFavoriteTests
{
    [Fact]
    public void WatchAndFavoriteRoundTripByIdAndPath()
    {
        var root = TempRoot();
        var archive = Path.Combine(root, "archive");
        Directory.CreateDirectory(archive);
        var database = Path.Combine(root, "index.sqlite");
        try
        {
            var clip = Path.Combine(archive, "Clip.mp4");
            var other = Path.Combine(archive, "Other.mp4");
            File.WriteAllText(clip, "clip");
            File.WriteAllText(other, "other");
            using var store = new LibraryStore(database);
            var summary = LibraryScanner.Scan(archive, true, store, new ScanSession());
            Assert.Equal(2, summary.VideosFound);

            var rows = store.List("", SearchScope.All);
            var clipRow = rows.Single(row => row.Filename == "Clip.mp4");
            var when = DateTime.UnixEpoch.AddSeconds(1_700_000_000);
            store.SetWatch(clipRow.Id, new WatchProgress(WatchStatus.InProgress, 42, when));
            store.SetFavorite(clipRow.Id, true);

            var detail = store.Detail(clipRow.Id);
            Assert.NotNull(detail);
            Assert.Equal(WatchStatus.InProgress, detail.WatchStatus);
            Assert.Equal(42, detail.WatchPosition);
            Assert.Equal(42, detail.ResumePosition);
            Assert.True(detail.IsFavorite);
            Assert.Equal(1, store.FavoriteCount());

            var listed = store.List("", SearchScope.All, favoritesOnly: true);
            Assert.Equal([clipRow.Id], listed.Select(row => row.Id));
            Assert.Equal(WatchStatus.InProgress, listed[0].WatchStatus);
            Assert.Equal(42, listed[0].WatchPosition);
            Assert.True(listed[0].IsFavorite);

            Assert.True(store.SetFavorite(clipRow.Path, false));
            Assert.Equal(0, store.FavoriteCount());
            Assert.False(store.Detail(clipRow.Id)!.IsFavorite);

            Assert.True(store.SetWatch(clipRow.Path, WatchRules.MarkWatched(when)));
            var watched = store.Detail(clipRow.Id);
            Assert.Equal(WatchStatus.Watched, watched!.WatchStatus);
            Assert.Equal(0, watched.PositionOrZero());
            Assert.Equal(0, watched.ResumePosition);

            Assert.False(store.SetWatch(clipRow.Path + ".missing", WatchRules.MarkUnwatched(when)));
            Assert.False(store.SetFavorite(Path.Combine(archive, "missing.mp4"), true));
            Assert.Equal(WatchStatus.Watched, store.Detail(clipRow.Id)!.WatchStatus);
            Assert.Equal(6, store.UserVersion);
            Assert.True(File.Exists(clip));
            Assert.True(File.Exists(other));
        }
        finally
        {
            Delete(root);
        }
    }

    private static string TempRoot() =>
        Path.Combine(Path.GetTempPath(), "ytv-" + Guid.NewGuid().ToString("N"));

    private static void Delete(string path)
    {
        if (Directory.Exists(path))
        {
            Directory.Delete(path, recursive: true);
        }
    }
}

public class CollectionTests
{
    [Fact]
    public void CoveredSingleWordIsDropped()
    {
        var root = TempRoot();
        var archive = Path.Combine(root, "archive");
        Directory.CreateDirectory(archive);
        var database = Path.Combine(root, "index.sqlite");
        try
        {
            foreach (var name in new[] { "One", "Two", "Three" })
            {
                File.WriteAllText(Path.Combine(archive, name + ".mp4"), "x");
                File.WriteAllText(Path.Combine(archive, name + ".info.json"), """
                    {"title":"Smashing Pumpkins Night","tags":["Pumpkins"],"id":"abcdefghijk"}
                    """);
            }

            using var store = new LibraryStore(database);
            var summary = LibraryScanner.Scan(archive, true, store, new ScanSession());
            Assert.Equal(3, summary.VideosFound);
            store.RefreshLocalTags();

            var collections = store.Collections();
            Assert.Contains(collections, collection => collection.Tag == "smashing pumpkins" && collection.Count == 3);
            Assert.DoesNotContain(collections, collection => collection.Tag == "pumpkins");
            Assert.Equal(6, store.UserVersion);

            var kept = store.List("", SearchScope.All)[0];
            store.SaveSubjectAssignments(
                [new SubjectAssignment(kept.Id, ["Smashing Pumpkins", "Music", "Official Video"])],
                [new SubjectCandidate(kept.Id, kept.Title, ["Pumpkins"], SubjectGrouping.Fingerprint(kept.Title, ["Pumpkins"]))]);
            store.SaveFetchedTags(kept.Id, []);
            store.RefreshLocalTags();
            var detail = store.Detail(kept.Id);
            Assert.Contains(detail!.Subjects, subject => subject.Tag == "smashing pumpkins");
            Assert.DoesNotContain(detail.Subjects, subject => subject.Tag == "music");
            // The saved fingerprint still matches the indexed Pumpkins tag, so this video is not sent again.
            Assert.DoesNotContain(store.SubjectQueue(10), candidate => candidate.Id == kept.Id);
            Assert.Equal(2, store.SubjectQueue(10).Count);
        }
        finally
        {
            Delete(root);
        }
    }

    [Fact]
    public void RefreshLeavesTagFetchInPlace()
    {
        var database = TempDatabase();
        try
        {
            using var store = new LibraryStore(database);
            store.Upsert(
            [
                new IndexedFile
                {
                    Path = "/tmp/bare.mp4",
                    Filename = "bare.mp4",
                    Title = "Bare",
                    WebpageUrl = "https://www.youtube.com/watch?v=aaaaaaaaaaa",
                    VideoId = "aaaaaaaaaaa",
                },
            ]);
            var id = store.VideoId("/tmp/bare.mp4");
            Assert.NotNull(id);
            Assert.Empty(store.SubjectQueue(10));
            store.SaveFetchedTags(id.Value, ["Smashing Pumpkins"]);
            Assert.Contains(store.SubjectQueue(10), candidate => candidate.Id == id && candidate.Tags.Contains("Smashing Pumpkins"));
            store.RefreshLocalTags();
            var after = store.SubjectQueue(10).Single(candidate => candidate.Id == id);
            Assert.Contains("Smashing Pumpkins", after.Tags);
            Assert.Equal(6, store.UserVersion);
        }
        finally
        {
            DeleteDatabase(database);
        }
    }

    private static string TempRoot() =>
        Path.Combine(Path.GetTempPath(), "ytv-" + Guid.NewGuid().ToString("N"));

    private static string TempDatabase() =>
        Path.Combine(Path.GetTempPath(), "ytv-" + Guid.NewGuid().ToString("N") + ".sqlite");

    private static void Delete(string path)
    {
        if (Directory.Exists(path))
        {
            Directory.Delete(path, recursive: true);
        }
    }

    private static void DeleteDatabase(string path)
    {
        foreach (var suffix in new[] { "", "-wal", "-shm" })
        {
            var side = path + suffix;
            if (File.Exists(side))
            {
                File.Delete(side);
            }
        }
    }
}

public class ContainerHeaderTests
{
    [Fact]
    public void MatroskaTagsStopBeforeTheCluster()
    {
        var path = Path.Combine(Path.GetTempPath(), "ytv-" + Guid.NewGuid().ToString("N") + ".mkv");
        try
        {
            File.WriteAllBytes(path, MatroskaFixture());
            var tags = ContainerTags.Read(path);
            Assert.Equal("edit_your_friends", tags.Artist);
            Assert.Equal("edit_your_friends", tags.Channel);
            Assert.Equal("20160223", tags.UploadDate);
            Assert.Equal("https://www.youtube.com/watch?v=yj_48w1pfIk", tags.WebpageUrl);
            Assert.Equal("Sad but true.", tags.VideoDescription);
            Assert.Equal("Expectations", tags.Title);
            Assert.Equal(212, tags.Duration ?? 0, precision: 3);
        }
        finally
        {
            if (File.Exists(path))
            {
                File.Delete(path);
            }
        }
    }

    [Fact]
    public void Mp4ArtistIsReadFromTheIlst()
    {
        var path = Path.Combine(Path.GetTempPath(), "ytv-" + Guid.NewGuid().ToString("N") + ".mp4");
        try
        {
            File.WriteAllBytes(path, Mp4Fixture("Smashing Pumpkins"));
            var tags = ContainerTags.Read(path);
            Assert.Equal("Smashing Pumpkins", tags.Artist);
            Assert.Equal("Smashing Pumpkins", tags.Channel);
            Assert.Equal(90, tags.Duration ?? 0, precision: 3);
        }
        finally
        {
            if (File.Exists(path))
            {
                File.Delete(path);
            }
        }
    }

    private static byte[] MatroskaFixture()
    {
        var tags = Ebml([0x12, 0x54, 0xC3, 0x67],
            Ebml([0x73, 0x73],
                Concat(
                    Simple("ARTIST", "edit_your_friends"),
                    Simple("DATE", "20160223"),
                    Simple("PURL", "https://www.youtube.com/watch?v=yj_48w1pfIk"),
                    Simple("DESCRIPTION", "Sad but true."),
                    Simple("TITLE", "Expectations"))));
        var info = Ebml([0x15, 0x49, 0xA9, 0x66],
            Concat(
                Ebml([0x2A, 0xD7, 0xB1], [0x0F, 0x42, 0x40]),
                EbmlFloat64([0x44, 0x89], 212_000)));
        var cluster = Ebml([0x1F, 0x43, 0xB6, 0x75], "ARTIST=not this"u8.ToArray());
        var segment = Ebml([0x18, 0x53, 0x80, 0x67], Concat(info, tags, cluster));
        var header = Ebml([0x1A, 0x45, 0xDF, 0xA3], []);
        return Concat(header, segment);
    }

    private static byte[] Simple(string name, string value) =>
        Ebml([0x67, 0xC8], Concat(Ebml([0x45, 0xA3], Encoding.UTF8.GetBytes(name)), Ebml([0x44, 0x87], Encoding.UTF8.GetBytes(value))));

    private static byte[] Ebml(byte[] id, byte[] payload) => Concat(id, EbmlSize(payload.Length), payload);

    private static byte[] EbmlFloat64(byte[] id, double value)
    {
        var bits = BitConverter.GetBytes(value);
        if (BitConverter.IsLittleEndian)
        {
            Array.Reverse(bits);
        }

        return Ebml(id, bits);
    }

    private static byte[] EbmlSize(int value)
    {
        if (value < 0x7F)
        {
            return [(byte)(0x80 | value)];
        }

        var raw = (ushort)(0x4000 | value);
        return [(byte)(raw >> 8), (byte)(raw & 0xFF)];
    }

    private static byte[] Mp4Fixture(string artist)
    {
        static byte[] Atom(byte[] type, byte[] payload)
        {
            var size = (uint)(8 + payload.Length);
            var data = new byte[8 + payload.Length];
            data[0] = (byte)(size >> 24);
            data[1] = (byte)(size >> 16);
            data[2] = (byte)(size >> 8);
            data[3] = (byte)size;
            type.CopyTo(data, 4);
            payload.CopyTo(data, 8);
            return data;
        }

        static byte[] FourCc(string text) => Encoding.ASCII.GetBytes(text);

        var text = Encoding.UTF8.GetBytes(artist);
        var dataPayload = new byte[8 + text.Length];
        text.CopyTo(dataPayload, 8);
        var dataAtom = Atom(FourCc("data"), dataPayload);
        var art = Atom([0xA9, 0x41, 0x52, 0x54], dataAtom);
        var ilst = Atom(FourCc("ilst"), art);
        var metaPayload = new byte[4 + ilst.Length];
        ilst.CopyTo(metaPayload, 4);
        var meta = Atom(FourCc("meta"), metaPayload);
        var udta = Atom(FourCc("udta"), meta);
        var movieHeader = new byte[4 + 8 + 4 + 4];
        movieHeader[12] = 0x00;
        movieHeader[13] = 0x00;
        movieHeader[14] = 0x03;
        movieHeader[15] = 0xE8;
        movieHeader[16] = 0x00;
        movieHeader[17] = 0x01;
        movieHeader[18] = 0x5F;
        movieHeader[19] = 0x90;
        var mvhd = Atom(FourCc("mvhd"), movieHeader);
        var moov = Atom(FourCc("moov"), Concat(mvhd, udta));
        var mdat = Atom(FourCc("mdat"), Enumerable.Repeat((byte)0xAB, 32).ToArray());
        var ftyp = Atom(FourCc("ftyp"), FourCc("mp42"));
        return Concat(ftyp, mdat, moov);
    }

    private static byte[] Concat(params byte[][] parts)
    {
        var result = new byte[parts.Sum(part => part.Length)];
        var offset = 0;
        foreach (var part in parts)
        {
            part.CopyTo(result, offset);
            offset += part.Length;
        }

        return result;
    }
}

public class SubjectGroupingTests
{
    [Fact]
    public void FingerprintIgnoresTagOrderAndDropsGenericNames()
    {
        var band = SubjectGrouping.Fingerprint("Tonight", ["Smashing Pumpkins", "music"]);
        Assert.Equal(band, SubjectGrouping.Fingerprint("Tonight", ["music", "Smashing Pumpkins"]));
        Assert.NotEqual(band, SubjectGrouping.Fingerprint("Tonight", ["Smashing Pumpkins", "Billy Corgan"]));
        Assert.Null(SubjectGrouping.Subject("Music"));
        Assert.Null(SubjectGrouping.Subject("Official Video"));
        Assert.Equal("smashing pumpkins", SubjectGrouping.Subject("Smashing Pumpkins")?.Key);
    }

    [Fact]
    public async Task RequestSendsTitleAndTagsWithoutTheKey()
    {
        var video = new SubjectCandidate(12, "Tonight, Tonight", ["Smashing Pumpkins", "music", "https://example.com/a"], "abc");
        using var request = SubjectGrouping.CreateRequest([video], ["Billy Corgan"], "secret-key");
        Assert.Equal(SubjectGrouping.Endpoint, request.RequestUri!.AbsoluteUri);
        Assert.Equal("Bearer", request.Headers.Authorization!.Scheme);
        Assert.Equal("secret-key", request.Headers.Authorization.Parameter);
        var body = await request.Content!.ReadAsStringAsync();
        Assert.DoesNotContain("secret-key", body);
        using var document = JsonDocument.Parse(body);
        var json = document.RootElement;
        Assert.Equal("grok-4.3", json.GetProperty("model").GetString());
        Assert.False(json.GetProperty("store").GetBoolean());
        Assert.Equal("none", json.GetProperty("reasoning").GetProperty("effort").GetString());
        var user = json.GetProperty("input")[1].GetProperty("content").GetString();
        Assert.NotNull(user);
        Assert.Contains("Tonight, Tonight", user, StringComparison.Ordinal);
        Assert.Contains("Smashing Pumpkins", user, StringComparison.Ordinal);
        Assert.Contains("music", user, StringComparison.Ordinal);
        Assert.Contains("Billy Corgan", user, StringComparison.Ordinal);
        Assert.DoesNotContain("https://example.com", user, StringComparison.Ordinal);
        Assert.DoesNotContain("abc", user, StringComparison.Ordinal);
    }

    [Fact]
    public void EmptyReplyDefersAndUnreadableRepliesShrinkTheBatch()
    {
        Assert.Empty(SubjectGrouping.ReadAssignments("{}"u8.ToArray()));
        Assert.Empty(SubjectGrouping.ReadAssignments("not json"u8.ToArray()));

        var body = """
            {"output":[
              {"type":"reasoning","encrypted_content":"hidden"},
              {"type":"message","content":[{"type":"output_text","text":"{\"assignments\":[{\"id\":7,\"subjects\":[\"Smashing Pumpkins\"]}]}"}]}
            ]}
            """;
        var text = SubjectGrouping.OutputText(Encoding.UTF8.GetBytes(body));
        Assert.NotNull(text);
        Assert.Equal([7L], SubjectGrouping.Assignments(text).Select(row => row.Id));
        Assert.Equal(["Smashing Pumpkins"], SubjectGrouping.Assignments(text).Single().Subjects);

        var direct = """{"output_text":"{\"assignments\":[{\"id\":3,\"subjects\":[\"Tesla\"]}]}"}""";
        Assert.Equal([3L], SubjectGrouping.ReadAssignments(Encoding.UTF8.GetBytes(direct)).Select(row => row.Id));

        var watermarked = "{\"assign\u200Bments\":[{\"id\":4,\"subjects\":[\"Radiohead\"]}]}";
        Assert.Equal(["Radiohead"], SubjectGrouping.Assignments(watermarked).Single().Subjects);
        Assert.Equal([11L], SubjectGrouping.Assignments("""[{"id":"11","subjects":["Aphex Twin"]}]""").Select(row => row.Id));

        var run = new GroupingRun(32);
        var batch = Enumerable.Range(1, 32).Select(id => (long)id).ToArray();
        Assert.Equal(GroupingRun.Step.Retry, run.Record(batch, 0, false));
        Assert.Equal(32, run.Limit);
        Assert.Equal(GroupingRun.Step.Retry, run.Record(batch, 0, false));
        Assert.Equal(16, run.Limit);
        Assert.Empty(run.Deferred);
        Assert.Equal(GroupingRun.Step.Retry, run.Record([8], 0, false));
        Assert.DoesNotContain(8L, run.Deferred);
        Assert.Equal(GroupingRun.Step.Retry, run.Record([8], 0, false));
        Assert.Contains(8L, run.Deferred);
        Assert.Equal(32, run.Limit);
        Assert.Equal(GroupingRun.Step.Retry, run.Record(batch, 0, true));
        Assert.Equal(32, run.Limit);
        Assert.Equal(GroupingRun.Step.Advance, run.Record([8], 1, false));
        Assert.Equal(
            "Subjects saved for videos whose YouTube tags are in. 1 video could not be grouped and will be tried again next time. The rest are grouped after their tags arrive.",
            SubjectGrouping.FinishedNote(10, 40, 1));
        Assert.Equal("Subjects saved.", SubjectGrouping.FinishedNote(40, 40, 0));
    }
}

file static class DetailPosition
{
    public static double PositionOrZero(this VideoDetail detail) => detail.WatchPosition;
}
