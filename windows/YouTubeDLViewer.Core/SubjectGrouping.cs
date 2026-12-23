using System.Globalization;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace YouTubeDLViewer;

/// <summary>
/// One batch of videos for the xAI Responses API. The app sends the request.
/// The key is an <c>Authorization: Bearer</c> header and is never written to the index.
/// </summary>
public static class SubjectGrouping
{
    public const string Model = "grok-4.3";
    public const int BatchSize = 32;
    public const string Endpoint = "https://api.grok.com/v1/responses";

    public static string Fingerprint(string title, IReadOnlyList<string> tags)
    {
        var keys = new SortedSet<string>(StringComparer.Ordinal);
        foreach (var tag in tags)
        {
            var normalized = TopicTags.Normalize(tag);
            if (normalized != null)
            {
                keys.Add(normalized.Key);
            }
        }

        var text = Collapse(title) + "\n" + string.Join('\n', keys);
        var digest = SHA256.HashData(Encoding.UTF8.GetBytes(text));
        return Convert.ToHexString(digest).ToLowerInvariant();
    }

    /// <summary>A subject name worth storing. Generic leftovers such as "music" or "official video" are dropped.</summary>
    public static TopicTag? Subject(string raw)
    {
        var tag = TopicTags.Normalize(raw);
        if (tag == null)
        {
            return null;
        }

        var words = tag.Key.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        if (!words.Any(word => !GenericWords.Contains(word)))
        {
            return null;
        }

        return tag;
    }

    public static byte[] RequestBody(IReadOnlyList<SubjectCandidate> videos, IReadOnlyList<string> existingSubjects)
    {
        var payload = new JsonObject
        {
            ["model"] = Model,
            ["store"] = false,
            ["reasoning"] = new JsonObject { ["effort"] = "none" },
            ["max_output_tokens"] = 8192,
            ["input"] = new JsonArray
            {
                new JsonObject { ["role"] = "system", ["content"] = SystemPrompt },
                new JsonObject { ["role"] = "user", ["content"] = UserPrompt(videos, existingSubjects) },
            },
            ["text"] = new JsonObject
            {
                ["format"] = new JsonObject
                {
                    ["type"] = "json_schema",
                    ["name"] = "subject_assignments",
                    ["schema"] = AssignmentSchema(),
                },
            },
        };
        return Encoding.UTF8.GetBytes(payload.ToJsonString(JsonOptions));
    }

