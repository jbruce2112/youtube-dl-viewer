using System.Text;

namespace YouTubeDLViewer;

public sealed class ScanError : Exception
{
    public ScanError(string path)
        : base("Can't read the archive folder at " + path + ".")
    {
        Path = path;
    }

    public string Path { get; }
}

internal static class VideoFiles
{
    /// <summary>Audio-only downloads stay out of the list. The file bytes of the picture are never read.</summary>
    internal static readonly HashSet<string> Extensions = new(StringComparer.OrdinalIgnoreCase)
    {
        "mp4", "m4v", "mkv", "webm", "mov", "avi", "flv", "wmv",
        "mpeg", "mpg", "ts", "m2ts", "mts", "ogv", "3gp", "3g2",
    };

    internal static bool Matches(string path)
    {
        var extension = Path.GetExtension(path);
        if (extension.Length <= 1)
        {
            return false;
        }

        return Extensions.Contains(extension[1..]);
    }
}

public static class LibraryScanner
{
    private const int BatchSize = 40;
    private const long MaxInfoJsonBytes = 8_000_000;
    private const int MaxDescriptionBytes = 1_000_000;

    /// <summary>
    /// <paramref name="storedRoot"/> is the archive path written into the index.
    /// Leave it null to store this PC's path. A catalog library passes the Mac archive path
    /// so a rescan updates the same rows instead of pruning them.
    /// </summary>
    public static ScanSummary Scan(
        string root,
        bool includeSubfolders,
        LibraryStore store,
        ScanSession session,
        string? storedRoot = null,
        Action<ScanProgress>? progress = null)
    {
        var readRoot = LibraryPath.Normalize(root);
        var indexRoot = LibraryPath.Normalize(storedRoot ?? readRoot);
        EnsureReadable(root, readRoot);
        if (session.IsCancelled)
        {
            return new ScanSummary(0, 0, 0, 0, 0, false, true);
        }

        store.UpdateRoot(indexRoot);
        var existing = store.Fingerprints();
        var ioErrors = 0;
        var pending = new List<IndexedFile>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        var seenEntries = 0;
        var videosFound = 0;
        var updated = 0;
        var unchanged = 0;
        var currentFile = "";
        var lastReport = DateTime.MinValue;

        void Report(bool force = false, bool wroteRows = false)
        {
            var now = DateTime.UtcNow;
            if (!force && !wroteRows && (now - lastReport).TotalSeconds < 0.25 && seenEntries % 80 != 0)
            {
                return;
            }

            lastReport = now;
            progress?.Invoke(new ScanProgress(
                seenEntries,
                videosFound,
                updated + pending.Count,
                unchanged,
                currentFile,
                wroteRows));
        }

        void Flush()
        {
            if (pending.Count == 0)
            {
                return;
            }

            var batch = pending.ToArray();
            pending.Clear();
            store.Upsert(batch);
            updated += batch.Length;
            Report(force: true, wroteRows: true);
        }

        void Consume(FileInfo file)
        {
            seenEntries++;
            currentFile = file.Name;
            if (session.IsCancelled)
            {
                return;
            }

            if (!VideoFiles.Matches(file.FullName))
            {
                Report();
                return;
            }

            string path;
            if (storedRoot != null)
            {
                var mapped = LibraryPath.IndexedPath(file.FullName, readRoot, indexRoot);
                if (mapped == null)
                {
                    ioErrors++;
                    Report();
                    return;
                }

                path = mapped;
            }
            else
            {
                path = LibraryPath.Normalize(file.FullName);
            }

            seen.Add(path);
            videosFound++;
            long fileSize;
            double fileMTime;
            try
            {
                fileSize = file.Length;
                fileMTime = UnixTime(file.LastWriteTimeUtc);
            }
            catch (IOException)
            {
                ioErrors++;
                Report();
                return;
            }
            catch (UnauthorizedAccessException)
            {
                ioErrors++;
                Report();
                return;
            }

            var sidecars = SidecarStats.Read(file.FullName);
            var fingerprint = new FileFingerprint(
                fileSize,
                fileMTime,
                sidecars.InfoMTime,
                sidecars.InfoSize,
                ContainerTags.MetadataVersion);
            if (existing.TryGetValue(path, out var previous) && Same(previous, fingerprint))
            {
                unchanged++;
                Report();
                return;
            }

            string? IndexPath(string raw)
            {
                if (storedRoot != null)
                {
                    return LibraryPath.IndexedPath(raw, readRoot, indexRoot);
                }

                return LibraryPath.Normalize(raw);
            }

            pending.Add(MakeIndexedFile(file.FullName, path, indexRoot, fileSize, fileMTime, sidecars, IndexPath));
            if (pending.Count >= BatchSize)
            {
                Flush();
            }
            else
            {
                Report();
            }
        }

        void Walk(string directory, bool isRoot)
        {
            List<FileSystemInfo> children;
            try
            {
                children = new DirectoryInfo(directory).EnumerateFileSystemInfos().ToList();
            }
            catch (UnauthorizedAccessException)
            {
                if (isRoot)
                {
                    throw new ScanError(readRoot);
                }

                ioErrors++;
                return;
            }
            catch (IOException)
            {
                if (isRoot)
                {
                    throw new ScanError(readRoot);
                }

                ioErrors++;
                return;
            }

            foreach (var info in children)
            {
                if (session.IsCancelled)
                {
                    return;
                }

                if (IsHidden(info))
                {
                    continue;
                }

                if ((info.Attributes & FileAttributes.Directory) != 0)
                {
                    seenEntries++;
                    currentFile = info.Name;
                    var link = (info.Attributes & FileAttributes.ReparsePoint) != 0;
                    if (includeSubfolders && !link)
                    {
                        Walk(info.FullName, isRoot: false);
                        if (session.IsCancelled)
                        {
                            return;
                        }
                    }

                    if (includeSubfolders)
                    {
                        Report();
                    }

                    continue;
                }

                if (info is FileInfo file)
                {
                    Consume(file);
                }
            }
        }

        Walk(root, isRoot: true);

        // Keep rows already parsed if the scan was stopped. Prune only after a full pass,
        // so a cancelled or partial read cannot wipe the index.
        Flush();
        var cancelled = session.IsCancelled;
        Report(force: true);
        var removed = 0;
        var pruned = false;
        if (!cancelled && ioErrors == 0)
        {
            removed = store.Prune(seen);
            pruned = true;
            store.MarkFinished(indexRoot, DateTime.UtcNow);
        }
        else if (!cancelled)
        {
            store.MarkFinished(indexRoot, DateTime.UtcNow);
        }

        return new ScanSummary(videosFound, updated, unchanged, removed, ioErrors, pruned, cancelled);
    }

