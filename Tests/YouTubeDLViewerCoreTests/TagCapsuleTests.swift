import XCTest
@testable import YouTubeDLViewerCore

final class TagCapsuleTests: XCTestCase {
    func testSubjectsComeFirstAndOnlyListedCollectionsOpen() {
        let capsules = VideoDetail.tagCapsules(
            subjects: [
                DetailSubject(tag: "foo fighters", name: "Foo Fighters"),
                DetailSubject(tag: "drumming", name: "Drumming"),
            ],
            tags: ["foo fighters", "Bjork", "live"],
            collections: [
                VideoCollection(tag: "foo fighters", name: "Foo Fighters", count: 4),
                VideoCollection(tag: "björk", name: "Björk", count: 3),
            ]
        )
        XCTAssertEqual(capsules.map(\.title), ["Foo Fighters", "Drumming", "Bjork", "live"])
        XCTAssertEqual(capsules.map(\.collectionTag), ["foo fighters", nil, "björk", nil])
    }
}
