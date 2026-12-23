using System.Text;

namespace YouTubeDLViewer;

public sealed record TopicTag(string Key, string Name);

/// <summary>Subjects used to build collections. A tag is a normalized phrase, not a channel.</summary>
public static class TopicTags
{
    public const int MinimumCollectionSize = 3;

    /// <summary>A tag on more of the library than this is too broad to be a collection.</summary>
    public const double MaximumFraction = 0.20;

    /// <summary>
    /// Words and title phrases worth grouping on. Description text is capped so a long synopsis cannot flood the index.
    /// </summary>
    public static IReadOnlyList<TopicTag> Derived(string title, string description)
    {
        var tags = new List<TopicTag>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        void Add(string key)
        {
            if (!seen.Add(key))
            {
                return;
            }

            tags.Add(new TopicTag(key, TitleCase(key)));
        }

        var titleWords = Tokens(title);
        var phrases = Bigrams(titleWords);
        var covered = new HashSet<string>(StringComparer.Ordinal);
        foreach (var phrase in phrases)
        {
            foreach (var word in phrase.Split(' '))
            {
                covered.Add(word);
            }
        }

        foreach (var word in ContentWords(titleWords).Take(10))
        {
            if (!covered.Contains(word))
            {
                Add(word);
            }
        }

        foreach (var phrase in phrases.Take(6))
        {
            Add(phrase);
        }

        var about = description.Length <= 4_000 ? description : description[..4_000];
        foreach (var word in ContentWords(Tokens(about)).Take(12))
        {
            Add(word);
        }

        return tags;
    }

    /// <summary>A stored or fetched tag. Empty, tiny, and URL values are dropped.</summary>
    public static TopicTag? Normalize(string raw)
    {
        var collapsed = string.Join(' ', raw.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries)).Trim();
        if (collapsed.Length < 3 || collapsed.Length > 80)
        {
            return null;
        }

        var key = collapsed.ToLowerInvariant();
        if (key.StartsWith("http://", StringComparison.Ordinal) || key.StartsWith("https://", StringComparison.Ordinal))
        {
            return null;
        }

        if (Stopwords.Contains(key))
        {
            return null;
        }

        if (!key.Any(char.IsLetter))
        {
            return null;
        }

        return new TopicTag(key, collapsed);
    }

    public static IReadOnlyList<TopicTag> StoredTags(string text)
    {
        var tags = new List<TopicTag>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var line in text.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
        {
            var tag = Normalize(line);
            if (tag == null || !seen.Add(tag.Key))
            {
                continue;
            }

            tags.Add(tag);
        }

        return tags;
    }

    private static List<string> Tokens(string text)
    {
        var words = new List<string>();
        var current = new StringBuilder();
        foreach (var rune in text.ToLowerInvariant().EnumerateRunes())
        {
            if (Rune.IsLetter(rune) || Rune.IsNumber(rune) || rune.Value == '\'')
            {
                current.Append(rune);
            }
            else if (current.Length > 0)
            {
                words.Add(current.ToString().Replace("'", "", StringComparison.Ordinal));
                current.Clear();
            }
        }

        if (current.Length > 0)
        {
            words.Add(current.ToString().Replace("'", "", StringComparison.Ordinal));
        }

        return words;
    }

    private static IEnumerable<string> ContentWords(IEnumerable<string> tokens) => tokens.Where(IsContent);

    /// <summary>Pairs of content words that sat next to each other, with no stopword between them.</summary>
    private static List<string> Bigrams(IReadOnlyList<string> tokens)
    {
        var phrases = new List<string>();
        string? previous = null;
        foreach (var token in tokens)
        {
            if (IsContent(token))
            {
                if (previous != null)
                {
                    phrases.Add(previous + " " + token);
                }

                previous = token;
            }
            else
            {
                previous = null;
            }
        }

        return phrases;
    }

    private static bool IsContent(string word) =>
        word.Length >= 3 && word.Length <= 30 && word.Any(char.IsLetter) && !Stopwords.Contains(word);

    private static string TitleCase(string key)
    {
        var parts = key.Split(' ');
        for (var i = 0; i < parts.Length; i++)
        {
            var word = parts[i];
            if (word.Length == 0)
            {
                continue;
            }

            parts[i] = char.ToUpperInvariant(word[0]) + word[1..];
        }

        return string.Join(' ', parts);
    }

    private static readonly HashSet<string> Stopwords = new(StringComparer.Ordinal)
    {
        "the", "and", "for", "with", "that", "this", "from", "your", "you", "are", "was", "were", "been",
        "have", "has", "had", "not", "but", "its", "it's", "his", "her", "she", "him", "they", "them",
        "their", "what", "when", "where", "who", "why", "how", "all", "any", "can", "could", "would",
        "should", "will", "just", "than", "then", "into", "out", "off", "over", "under", "about", "after",
        "before", "because", "while", "there", "here", "also", "more", "most", "some", "such", "only",
        "other", "our", "ours", "yours", "a", "an", "of", "to", "in", "on", "at", "by", "or", "as",
        "is", "it", "be", "if", "we", "he", "my", "me", "do", "did", "does", "so", "no", "yes", "up",
        "official", "video", "videos", "youtube", "hd", "uhd", "lyric", "lyrics", "audio", "remix",
        "show", "shows", "one", "two", "three", "four", "five", "time", "times", "like",
        "first", "second", "last", "bit", "bits", "thing", "things", "really", "very",
        "best", "free", "day", "days", "life", "love", "good", "great", "little", "still",
        "even", "much", "need", "want", "look", "back", "man", "men", "guy", "guys",
        "song", "songs", "make", "made", "know", "people", "world", "year", "years",
        "trailer", "subscribe", "channel", "watch", "full", "part", "episode", "episodes", "live",
        "feat", "featuring", "versus", "intro", "outro", "new", "now", "get", "got", "let", "lets",
        "www", "com", "http", "https", "html", "amp",
    };
}