    private static void EnsureReadable(string path, string display)
    {
        if (!Directory.Exists(path))
        {
            throw new ScanError(display);
        }

        try
        {
            using var enumerator = Directory.EnumerateFileSystemEntries(path).GetEnumerator();
            _ = enumerator.MoveNext();
        }
        catch (UnauthorizedAccessException)
        {
            throw new ScanError(display);
        }
        catch (IOException)
        {
            throw new ScanError(display);
        }
    }

    private static bool IsHidden(FileSystemInfo info)
    {
        if (info.Name.Length > 0 && info.Name[0] == '.')
        {
            return true;
        }

        try
        {
            return (info.Attributes & FileAttributes.Hidden) != 0;
        }
        catch (IOException)
        {
            return false;
        }
        catch (UnauthorizedAccessException)
        {
            return false;
        }
    }

    private readonly struct SidecarStats
    {
        public double InfoMTime { get; init; }

        public long InfoSize { get; init; }

        public string? JsonPath { get; init; }

        public long JsonSize { get; init; }

        public string? DescriptionPath { get; init; }

        public string? ThumbnailPath { get; init; }

        public static SidecarStats Read(string videoPath)
        {
            var directory = Path.GetDirectoryName(videoPath) ?? "";
            var baseName = Path.GetFileNameWithoutExtension(videoPath);
            var basePath = Path.Combine(directory, baseName);
            string[] jsonCandidates = [basePath + ".info.json", videoPath + ".info.json"];
            string? jsonPath = null;
            FileStat? jsonStat = null;
            foreach (var candidate in jsonCandidates)
            {
                if (TryStat(candidate) is FileStat stat)
                {
                    jsonPath = candidate;
                    jsonStat = stat;
                    break;
                }
            }

            var descriptionPath = basePath + ".description";
            var descriptionStat = TryStat(descriptionPath);
            string? thumbnailPath = null;
            foreach (var extension in new[] { ".jpg", ".jpeg", ".png", ".webp" })
            {
                var candidate = basePath + extension;
                if (TryStat(candidate) != null)
                {
                    thumbnailPath = candidate;
                    break;
                }
            }

            var infoMTime = Math.Max(jsonStat?.MTime ?? 0, descriptionStat?.MTime ?? 0);
            var infoSize = (jsonStat?.Size ?? 0) + (descriptionStat?.Size ?? 0);
            return new SidecarStats
            {
                InfoMTime = infoMTime,
                InfoSize = infoSize,
                JsonPath = jsonPath,
                JsonSize = jsonStat?.Size ?? 0,
                DescriptionPath = descriptionStat == null ? null : descriptionPath,
                ThumbnailPath = thumbnailPath,
            };
        }
    }

    private readonly struct FileStat(double mtime, long size)
    {
        public double MTime { get; } = mtime;

        public long Size { get; } = size;
    }

    private static FileStat? TryStat(string path)
    {
        try
        {
            var info = new FileInfo(path);
            if (!info.Exists || (info.Attributes & FileAttributes.Directory) != 0)
            {
                return null;
            }

            return new FileStat(UnixTime(info.LastWriteTimeUtc), info.Length);
        }
        catch (IOException)
        {
            return null;
        }
        catch (UnauthorizedAccessException)
        {
            return null;
        }
    }

