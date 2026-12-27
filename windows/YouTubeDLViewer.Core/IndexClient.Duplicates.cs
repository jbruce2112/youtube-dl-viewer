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

    /// <summary>
    /// Remembers on the server that each of <paramref name="ids"/> is a different video than each of <paramref name="others"/>, or forgets it.
    /// </summary>
    public Task<DuplicateReport> DismissDuplicates(IReadOnlyList<long> ids, IReadOnlyList<long> others, bool dismissed) =>
        Send<DuplicateReport>(HttpMethod.Put, "duplicates/different", new DuplicateDismissal(ids, others, dismissed));

    /// <summary>The files of every marked copy.</summary>
    public Task<DuplicateFileList> DuplicateFiles() => Get<DuplicateFileList>("duplicates/files");

    /// <summary>Tells the server where the archive is on the machine that holds it, for the paths in the list.</summary>
    public Task<DuplicateFileList> SetArchiveFolder(string folder) =>
        Send<DuplicateFileList>(HttpMethod.Put, "duplicates/folder", new DuplicateFolder(folder));

    public Task<MediaReadingStatus> MediaReading() => Get<MediaReadingStatus>("stats");
}

file sealed record DuplicateMarks(IReadOnlyList<long> Ids, bool Marked);

file sealed record DuplicateDismissal(IReadOnlyList<long> Ids, IReadOnlyList<long> Others, bool Dismissed);

file sealed record DuplicateFolder(string Folder);
