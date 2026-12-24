using System.Security.Cryptography;
using System.Text;

namespace YouTubeDLViewer;

/// <summary>
/// Path identity for the shared index. Mac archive paths stay slash-separated.
/// On Windows, both separators count and comparison is case-insensitive.
/// A Windows path is never hashed in place of the catalog's Mac archive path.
/// </summary>
public static class LibraryPath
{
    public static string Normalize(string path)
    {
        if (string.IsNullOrWhiteSpace(path))
        {
            return "";
        }

        path = path.Trim();
        if (IsWindowsStyle(path))
        {
            return NormalizeWindows(path);
        }

        if (path.StartsWith('/'))
        {
            return NormalizePosix(path);
        }

        return NormalizeWindows(path);
    }

    public static string Sha256Hex(string text)
    {
        var hash = SHA256.HashData(Encoding.UTF8.GetBytes(text));
        return Convert.ToHexString(hash).ToLowerInvariant();
    }

    public static string DatabaseFileName(string rootPath) => Sha256Hex(Normalize(rootPath)) + ".sqlite";

    /// <summary>
    /// Directory of <paramref name="filePath"/> relative to <paramref name="rootPath"/>.
    /// Empty when the file is in the root or outside it.
    /// </summary>
    public static string RelativeDirectory(string filePath, string rootPath)
    {
        return RelativePath(Parent(filePath), rootPath) ?? "";
    }

    /// <summary>
    /// Path of a file relative to a root, including the filename, using <c>/</c>.
    /// Null when the file is outside that root.
    /// </summary>
    public static string? RelativePath(string filePath, string rootPath)
    {
        if (!TryRelativeSegments(filePath, rootPath, out var relative))
        {
            return null;
        }

        return string.Join('/', relative);
    }

    /// <summary>
    /// Archive path stored in the shared index for a file read under <paramref name="readRoot"/>.
    /// The index keeps the Mac path when <paramref name="storedRoot"/> is that archive.
    /// </summary>
    public static string? IndexedPath(string localPath, string readRoot, string storedRoot)
    {
        if (!TryRelativeSegments(localPath, readRoot, out var relative))
        {
            return null;
        }

        return JoinUnder(Normalize(storedRoot), relative);
    }

    /// <summary>File to open on this PC for a path stored in the index.</summary>
    public static string? LocalPath(string storedPath, string storedRoot, string localRoot)
    {
        if (!TryRelativeSegments(storedPath, storedRoot, out var relative))
        {
            return null;
        }

        return JoinUnder(Normalize(localRoot), relative);
    }

    public static string FolderName(string path)
    {
        var segments = Segments(Normalize(path));
        return segments.Length == 0 ? "" : segments[^1];
    }

    private static bool TryRelativeSegments(string filePath, string rootPath, out string[] relative)
    {
        relative = [];
        var file = Normalize(filePath);
        var root = Normalize(rootPath);
        if (file.Length == 0 || root.Length == 0)
        {
            return false;
        }

        if (IsWindowsStyle(file) != IsWindowsStyle(root))
        {
            return false;
        }

        var fileSegments = Segments(file);
        var rootSegments = Segments(root);
        if (fileSegments.Length < rootSegments.Length)
        {
            return false;
        }

        for (var i = 0; i < rootSegments.Length; i++)
        {
            if (!fileSegments[i].Equals(rootSegments[i], StringComparison.OrdinalIgnoreCase))
            {
                return false;
            }
        }

        relative = fileSegments[rootSegments.Length..];
        return true;
    }

    private static string JoinUnder(string normalizedRoot, string[] relative)
    {
        if (relative.Length == 0)
        {
            return normalizedRoot;
        }

        if (IsWindowsStyle(normalizedRoot))
        {
            var separator = normalizedRoot.EndsWith('\\') ? "" : "\\";
            return normalizedRoot + separator + string.Join('\\', relative);
        }

        var slash = normalizedRoot.EndsWith('/') ? "" : "/";
        return normalizedRoot + slash + string.Join('/', relative);
    }

    private static string Parent(string path)
    {
        var normalized = Normalize(path);
        var segments = Segments(normalized);
        if (IsWindowsStyle(normalized))
        {
            if (segments.Length <= 1)
            {
                return normalized;
            }

            return JoinWindows(segments[..^1]);
        }

        if (segments.Length <= 1)
        {
            return "/";
        }

        return "/" + string.Join('/', segments[..^1]);
    }

    private static string JoinWindows(string[] segments)
    {
        if (segments.Length == 0)
        {
            return "";
        }

        if (segments[0].Length == 2 && segments[0][1] == ':')
        {
            if (segments.Length == 1)
            {
                return segments[0] + "\\";
            }

            return segments[0] + "\\" + string.Join('\\', segments.Skip(1));
        }

        return "\\\\" + string.Join('\\', segments);
    }

    private static string[] Segments(string normalized)
    {
        if (normalized.StartsWith(@"\\", StringComparison.Ordinal))
        {
            return normalized.TrimStart('\\').Split('\\', StringSplitOptions.RemoveEmptyEntries);
        }

        if (normalized.Length >= 2 && normalized[1] == ':')
        {
            var rest = normalized.Length > 2 ? normalized[2..] : "";
            var parts = rest.Split('\\', StringSplitOptions.RemoveEmptyEntries);
            var all = new string[parts.Length + 1];
            all[0] = normalized[..2];
            parts.CopyTo(all, 1);
            return all;
        }

        return normalized.Split('/', StringSplitOptions.RemoveEmptyEntries);
    }

    private static bool IsWindowsStyle(string path)
    {
        if (path.StartsWith(@"\\", StringComparison.Ordinal) || path.StartsWith("//", StringComparison.Ordinal))
        {
            return true;
        }

        return path.Length >= 2 && char.IsLetter(path[0]) && path[1] == ':';
    }

    private static string NormalizePosix(string path)
    {
        var stack = new List<string>();
        foreach (var part in path.Split('/'))
        {
            if (part.Length == 0 || part == ".")
            {
                continue;
            }

            if (part == "..")
            {
                if (stack.Count > 0)
                {
                    stack.RemoveAt(stack.Count - 1);
                }

                continue;
            }

            stack.Add(part);
        }

        var normalized = "/" + string.Join('/', stack);
        if (normalized.StartsWith("/private/var/", StringComparison.Ordinal) || normalized == "/private/var")
        {
            normalized = normalized["/private".Length..];
        }
        else if (normalized.StartsWith("/private/tmp/", StringComparison.Ordinal) || normalized == "/private/tmp")
        {
            normalized = normalized["/private".Length..];
        }

        return normalized;
    }

    private static string NormalizeWindows(string path)
    {
        if (path.Length == 2 && path[1] == ':')
        {
            path += "\\";
        }

        var full = Path.GetFullPath(path);
        if (full.StartsWith(@"\\?\UNC\", StringComparison.OrdinalIgnoreCase))
        {
            full = @"\\" + full[8..];
        }
        else if (full.StartsWith(@"\\?\", StringComparison.Ordinal))
        {
            full = full[4..];
        }

        // Keep the drive root ("D:\") and drop every other trailing separator.
        if (full.Length > 3)
        {
            full = full.TrimEnd('\\', '/');
        }

        return full;
    }
}
