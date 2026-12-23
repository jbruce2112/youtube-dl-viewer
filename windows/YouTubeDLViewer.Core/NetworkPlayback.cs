using System.Text;

namespace YouTubeDLViewer;

/// <summary>
/// An <c>smb://</c> address for a file in the archive. Credentials stay in libVLC options, never in the URL.
/// </summary>
public static class NetworkPlayback
{
    /// <summary>One second. libVLC's usual network buffer.</summary>
    public const string NetworkCachingOption = ":network-caching=1000";

    /// <summary>A third of a second. A share on the local network does not need a longer buffer.</summary>
    public const string ShareCachingOption = ":network-caching=300";

    /// <summary>32 MB, in kibibytes.</summary>
    public const string SharePrefetchOption = ":prefetch-buffer-size=32768";

    /// <summary>
    /// <c>smb://server/share/archive</c> plus a relative file.
    /// A username or password pasted into the root is dropped.
    /// </summary>
    public static string? Url(string archiveRoot, string relativePath) =>
        Located(archiveRoot, relativePath, resolveHost: false);

    /// <summary>
    /// The address libVLC opens. <c>HOST._smb._tcp.local</c> becomes <c>HOST.local</c>.
    /// The catalog string is not rewritten.
    /// </summary>
    public static string? PlaybackUrl(string archiveRoot, string relativePath) =>
        Located(archiveRoot, relativePath, resolveHost: true);

    /// <summary>A saved share wins. Otherwise the catalog address is used. Anything that is not <c>smb://</c> is ignored.</summary>
    public static string? PlaybackRoot(string? saved, string? catalog)
    {
        if (saved != null && CanonicalRoot(saved) is string savedRoot)
        {
            return savedRoot;
        }

        if (catalog != null && CanonicalRoot(catalog) is string catalogRoot)
        {
            return catalogRoot;
        }

        return null;
    }

    /// <summary>The archive root with no user, password, or trailing slash.</summary>
    public static string? CanonicalRoot(string raw)
    {
        var url = Url(raw, "");
        if (url == null)
        {
            return null;
        }

        while (url.EndsWith('/'))
        {
            url = url[..^1];
        }

        return url;
    }

    /// <summary>libVLC reads these as media options. The password stays out of the URL.</summary>
    public static IReadOnlyList<string> CredentialOptions(string username, string password)
    {
        var options = new List<string>();
        if (OptionValue(username) is string user)
        {
            options.Add(":smb-user=" + user);
        }

        if (OptionValue(password) is string pass)
        {
            options.Add(":smb-pwd=" + pass);
        }

        return options;
    }

    /// <summary>
    /// <c>//user@host/share</c> mounted at <paramref name="mountPoint"/> becomes an <c>smb://</c> archive root.
    /// A username or password in the mount is dropped.
    /// </summary>
    public static string? ArchiveUrl(string mountSource, string mountPoint, string archivePath)
    {
        var source = mountSource.Trim();
        if (!source.StartsWith("//", StringComparison.Ordinal))
        {
            return null;
        }

        source = source[2..];
        var slash = source.IndexOf('/');
        if (slash < 0)
        {
            return null;
        }

        var hostPart = source[..slash];
        var share = source[(slash + 1)..];
        if (share.Length == 0)
        {
            return null;
        }

        var at = hostPart.Split('@');
        var host = at.Length == 0 ? "" : at[^1];
        if (host.Length == 0 || host.Contains(':'))
        {
            return null;
        }

        var relative = LibraryPath.RelativePath(archivePath, mountPoint);
        if (relative == null)
        {
            return null;
        }

        var path = "/" + share;
        if (path.Length > 1 && path.EndsWith('/'))
        {
            path = path[..^1];
        }

        if (relative.Length > 0)
        {
            path += "/" + relative;
        }

        return CanonicalRoot("smb://" + host + path);
    }

    private static string? Located(string archiveRoot, string relativePath, bool resolveHost)
    {
        var trimmed = archiveRoot.Trim().Replace(" ", "%20", StringComparison.Ordinal);
        if (!TrySplitSmb(trimmed, out var host, out var path))
        {
            return null;
        }

        if (resolveHost)
        {
            host = ResolvableHost(host);
        }

        if (path.Length > 1 && path.EndsWith('/'))
        {
            path = path[..^1];
        }

        var extra = string.Join(
            '/',
            relativePath.Split('/', StringSplitOptions.RemoveEmptyEntries).Select(EncodeSegment));
        if (extra.Length > 0)
        {
            if (path.Length == 0)
            {
                path = "/";
            }

            path += "/" + extra;
        }

        if (path.Length == 0)
        {
            path = "/";
        }

        if (!path.StartsWith('/'))
        {
            path = "/" + path;
        }

        return "smb://" + host + path;
    }

    private static bool TrySplitSmb(string raw, out string host, out string path)
    {
        host = "";
        path = "";
        const string prefix = "smb://";
        if (!raw.StartsWith(prefix, StringComparison.OrdinalIgnoreCase))
        {
            return false;
        }

        var rest = raw[prefix.Length..];
        if (rest.Length == 0)
        {
            return false;
        }

        var slash = rest.IndexOf('/');
        var authority = slash >= 0 ? rest[..slash] : rest;
        path = slash >= 0 ? rest[slash..] : "";
        if (authority.Length == 0)
        {
            return false;
        }

        var at = authority.LastIndexOf('@');
        host = at >= 0 ? authority[(at + 1)..] : authority;
        return host.Length > 0;
    }

    /// <summary>
    /// <c>HOST._smb._tcp.local</c> is how the Mac records the server. That form does not resolve. <c>HOST.local</c> does.
    /// </summary>
    private static string ResolvableHost(string host)
    {
        const string marker = "._smb._tcp.local";
        if (!host.EndsWith(marker, StringComparison.OrdinalIgnoreCase))
        {
            return host;
        }

        var name = host[..^marker.Length];
        return name.Length == 0 ? host : name + ".local";
    }

    private static string? OptionValue(string raw)
    {
        var text = new StringBuilder();
        foreach (var scalar in raw)
        {
            if (scalar >= ' ' && scalar != '\u007F')
            {
                text.Append(scalar);
            }
        }

        var trimmed = text.ToString().Trim();
        return trimmed.Length == 0 ? null : trimmed;
    }

    private static string EncodeSegment(string segment)
    {
        var encoded = new StringBuilder();
        foreach (var value in Encoding.UTF8.GetBytes(segment))
        {
            if (IsUnreserved(value))
            {
                encoded.Append((char)value);
            }
            else
            {
                encoded.Append('%');
                encoded.Append(value.ToString("X2"));
            }
        }

        return encoded.ToString();
    }

    private static bool IsUnreserved(byte value) =>
        value is (>= (byte)'A' and <= (byte)'Z')
            or (>= (byte)'a' and <= (byte)'z')
            or (>= (byte)'0' and <= (byte)'9')
            or (byte)'-'
            or (byte)'.'
            or (byte)'_'
            or (byte)'~';
}
