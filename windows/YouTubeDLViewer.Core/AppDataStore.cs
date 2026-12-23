using System.Globalization;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace YouTubeDLViewer;

public sealed record AppDataCopy(int Copied, int Kept);

public sealed class AppDataCatalog
{
    [JsonPropertyName("libraries")]
    public List<Entry> Libraries { get; set; } = [];

    [JsonPropertyName("version")]
    public int Version { get; set; }

    public sealed class Entry
    {
        [JsonPropertyName("archivePath")]
        public string ArchivePath { get; set; } = "";

        [JsonPropertyName("database")]
        public string Database { get; set; } = "";

        [JsonPropertyName("playbackURL")]
        public string? PlaybackURL { get; set; }
    }
}

/// <summary>
/// Where the video index and watch state are stored.
/// The chosen folder is the root. Index files live in <c>libraries/</c> inside it.
/// </summary>
public static class AppDataStore
{
    public const string FolderName = "YouTubeDLViewer";
    public const string LibrariesName = "libraries";
    public const string CatalogName = "catalog.json";

    public const string UnavailableMessage =
        "The app data folder is unavailable. Connect the drive that holds the shared index, or choose another folder in Settings.";

    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        WriteIndented = true,
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
        PropertyNameCaseInsensitive = true,
        DefaultIgnoreCondition = JsonIgnoreCondition.Never,
    };

    public static string DefaultRoot()
    {
        var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        return Path.Combine(local, FolderName);
    }

    public static string LibrariesDirectory(string root, bool createRoot)
    {
        if (createRoot)
        {
            Directory.CreateDirectory(root);
        }
        else if (!Directory.Exists(root))
        {
            // A missing network path must not be created. A local folder at that path
            // would hide the share when it mounts.
            throw new StoreError(UnavailableMessage);
        }

        var directory = Path.Combine(root, LibrariesName);
        Directory.CreateDirectory(directory);
        return directory;
    }

    public static string DatabasePath(string archivePath, string root, bool createRoot)
    {
        var directory = LibrariesDirectory(root, createRoot);
        return Path.Combine(directory, LibraryPath.DatabaseFileName(archivePath));
    }

    /// <summary>
    /// Copy indexes the destination does not already have. A file already in the destination stays.
    /// Sidecars are copied only when they are non-empty. A copy onto a network folder is taken off WAL.
    /// </summary>
    public static AppDataCopy CopyMissingLibraries(string sourceRoot, string destinationRoot)
    {
        var source = Path.Combine(sourceRoot, LibrariesName);
        var destination = LibrariesDirectory(destinationRoot, createRoot: true);
        if (SameFolder(source, destination) || !Directory.Exists(source))
        {
            return new AppDataCopy(0, 0);
        }

        var copied = 0;
        var kept = 0;
        foreach (var from in Directory.EnumerateFiles(source, "*.sqlite"))
        {
            var name = Path.GetFileName(from);
            var to = Path.Combine(destination, name);
            if (File.Exists(to))
            {
                kept++;
                continue;
            }

            File.Copy(from, to);
            foreach (var suffix in new[] { "-wal", "-shm" })
            {
                var sideFrom = from + suffix;
                var sideTo = to + suffix;
                if (!File.Exists(sideFrom) || File.Exists(sideTo))
                {
                    continue;
                }

                if (new FileInfo(sideFrom).Length <= 0)
                {
                    continue;
                }

                File.Copy(sideFrom, sideTo);
            }

            if (!IndexDatabase.VolumeIsLocal(to))
            {
                IndexDatabase.ConvertToRollbackJournalIfNeeded(to);
            }

            copied++;
        }

        return new AppDataCopy(copied, kept);
    }

    /// <summary>
    /// Remember which archive an index file belongs to. A newer catalog is left alone.
    /// Pass <paramref name="updatePlaybackURL"/> when this PC knows the share address.
    /// Other writes leave an existing playback address in place.
    /// </summary>
    public static void Record(
        string archivePath,
        string root,
        bool createRoot,
        string? playbackURL = null,
        bool updatePlaybackURL = false)
    {
        var directory = LibrariesDirectory(root, createRoot);
        var file = Path.Combine(directory, CatalogName);
        AppDataCatalog catalog;
        if (File.Exists(file))
        {
            catalog = JsonSerializer.Deserialize<AppDataCatalog>(File.ReadAllBytes(file), JsonOptions)
                ?? throw new StoreError("The catalog could not be read.");
            if (catalog.Version > 1)
            {
                return;
            }
        }
        else
        {
            catalog = new AppDataCatalog { Version = 1 };
        }

        catalog.Libraries ??= [];
        var path = LibraryPath.Normalize(archivePath);
        var database = LibraryPath.DatabaseFileName(path);
        var index = catalog.Libraries.FindIndex(entry => entry.Database == database || entry.ArchivePath == path);
        var existing = index >= 0 ? catalog.Libraries[index] : null;
        var playback = updatePlaybackURL ? playbackURL : existing?.PlaybackURL;
        var entry = new AppDataCatalog.Entry
        {
            ArchivePath = path,
            Database = database,
            PlaybackURL = playback,
        };
        if (index >= 0)
        {
            catalog.Libraries[index] = entry;
        }
        else
        {
            catalog.Libraries.Add(entry);
        }

        catalog.Version = catalog.Version == 0 ? 1 : catalog.Version;
        catalog.Libraries.Sort((a, b) => string.CompareOrdinal(a.ArchivePath, b.ArchivePath));
        var temporary = Path.Combine(directory, "catalog.json.tmp");
        File.WriteAllBytes(temporary, JsonSerializer.SerializeToUtf8Bytes(catalog, JsonOptions));
        if (File.Exists(file))
        {
            File.Replace(temporary, file, destinationBackupFileName: null);
        }
        else
        {
            File.Move(temporary, file);
        }
    }

    /// <summary>The catalog written beside the indexes. Null when this folder has no catalog yet.</summary>
    public static AppDataCatalog? LoadCatalog(string root)
    {
        var file = Path.Combine(root, LibrariesName, CatalogName);
        if (!File.Exists(file))
        {
            return null;
        }

        return JsonSerializer.Deserialize<AppDataCatalog>(File.ReadAllBytes(file), JsonOptions);
    }

    /// <summary>Catalog entries whose archive folder name matches the folder opened on this PC.</summary>
    public static IReadOnlyList<AppDataCatalog.Entry> Archives(string folderName, AppDataCatalog catalog)
    {
        var trimmed = folderName.Trim();
        if (trimmed.Length == 0)
        {
            return [];
        }

        return catalog.Libraries.Where(entry =>
        {
            var folder = LibraryPath.FolderName(entry.ArchivePath);
            return string.Compare(
                folder,
                trimmed,
                CultureInfo.CurrentCulture,
                CompareOptions.IgnoreCase | CompareOptions.IgnoreNonSpace) == 0;
        }).ToList();
    }

    private static bool SameFolder(string left, string right) =>
        string.Equals(LibraryPath.Normalize(left), LibraryPath.Normalize(right), StringComparison.OrdinalIgnoreCase);
}
