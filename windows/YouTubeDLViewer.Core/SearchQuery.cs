using System.Text;
using System.Text.RegularExpressions;

namespace YouTubeDLViewer;

public enum SearchScope
{
    All,
    Filename,
    Metadata,
}

public static partial class SearchQuery
{
    /// <summary>
    /// Builds an FTS5 MATCH expression. Empty input returns null so the caller lists everything.
    /// A bare YouTube id or URL searches that id exactly. Other text is an AND of prefix terms.
    /// </summary>
    public static string? MatchExpression(string raw, SearchScope scope)
    {
        var trimmed = raw.Trim();
        if (trimmed.Length == 0)
        {
            return null;
        }

        if (!trimmed.Any(char.IsWhiteSpace))
        {
            var videoId = YoutubeId(trimmed) ?? BareVideoId(trimmed);
            if (videoId != null)
            {
                return QuoteExact(videoId);
            }
        }

        var tokens = Tokenize(trimmed);
        if (tokens.Count == 0)
        {
            return null;
        }

        return string.Join(" AND ", tokens.Select(token => Scoped(token, scope)));
    }

    public static string? YoutubeId(string text)
    {
        var lowered = text.ToLowerInvariant();
        if (!lowered.Contains("youtube.com", StringComparison.Ordinal)
            && !lowered.Contains("youtu.be", StringComparison.Ordinal)
            && !lowered.Contains("youtube-nocookie.com", StringComparison.Ordinal))
        {
            return null;
        }

        foreach (var pattern in YoutubePatterns)
        {
            var match = pattern.Match(text);
            if (match.Success)
            {
                return match.Groups[1].Value;
            }
        }

        return null;
    }

    private static readonly Regex[] YoutubePatterns =
    [
        YoutubeShort(),
        YoutubePath(),
        YoutubeQuery(),
    ];

    [GeneratedRegex(@"youtu\.be/([0-9A-Za-z_-]{11})", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex YoutubeShort();

    [GeneratedRegex(@"youtube(?:-nocookie)?\.com/(?:shorts|embed|live|v)/([0-9A-Za-z_-]{11})", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex YoutubePath();

    [GeneratedRegex(@"[?&]v=([0-9A-Za-z_-]{11})", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex YoutubeQuery();

    [GeneratedRegex("^[0-9A-Za-z_-]{11}$", RegexOptions.CultureInvariant)]
    private static partial Regex BareIdPattern();

    private static string? BareVideoId(string text) =>
        BareIdPattern().IsMatch(text) ? text : null;

    private readonly record struct Token(string Text, bool Phrase);

    private static List<Token> Tokenize(string raw)
    {
        var tokens = new List<Token>();
        var current = new StringBuilder();
        var inQuotes = false;

        void FlushWord()
        {
            var text = current.ToString().Trim();
            if (text.Length > 0)
            {
                tokens.Add(new Token(text, false));
            }

            current.Clear();
        }

        foreach (var character in raw)
        {
            if (character == '"')
            {
                if (inQuotes)
                {
                    var text = current.ToString().Trim();
                    if (text.Length > 0)
                    {
                        tokens.Add(new Token(text, true));
                    }

                    current.Clear();
                    inQuotes = false;
                }
                else
                {
                    FlushWord();
                    inQuotes = true;
                }

                continue;
            }

            if (char.IsWhiteSpace(character) && !inQuotes)
            {
                FlushWord();
                continue;
            }

            current.Append(character);
        }

        if (inQuotes)
        {
            var text = current.ToString().Trim();
            if (text.Length > 0)
            {
                tokens.Add(new Token(text, true));
            }
        }
        else
        {
            FlushWord();
        }

        return tokens;
    }

    private static string Scoped(Token token, SearchScope scope)
    {
        var rendered = Render(token);
        switch (scope)
        {
            case SearchScope.Filename:
                return "filename : " + rendered;
            case SearchScope.Metadata:
                string[] columns = ["title", "uploader", "channel", "description", "tags", "video_id", "playlist", "upload_date"];
                return "(" + string.Join(" OR ", columns.Select(column => column + " : " + rendered)) + ")";
            default:
                return rendered;
        }
    }

    private static string Render(Token token)
    {
        var escaped = token.Text.Replace("\"", "\"\"", StringComparison.Ordinal);
        return token.Phrase ? "\"" + escaped + "\"" : "\"" + escaped + "\"*";
    }

    private static string QuoteExact(string text) =>
        "\"" + text.Replace("\"", "\"\"", StringComparison.Ordinal) + "\"";
}
