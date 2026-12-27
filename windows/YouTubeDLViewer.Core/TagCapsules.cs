using System.Globalization;

namespace YouTubeDLViewer;

/// <summary>One subject or tag under a video's title. <c>CollectionTag</c> is null when no collection is listed for it.</summary>
public sealed record TagCapsule(string Title, string? CollectionTag)
{
    /// <summary>The subjects first, then the tags that do not repeat one.</summary>
    public static IReadOnlyList<TagCapsule> For(VideoDetail detail, IReadOnlyList<VideoCollection> collections)
    {
        var seen = new HashSet<string>();
        var capsules = new List<TagCapsule>();
        foreach (var subject in detail.Subjects)
        {
            if (seen.Add(subject.Tag))
            {
                capsules.Add(new TagCapsule(subject.Name, collections.Any(item => item.Tag == subject.Tag) ? subject.Tag : null));
            }
        }

        foreach (var name in detail.Tags)
        {
            var key = string.Join(' ', name.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries)).ToLowerInvariant();
            if (seen.Add(key))
            {
                capsules.Add(new TagCapsule(name, collections.FirstOrDefault(item => item.Tag == key || SameName(item.Name, name))?.Tag));
            }
        }

        return capsules;
    }

    private static bool SameName(string left, string right) =>
        CultureInfo.InvariantCulture.CompareInfo.Compare(left, right, CompareOptions.IgnoreCase | CompareOptions.IgnoreNonSpace) == 0;
}
