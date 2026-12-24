using System.Text.Json;

namespace YouTubeDLViewer;

/// <summary>
/// The last list read from one index. It lives on this PC and is never copied back to the share.
/// </summary>
public sealed class StartupSnapshot
{
    public IndexRevision Revision { get; set; } = new(0, 0, 0, 0, 0, 0, 0, 0, 0);

    public long DatabaseSize { get; set; }

    public List<VideoListRow> Rows { get; set; } = [];

    public List<VideoCollection> Collections { get; set; } = [];

    public ScanInfo Scan { get; set; } = new(null, null);

    public bool Matches(IndexRevision revision, long databaseSize) =>
        Revision == revision && DatabaseSize == databaseSize;

    /// <summary>
    /// Rows for the opening view. Null when a search or a collection is active, because those need the index.
    /// </summary>
    public IReadOnlyList<VideoListRow>? DisplayedRows(
        WatchFilter watch,
        bool favoritesOnly,
        bool recentOnly,
        bool searching,
        string? collection)
    {
        if (searching || collection != null)
        {
            return null;
        }

        return (Rows ?? []).Where(row =>
        {
            if (favoritesOnly && !row.IsFavorite)
            {
                return false;
            }

            if (recentOnly && row.ViewedAt <= 0)
            {
                return false;
            }

            return watch switch
            {
                WatchFilter.Unfinished => row.WatchStatus != WatchStatus.Watched,
                WatchFilter.InProgress => row.WatchStatus == WatchStatus.InProgress,
                WatchFilter.Watched => row.WatchStatus == WatchStatus.Watched,
                _ => true,
            };
        }).ToList();
    }
}

/// <summary>
/// Local copy of the last library list, so a remote index does not have to be read in full on every launch.
/// The folder is under LocalAppData, not in the shared app-data folder.
/// </summary>
public static class StartupCache
{
    private static readonly object Gate = new();

    public static string CacheRoot() => Path.Combine(AppDataStore.DefaultRoot(), "startup");

    public static long? ByteSize(string path)
    {
        try
        {
            return File.Exists(path) ? new FileInfo(path).Length : null;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return null;
        }
    }

    public static StartupSnapshot? Load(string databasePath, string? root = null)
    {
        try
        {
            var file = SnapshotFile(databasePath, root ?? CacheRoot());
            if (!File.Exists(file))
            {
                return null;
            }

            return JsonSerializer.Deserialize<StartupSnapshot>(File.ReadAllBytes(file));
        }
        catch (Exception ex) when (ex is IOException or JsonException or UnauthorizedAccessException)
        {
            return null;
        }
    }

    public static void Write(StartupSnapshot snapshot, string databasePath, string? root = null)
    {
        lock (Gate)
        {
            var directory = Folder(databasePath, root ?? CacheRoot());
            Directory.CreateDirectory(directory);
            var file = Path.Combine(directory, "snapshot.json");
            var temporary = Path.Combine(directory, "snapshot.json.tmp");
            try
            {
                File.WriteAllBytes(temporary, JsonSerializer.SerializeToUtf8Bytes(snapshot));
                File.Move(temporary, file, overwrite: true);
            }
            catch
            {
                if (File.Exists(temporary))
                {
                    try
                    {
                        File.Delete(temporary);
                    }
                    catch (IOException)
                    {
                    }
                }

                throw;
            }
        }
    }

    /// <summary>Saves in order, so an older list cannot replace a newer one. A write error is ignored.</summary>
    public static void Save(StartupSnapshot snapshot, string databasePath, string? root = null)
    {
        try
        {
            Write(snapshot, databasePath, root);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException)
        {
        }
    }

    /// <summary>The parent of the database file exists, is a directory, and can be read.</summary>
    public static bool DirectoryIsReachable(string databasePath)
    {
        var parent = Path.GetDirectoryName(databasePath);
        if (string.IsNullOrEmpty(parent) || !Directory.Exists(parent))
        {
            return false;
        }

        try
        {
            using var entries = Directory.EnumerateFileSystemEntries(parent).GetEnumerator();
            _ = entries.MoveNext();
            return true;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return false;
        }
    }

    private static string SnapshotFile(string databasePath, string root) =>
        Path.Combine(Folder(databasePath, root), "snapshot.json");

    private static string Folder(string databasePath, string root) =>
        Path.Combine(root, LibraryPath.Sha256Hex(LibraryPath.Normalize(databasePath)));
}
