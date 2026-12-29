import XCTest
@testable import YouTubeDLViewerCore

final class VideoFolderTests: XCTestCase {
    private var root = ""
    private var share: String { root + "/share" }
    private let stored = "/made-up-server/videos"

    override func setUpWithError() throws {
        root = LibraryPath.normalize(NSTemporaryDirectory()) + "/video-folder-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: share + "/Music", withIntermediateDirectories: true)
        try Data("a".utf8).write(to: URL(fileURLWithPath: share + "/Music/Live [a].mp4"))
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(atPath: root)
    }

    private func find(_ name: String, chosen: String?, earlier: String? = nil) -> VideoFolder.Search {
        VideoFolder.find([stored + "/" + name], storedRoot: stored, chosen: chosen, earlier: earlier)
    }

    func testFindsAServerFileInTheFolderOnThisMac() {
        let file = share + "/Music/Live [a].mp4"
        XCTAssertEqual(find("Music/Live [a].mp4", chosen: share), .found([file]))
        XCTAssertEqual(find("Music/Live [a].mp4", chosen: share + "/"), .found([file]))
        XCTAssertEqual(find("Music/Live [a].mp4", chosen: nil, earlier: share), .found([file]))
        XCTAssertEqual(find("Music/Live [a].mp4", chosen: root + "/gone", earlier: share), .found([file]))
    }

    func testUsesTheServersPathWhenItIsOnThisMac() {
        let file = share + "/Music/Live [a].mp4"
        XCTAssertEqual(VideoFolder.find([file], storedRoot: share, chosen: nil), .found([file]))
    }

    func testKeepsTheFilesThatAreThere() {
        let paths = ["/Music/Live [a].mp4", "/gone.mp4"].map { stored + $0 }
        XCTAssertEqual(
            VideoFolder.find(paths, storedRoot: stored, chosen: share),
            .found([share + "/Music/Live [a].mp4"])
        )
    }

    func testSaysWhatIsMissing() {
        XCTAssertEqual(find("gone.mp4", chosen: share), .notInFolder(share))
        XCTAssertEqual(find("a.mp4", chosen: root + "/unmounted"), .folderMissing(root + "/unmounted"))
        XCTAssertEqual(find("a.mp4", chosen: nil, earlier: root + "/unmounted"), .folderMissing(root + "/unmounted"))
        XCTAssertEqual(find("a.mp4", chosen: nil), .unknown)
        // A folder from before the server may hold something else, so it is not blamed.
        XCTAssertEqual(find("gone.mp4", chosen: nil, earlier: share), .unknown)
    }
}
