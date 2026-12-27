import Foundation

/// One subject or tag shown on a video's page.
public struct TagCapsule: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    /// Set when this name is a collection the library lists.
    public var collectionTag: String?
}

extension VideoDetail {
    /// Subjects first, then the tags that do not repeat one.
    public func tagCapsules(in collections: [VideoCollection]) -> [TagCapsule] {
        Self.tagCapsules(subjects: subjects, tags: tags, collections: collections)
    }

    static func tagCapsules(
        subjects: [DetailSubject],
        tags: [String],
        collections: [VideoCollection]
    ) -> [TagCapsule] {
        var seen = Set<String>()
        var capsules: [TagCapsule] = []
        for subject in subjects {
            guard seen.insert(subject.tag).inserted else { continue }
            let listed = collections.contains { $0.tag == subject.tag }
            capsules.append(TagCapsule(
                id: subject.tag,
                title: subject.name,
                collectionTag: listed ? subject.tag : nil
            ))
        }
        for name in tags {
            let key = TopicTags.normalize(name)?.key ?? name.lowercased()
            guard seen.insert(key).inserted else { continue }
            let match = collections.first {
                $0.tag == key || $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            }
            capsules.append(TagCapsule(id: "tag-\(key)", title: name, collectionTag: match?.tag))
        }
        return capsules
    }
}
