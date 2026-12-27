using System.Globalization;
using System.Text.Json.Serialization;

namespace YouTubeDLViewer;

/// <summary>The libraries on the server.</summary>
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

/// <summary>Where this app keeps its settings and the list it shows at startup.</summary>
public static class AppDataStore
{
    public const string FolderName = "YouTubeDLViewer";

    public static string DefaultRoot()
    {
        var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        return Path.Combine(local, FolderName);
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
}