    /// <summary>Builds the Responses API call. The caller sends it. The key stays out of the body and out of SQLite.</summary>
    public static HttpRequestMessage CreateRequest(
        IReadOnlyList<SubjectCandidate> videos,
        IReadOnlyList<string> existingSubjects,
        string apiKey)
    {
        var request = new HttpRequestMessage(HttpMethod.Post, Endpoint);
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);
        var content = new ByteArrayContent(RequestBody(videos, existingSubjects));
        content.Headers.ContentType = new MediaTypeHeaderValue("application/json");
        request.Content = content;
        return request;
    }

    /// <summary>Assignments from a response body. An empty or unreadable reply is an empty list so the batch can be retried.</summary>
    public static IReadOnlyList<SubjectAssignment> ReadAssignments(byte[] data)
    {
        var text = OutputText(data);
        return text == null ? [] : Assignments(text);
    }

    /// <summary>Text from a Responses API body. Accepts <c>output_text</c> and <c>output[].content[].text</c>.</summary>
    public static string? OutputText(byte[] data)
    {
        try
        {
            using var document = JsonDocument.Parse(data);
            if (document.RootElement.ValueKind != JsonValueKind.Object)
            {
                return null;
            }

            var json = document.RootElement;
            if (json.TryGetProperty("output_text", out var direct) && direct.ValueKind == JsonValueKind.String)
            {
                var text = direct.GetString();
                if (!string.IsNullOrEmpty(text))
                {
                    return text;
                }
            }

            if (!json.TryGetProperty("output", out var output) || output.ValueKind != JsonValueKind.Array)
            {
                return null;
            }

            var parts = new List<string>();
            foreach (var item in output.EnumerateArray())
            {
                if (item.ValueKind != JsonValueKind.Object)
                {
                    continue;
                }

                var type = item.TryGetProperty("type", out var typeValue) && typeValue.ValueKind == JsonValueKind.String
                    ? typeValue.GetString()
                    : null;
                if ((type == "output_text" || type == "text")
                    && item.TryGetProperty("text", out var itemText)
                    && itemText.ValueKind == JsonValueKind.String
                    && itemText.GetString() is string directText
                    && directText.Length > 0)
                {
                    parts.Add(directText);
                    continue;
                }

                var role = item.TryGetProperty("role", out var roleValue) && roleValue.ValueKind == JsonValueKind.String
                    ? roleValue.GetString()
                    : null;
                if (type != "message" && type != null && role != "assistant")
                {
                    continue;
                }

                if (!item.TryGetProperty("content", out var content))
                {
                    continue;
                }

                if (content.ValueKind == JsonValueKind.String && content.GetString() is string contentText && contentText.Length > 0)
                {
                    parts.Add(contentText);
                }
                else if (content.ValueKind == JsonValueKind.Array)
                {
                    foreach (var block in content.EnumerateArray())
                    {
                        if (block.ValueKind == JsonValueKind.Object && TextBlock(block) is string blockText)
                        {
                            parts.Add(blockText);
                        }
                    }
                }
            }

            if (parts.Count == 0)
            {
                return null;
            }

            return string.Concat(parts);
        }
        catch (JsonException)
        {
            return null;
        }
    }

    public static IReadOnlyList<SubjectAssignment> Assignments(string text)
    {
        var cleaned = StripInvisibles(StripFence(text.Trim()));
        var parsed = AssignmentRows(cleaned);
        if (parsed != null)
        {
            return parsed;
        }

        var start = cleaned.IndexOf('{');
        var end = cleaned.LastIndexOf('}');
        if (start < 0 || end < 0 || start >= end)
        {
            return [];
        }

        return AssignmentRows(cleaned[start..(end + 1)]) ?? [];
    }

    /// <summary>Note shown when a grouping pass ends. A few unreadable replies do not discard the videos already saved.</summary>
    public static string? FinishedNote(int assigned, int total, int deferred)
    {
        string retry;
        if (deferred <= 0)
        {
            retry = "";
        }
        else if (deferred == 1)
        {
            retry = " 1 video could not be grouped and will be tried again next time.";
        }
        else
        {
            retry = " " + deferred.ToString(CultureInfo.InvariantCulture) + " videos could not be grouped and will be tried again next time.";
        }

        if (total == 0)
        {
            if (deferred <= 0)
            {
                return null;
            }

            return retry.TrimStart(' ');
        }

        if (assigned >= total)
        {
            return deferred <= 0 ? "Subjects saved." : "Subjects saved." + retry;
        }

        if (deferred <= 0)
        {
            return "Subjects saved for videos whose YouTube tags are in. The rest are grouped after their tags arrive.";
        }

        return "Subjects saved for videos whose YouTube tags are in." + retry + " The rest are grouped after their tags arrive.";
    }

    private static string UserPrompt(IReadOnlyList<SubjectCandidate> videos, IReadOnlyList<string> existingSubjects)
    {
        var lines = new List<string> { "Existing subjects:" };
        var names = existingSubjects
            .Select(Collapse)
            .Where(name => name.Length > 0)
            .Take(120);
        var any = false;
        foreach (var name in names)
        {
            lines.Add(name);
            any = true;
        }

        if (!any)
        {
            lines.Add("(none yet)");
        }

        lines.Add("");
        lines.Add("Videos:");
        foreach (var video in videos)
        {
            lines.Add("id: " + video.Id.ToString(CultureInfo.InvariantCulture));
            lines.Add("title: " + Collapse(video.Title));
            var tags = PromptTags(video.Tags);
            lines.Add(tags.Count == 0 ? "tags: (none)" : "tags: " + string.Join(", ", tags));
            lines.Add("");
        }

        return string.Join('\n', lines);
    }

    /// <summary>Specific tags go first so a long generic list does not crowd them out. Generic tags are still sent.</summary>
    private static List<string> PromptTags(IReadOnlyList<string> tags)
    {
        var seen = new HashSet<string>(StringComparer.Ordinal);
        var specific = new List<string>();
        var generic = new List<string>();
        foreach (var raw in tags)
        {
            var collapsed = Collapse(raw);
            if (collapsed.Length < 2 || collapsed.Length > 60)
            {
                continue;
            }

            var key = collapsed.ToLowerInvariant();
            if (key.StartsWith("http://", StringComparison.Ordinal) || key.StartsWith("https://", StringComparison.Ordinal))
            {
                continue;
            }

            if (!seen.Add(key))
            {
                continue;
            }

            var words = key.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            if (words.All(GenericWords.Contains))
            {
                generic.Add(collapsed);
            }
            else
            {
                specific.Add(collapsed);
            }
        }

        return specific.Concat(generic).Take(12).ToList();
    }

    private static string Collapse(string text) =>
        string.Join(' ', text.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));

    private static string? TextBlock(JsonElement block)
    {
        var blockType = block.TryGetProperty("type", out var typeValue) && typeValue.ValueKind == JsonValueKind.String
            ? typeValue.GetString()
            : null;
        if ((blockType == null || blockType == "output_text" || blockType == "text")
            && block.TryGetProperty("text", out var textValue)
            && textValue.ValueKind == JsonValueKind.String
            && textValue.GetString() is string text
            && text.Length > 0)
        {
            return text;
        }

        JsonElement objectValue = default;
        var hasObject = false;
        if (block.TryGetProperty("json", out var json) && json.ValueKind is JsonValueKind.Object or JsonValueKind.Array)
        {
            objectValue = json;
            hasObject = true;
        }
        else if (block.TryGetProperty("parsed", out var parsed) && parsed.ValueKind is JsonValueKind.Object or JsonValueKind.Array)
        {
            objectValue = parsed;
            hasObject = true;
        }

        if (!hasObject)
        {
            return null;
        }

        var rendered = objectValue.GetRawText();
        return rendered.Length == 0 ? null : rendered;
    }

    private static List<SubjectAssignment>? AssignmentRows(string text)
    {
        JsonDocument document;
        try
        {
            document = JsonDocument.Parse(text);
        }
        catch (JsonException)
        {
            return null;
        }

        using (document)
        {
            var json = document.RootElement;
            if (json.ValueKind == JsonValueKind.String)
            {
                return json.GetString() is string nested ? AssignmentRows(nested) : null;
            }

            JsonElement rows;
            if (json.ValueKind == JsonValueKind.Object)
            {
                if (!json.TryGetProperty("assignments", out rows) || rows.ValueKind != JsonValueKind.Array)
                {
                    return null;
                }
            }
            else if (json.ValueKind == JsonValueKind.Array)
            {
                rows = json;
            }
            else
            {
                return null;
            }

            var seen = new HashSet<long>();
            var result = new List<SubjectAssignment>();
            foreach (var row in rows.EnumerateArray())
            {
                if (row.ValueKind != JsonValueKind.Object || !row.TryGetProperty("id", out var idValue))
                {
                    continue;
                }

                var id = Integer(idValue);
                if (id == null || !seen.Add(id.Value))
                {
                    continue;
                }

                var subjects = row.TryGetProperty("subjects", out var subjectValue)
                    ? SubjectNames(subjectValue)
                    : [];
                result.Add(new SubjectAssignment(id.Value, subjects));
            }

            return result;
        }
    }

    private static List<string> SubjectNames(JsonElement value)
    {
        if (value.ValueKind == JsonValueKind.String && value.GetString() is string name)
        {
            return [name];
        }

        if (value.ValueKind != JsonValueKind.Array)
        {
            return [];
        }

        var names = new List<string>();
        foreach (var item in value.EnumerateArray())
        {
            if (item.ValueKind == JsonValueKind.String && item.GetString() is string text)
            {
                names.Add(text);
            }
        }

        return names;
    }

    /// <summary>Watermarks and format characters sit inside the JSON and make a valid list fail to parse.</summary>
    private static string StripInvisibles(string text)
    {
        var builder = new StringBuilder(text.Length);
        foreach (var scalar in text.EnumerateRunes())
        {
            if (scalar.Value == 0xFEFF || IsDefaultIgnorable(scalar))
            {
                continue;
            }

            builder.Append(scalar);
        }

        return builder.ToString();
    }

    private static bool IsDefaultIgnorable(Rune scalar)
    {
        if (Rune.GetUnicodeCategory(scalar) == UnicodeCategory.Format)
        {
            return true;
        }

        var value = scalar.Value;
        if (value is 0x034F or 0x115F or 0x1160 or 0x17B4 or 0x17B5 or 0x3164 or 0xFFA0)
        {
            return true;
        }

        if (value is >= 0x180B and <= 0x180E)
        {
            return true;
        }

        if (value is >= 0xFE00 and <= 0xFE0F)
        {
            return true;
        }

        if (value is >= 0xFFF0 and <= 0xFFF8)
        {
            return true;
        }

        return value is >= 0xE0100 and <= 0xE01EF;
    }

    private static string StripFence(string text)
    {
        if (!text.StartsWith("```", StringComparison.Ordinal))
        {
            return text;
        }

        var lines = text.Split('\n').ToList();
        if (lines.Count > 0 && lines[0].StartsWith("```", StringComparison.Ordinal))
        {
            lines.RemoveAt(0);
        }

        if (lines.Count > 0 && lines[^1].Trim() == "```")
        {
            lines.RemoveAt(lines.Count - 1);
        }

        return string.Join('\n', lines);
    }

    private static long? Integer(JsonElement value)
    {
        if (value.ValueKind is JsonValueKind.True or JsonValueKind.False)
        {
            return null;
        }

        if (value.ValueKind == JsonValueKind.Number && value.TryGetInt64(out var number))
        {
            return number;
        }

        if (value.ValueKind == JsonValueKind.String
            && long.TryParse(value.GetString()?.Trim(), NumberStyles.Integer, CultureInfo.InvariantCulture, out var parsed))
        {
            return parsed;
        }

        return null;
    }

    private static JsonObject AssignmentSchema() => new()
    {
        ["type"] = "object",
        ["additionalProperties"] = false,
        ["required"] = new JsonArray { "assignments" },
        ["properties"] = new JsonObject
        {
            ["assignments"] = new JsonObject
            {
                ["type"] = "array",
                ["items"] = new JsonObject
                {
                    ["type"] = "object",
                    ["additionalProperties"] = false,
                    ["required"] = new JsonArray { "id", "subjects" },
                    ["properties"] = new JsonObject
                    {
                        ["id"] = new JsonObject { ["type"] = "integer" },
                        ["subjects"] = new JsonObject
                        {
                            ["type"] = "array",
                            ["minItems"] = 1,
                            ["maxItems"] = 3,
                            ["items"] = new JsonObject
                            {
                                ["type"] = "string",
                                ["minLength"] = 1,
                                ["maxLength"] = 80,
                            },
                        },
                    },
                },
            },
        },
    };

    private const string SystemPrompt =
        """
        You group videos from a personal archive into specific subjects.
        Give each video one to three subjects.
        A subject is a person, band, show, film, game, company, place, or other specific topic someone would look up.
        Reuse a name from the existing subjects list when it fits, and keep that spelling.
        Never split a name into pieces. "Smashing Pumpkins" is one subject.
        Do not answer with a generic word such as music, video, album, song, rock, interview, podcast, highlights, news, youtube, official, or live.
        Use the title and the tags. Tags are clues. Skip a tag that is only a generic word.
        Include every video id from the list.
        """;

    /// <summary>Words that are not a collection on their own. A subject made only of these is dropped.</summary>
    private static readonly HashSet<string> GenericWords = new(StringComparer.Ordinal)
    {
        "album", "albums", "music", "rock", "pop", "interview", "interviews",
        "podcast", "podcasts", "highlight", "highlights", "news", "review", "reviews",
        "clip", "clips", "vlog", "vlogs", "youtube", "youtu", "join", "down", "take",
        "these", "see", "watch", "video", "videos", "song", "songs", "official", "live",
        "show", "shows", "audio", "remix", "lyric", "lyrics", "trailer", "channel",
        "full", "part", "episode", "episodes", "new", "best", "hd", "uhd",
    };

    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
    };
}

