using System.Text.Json;

namespace YouTubeDLViewer;

/// <summary>
/// Choices that belong to this PC. The shared index and catalog never store them.
/// </summary>
public sealed class AppSettings
{
    public string? VideoFolder { get; set; }

    /// <summary>Empty means the index on this PC, under LocalAppData. The app no longer opens that folder.</summary>
    public string? AppDataRoot { get; set; }

    public string? IndexServerURL { get; set; }

    /// <summary>Shared with the index server. It is not written into the catalog.</summary>
    public string? IndexServerToken { get; set; }

    public string? DatabaseName { get; set; }
    public string? StoredRoot { get; set; }
    public bool IncludeSubfolders { get; set; } = true;
    public string Layout { get; set; } = "list";
    public string WatchFilter { get; set; } = "All";
    public string SearchScope { get; set; } = "All";
    public bool FavoritesOnly { get; set; }
    public bool RecentOnly { get; set; }
    public double PlayerHeight { get; set; } = 360;

    /// <summary>Width of the picture-in-picture window. 480 until the user resizes it.</summary>
    public double PipWidth { get; set; } = 480;
    public string? SmbUser { get; set; }
    public string? SmbArchive { get; set; }

    public static string FilePath =>
        Path.Combine(AppDataStore.DefaultRoot(), "windows-settings.json");

    public static AppSettings Load()
    {
        try
        {
            if (!File.Exists(FilePath))
            {
                return new AppSettings();
            }

            return JsonSerializer.Deserialize<AppSettings>(File.ReadAllBytes(FilePath)) ?? new AppSettings();
        }
        catch (Exception ex) when (ex is IOException or JsonException or UnauthorizedAccessException)
        {
            return new AppSettings();
        }
    }

    public void Save()
    {
        Directory.CreateDirectory(AppDataStore.DefaultRoot());
        var json = JsonSerializer.SerializeToUtf8Bytes(this, new JsonSerializerOptions { WriteIndented = true });
        var temporary = FilePath + ".tmp";
        File.WriteAllBytes(temporary, json);
        File.Move(temporary, FilePath, overwrite: true);
    }
}
