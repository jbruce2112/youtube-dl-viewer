namespace YouTubeDLViewer;

public sealed partial class RemoteIndex
{
    public async Task<DuplicateReport> Duplicates()
    {
        try
        {
            return await Get<DuplicateReport>("duplicates").ConfigureAwait(false);
        }
        catch (StoreError ex) when (ex.Message == "That index request is not available.")
        {
            throw new StoreError("This index server is older than the app. Update it to review duplicates.");
        }
    }

    /// <summary>Marks copies the user plans to delete, or clears the marks. No file is touched.</summary>
    public Task<DuplicateReport> MarkDuplicates(IReadOnlyList<long> ids, bool marked) =>
        Send<DuplicateReport>(HttpMethod.Put, "duplicates/marks", new DuplicateMarks(ids, marked));

    /// <summary>The files of every marked copy.</summary>
    public Task<DuplicateFileList> DuplicateFiles() => Get<DuplicateFileList>("duplicates/files");

    /// <summary>Tells the server where the archive is on the machine that holds it, for the paths in the list.</summary>
    public Task<DuplicateFileList> SetArchiveFolder(string folder) =>
        Send<DuplicateFileList>(HttpMethod.Put, "duplicates/folder", new DuplicateFolder(folder));

    public Task<MediaReadingStatus> MediaReading() => Get<MediaReadingStatus>("stats");
}

file sealed record DuplicateMarks(IReadOnlyList<long> Ids, bool Marked);

file sealed record DuplicateFolder(string Folder);
