namespace YouTubeDLViewer;

public sealed partial class LibrarySession
{
    /// <summary>The open library. Null while no server is connected.</summary>
    public RemoteIndex? Server => _store;

    public DateTime? LastScan => _lastScan;

    /// <summary>Selects one video. Filters are cleared so the list can show it.</summary>
    public async Task ShowVideo(long id)
    {
        SelectOnly(id);
        ShowEntireLibrary();
        await ReloadNow();
    }
}
