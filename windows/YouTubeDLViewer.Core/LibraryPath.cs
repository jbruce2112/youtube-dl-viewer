using System.Security.Cryptography;
using System.Text;

namespace YouTubeDLViewer;

/// <summary>
/// Paths from the server stay slash-separated. On Windows, both separators count and comparison is case-insensitive.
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