    private static IndexedFile MakeIndexedFile(
        string localPath,
        string path,
        string rootPath,
        long fileSize,
        double fileMTime,
        SidecarStats sidecars,
        Func<string, string?> indexPath)
    {
        var filename = Path.GetFileName(localPath);
        ParsedMetadata? parsed = null;
        if (sidecars.JsonPath != null && sidecars.JsonSize > 0 && sidecars.JsonSize <= MaxInfoJsonBytes)
        {
            try
            {
                parsed = Metadata.Parse(File.ReadAllBytes(sidecars.JsonPath));
            }
            catch (IOException)
            {
                parsed = null;
            }
            catch (UnauthorizedAccessException)
            {
                parsed = null;
            }
        }

        var container = ContainerTags.Read(localPath);
        var about = parsed?.VideoDescription ?? "";
        if (about.Length == 0 && sidecars.DescriptionPath != null && ReadText(sidecars.DescriptionPath, MaxDescriptionBytes) is string text)
        {
            about = text.Length <= Metadata.MaxDescriptionCharacters
                ? text
                : text[..Metadata.MaxDescriptionCharacters];
        }

        if (about.Length == 0 && container.VideoDescription != null)
        {
            about = container.VideoDescription;
        }

        var videoId = parsed?.VideoId
            ?? Metadata.VideoId(filename)
            ?? (container.WebpageUrl is string page ? SearchQuery.YoutubeId(page) : null);
        var webpage = Nonempty(parsed?.WebpageUrl) ?? container.WebpageUrl;
        if (webpage == null && videoId != null && Metadata.IsYouTubeExtractor(parsed?.Extractor))
        {
            webpage = "https://www.youtube.com/watch?v=" + videoId;
        }

        return new IndexedFile
        {
            Path = path,
            Filename = filename,
            RelativeDirectory = LibraryPath.RelativeDirectory(path, rootPath),
            Title = Nonempty(parsed?.Title) ?? Nonempty(container.Title) ?? Metadata.TitleFromFilename(filename),
            Ext = Extension(localPath),
            FileSize = fileSize,
            FileMTime = fileMTime,
            InfoMTime = sidecars.InfoMTime,
            InfoSize = sidecars.InfoSize,
            Duration = parsed?.Duration ?? container.Duration,
            Uploader = Nonempty(parsed?.Uploader) ?? Nonempty(container.Artist) ?? "",
            Channel = Nonempty(parsed?.Channel) ?? Nonempty(container.Channel) ?? Nonempty(container.Artist) ?? "",
            UploadDate = parsed?.UploadDate ?? container.UploadDate,
            VideoDescription = about,
            VideoId = videoId,
            WebpageUrl = webpage,
            Extractor = parsed?.Extractor,
            Tags = parsed?.Tags ?? [],
            Playlist = parsed?.Playlist ?? "",
            ViewCount = parsed?.ViewCount,
            ThumbnailPath = sidecars.ThumbnailPath == null ? null : indexPath(sidecars.ThumbnailPath),
            HasInfoJson = parsed != null,
            MetadataVersion = ContainerTags.MetadataVersion,
        };
    }

    private static string? Nonempty(string? text)
    {
        if (text == null)
        {
            return null;
        }

        var trimmed = text.Trim();
        return trimmed.Length == 0 ? null : trimmed;
    }

    private static string? ReadText(string path, int maxBytes)
    {
        try
        {
            var info = new FileInfo(path);
            if (!info.Exists || info.Length > maxBytes)
            {
                return null;
            }

            var data = File.ReadAllBytes(path);
            if (data.Length > maxBytes)
            {
                return null;
            }

            try
            {
                return new UTF8Encoding(encoderShouldEmitUTF8Identifier: false, throwOnInvalidBytes: true).GetString(data);
            }
            catch (DecoderFallbackException)
            {
                return Encoding.Latin1.GetString(data);
            }
        }
        catch (IOException)
        {
            return null;
        }
        catch (UnauthorizedAccessException)
        {
            return null;
        }
    }

    private static bool Same(FileFingerprint left, FileFingerprint right) =>
        left.MetadataVersion == right.MetadataVersion
        && left.FileSize == right.FileSize
        && left.InfoSize == right.InfoSize
        && Math.Abs(left.FileMTime - right.FileMTime) < 0.001
        && Math.Abs(left.InfoMTime - right.InfoMTime) < 0.001;

    private static string Extension(string path)
    {
        var extension = Path.GetExtension(path);
        return extension.Length <= 1 ? "" : extension[1..].ToLowerInvariant();
    }

    private static double UnixTime(DateTime time)
    {
        var utc = time.Kind switch
        {
            DateTimeKind.Local => time.ToUniversalTime(),
            DateTimeKind.Utc => time,
            _ => DateTime.SpecifyKind(time, DateTimeKind.Utc),
        };
        return (utc - DateTime.UnixEpoch).TotalSeconds;
    }
}