/// <summary>
/// How a grouping pass reacts when a reply cannot be saved.
/// A busy API is retried. An unreadable reply shrinks the batch. One video that stays unreadable is left for the next run.
/// </summary>
public sealed class GroupingRun
{
    private readonly int _fullSize;
    private readonly HashSet<long> _deferred = [];
    private readonly Dictionary<long, int> _strikes = [];
    private int _unreadables;
    private int _transportFailures;

    public GroupingRun(int batchSize = SubjectGrouping.BatchSize)
    {
        var size = Math.Max(1, batchSize);
        _fullSize = size;
        Limit = size;
    }

    public int Limit { get; private set; }

    public IReadOnlySet<long> Deferred => _deferred;

    public int WaitSeconds { get; private set; }

    public enum Step
    {
        Advance,
        Retry,
    }

    /// <summary><paramref name="busy"/> is a network or rate-limit failure. <paramref name="matched"/> counts assignment ids that belong to this batch.</summary>
    public Step Record(IReadOnlyList<long> batchIds, int matched, bool busy)
    {
        if (!busy && matched > 0)
        {
            _unreadables = 0;
            _transportFailures = 0;
            WaitSeconds = 0;
            Limit = _fullSize;
            if (batchIds.Count == 1)
            {
                _strikes.Remove(batchIds[0]);
            }

            return Step.Advance;
        }

        if (busy)
        {
            _transportFailures++;
            WaitSeconds = Math.Min(30, _transportFailures * 2);
            return Step.Retry;
        }

        _transportFailures = 0;
        _unreadables++;
        WaitSeconds = 2;
        if (batchIds.Count <= 1)
        {
            if (batchIds.Count == 1)
            {
                var id = batchIds[0];
                var count = _strikes.GetValueOrDefault(id) + 1;
                _strikes[id] = count;
                if (count >= 2)
                {
                    _deferred.Add(id);
                    _strikes.Remove(id);
                    _unreadables = 0;
                    Limit = _fullSize;
                }
            }

            return Step.Retry;
        }

        if (_unreadables >= 2)
        {
            Limit = Math.Max(1, batchIds.Count / 2);
            _unreadables = 0;
        }

        return Step.Retry;
    }
}
