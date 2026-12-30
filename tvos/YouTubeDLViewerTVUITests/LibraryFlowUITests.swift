import XCTest

/// Drives the sample library with the remote. Run it with `scripts/test-tvos.sh`, which starts the server it needs.
final class LibraryFlowUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testPlaySkipPauseAndResume() throws {
        let app = try launch()
        openTab("Library", app: app)
        let lecture = app.buttons["Lecture Notes"]
        XCTAssertTrue(lecture.waitForExistence(timeout: 20), app.debugDescription)
        attach("01-library")
        focus(lecture, app: app)
        attach("02-focused")

        let remote = XCUIRemote.shared
        remote.press(.playPause)
        XCTAssertTrue(waitForPosition(app, atLeast: 1), app.debugDescription)
        attach("03-playing")
        // The video can start at a place that another test left.
        let start = max(position(app), 0)
        for _ in 0..<3 {
            remote.press(.right)
        }
        XCTAssertTrue(waitForPosition(app, atLeast: start + 30), app.debugDescription)

        remote.press(.playPause)
        XCTAssertTrue(app.images["Paused"].waitForExistence(timeout: 5), app.debugDescription)
        let paused = position(app)
        // The clock would hide by now if the video were playing.
        RunLoop.current.run(until: Date().addingTimeInterval(4))
        XCTAssertEqual(position(app), paused)
        attach("04-paused")
        remote.press(.playPause)
        XCTAssertTrue(waitForPosition(app, atLeast: paused + 1), app.debugDescription)

        remote.press(.menu)
        XCTAssertTrue(lecture.waitForExistence(timeout: 5), app.debugDescription)
        // Lets the player finish fading out.
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        attach("05-back")
        focus(lecture, app: app)
        remote.press(.playPause)
        XCTAssertTrue(waitForPosition(app, atLeast: 25), "It did not resume\n\(app.debugDescription)")
        remote.press(.menu)
        XCTAssertTrue(lecture.waitForExistence(timeout: 5), app.debugDescription)
    }

    /// The list here still has the older place.
    @MainActor
    func testResumeGoesOnWhereAnotherDeviceStopped() async throws {
        try await TestServer.watchElsewhere("Lecture Notes", position: 20)
        let app = try launch()
        openTab("Library", app: app)
        let lecture = app.buttons["Lecture Notes"]
        XCTAssertTrue(lecture.waitForExistence(timeout: 20), app.debugDescription)
        focus(lecture, app: app)
        try await TestServer.watchElsewhere("Lecture Notes", position: 80)
        XCUIRemote.shared.press(.playPause)
        XCTAssertTrue(waitForPosition(app, atLeast: 78), app.debugDescription)
        XCTAssertLessThan(position(app), 100)
        // Leaves the other tests an earlier place.
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(lecture.waitForExistence(timeout: 5), app.debugDescription)
        try await TestServer.watchElsewhere("Lecture Notes", position: 5)
    }

    @MainActor
    func testHoldingAnEdgeGoesOnSkipping() throws {
        let app = try launch()
        openTab("Library", app: app)
        let lecture = app.buttons["Lecture Notes"]
        XCTAssertTrue(lecture.waitForExistence(timeout: 20), app.debugDescription)
        focus(lecture, app: app)
        let remote = XCUIRemote.shared
        remote.press(.playPause)
        XCTAssertTrue(waitForPosition(app, atLeast: 1), app.debugDescription)
        // Paused, so that only the skips move the clock.
        remote.press(.playPause)
        XCTAssertTrue(app.images["Paused"].waitForExistence(timeout: 5), app.debugDescription)
        let start = position(app)
        remote.press(.left, forDuration: 3)
        XCTAssertTrue(waitForPosition(app, atMost: 0), app.debugDescription)
        remote.press(.right, forDuration: 2)
        XCTAssertTrue(waitForPosition(app, atLeast: 40), "It skipped once from \(start)\n\(app.debugDescription)")
        // It stops with the key.
        let reached = position(app)
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertEqual(position(app), reached)
        remote.press(.menu)
        XCTAssertTrue(lecture.waitForExistence(timeout: 5), app.debugDescription)
    }

    @MainActor
    func testPlaysVP9AndAV1() throws {
        let app = try launch()
        openTab("Library", app: app)
        for title in ["VP9 in mkv", "VP9 in mp4", "VP9 10 bit", "AV1 Clip", "AV1 in webm", "AV1 in mp4"] {
            let card = app.buttons[title]
            XCTAssertTrue(card.waitForExistence(timeout: 20), app.debugDescription)
            focus(card, app: app)
            XCUIRemote.shared.press(.playPause)
            XCTAssertTrue(waitForPosition(app, atLeast: 3), "\(title) did not play\n\(app.debugDescription)")
            attach("08-\(title)")
            XCUIRemote.shared.press(.menu)
            XCTAssertTrue(card.waitForExistence(timeout: 5), app.debugDescription)
        }
    }

    /// The sample library has 11 videos, so the third row is one short.
    @MainActor
    func testDownReachesAShortLastRow() throws {
        let app = try launch()
        openTab("Library", app: app)
        XCTAssertTrue(app.buttons["Broken File"].waitForExistence(timeout: 20), app.debugDescription)
        let titles = ["Never Gonna Give You Up", "Björk — Live in Reykjavik", "Lecture Notes", "AV1 Clip", "AV1 in webm",
                      "AV1 in mp4", "VP9 in mkv", "VP9 in mp4", "VP9 10 bit", "Radio Hour", "Broken File"]
        func rows() -> [[XCUIElement]] {
            Dictionary(grouping: titles.map { app.buttons[$0] }) { ($0.frame.minY / 100).rounded() }
                .sorted { $0.key < $1.key }
                .map { $0.value.sorted { $0.frame.minX < $1.frame.minX } }
        }
        let found = rows()
        XCTAssertEqual(found.map(\.count), [4, 4, 3], app.debugDescription)
        let above = found[1][3].label
        focus(app.buttons[above], app: app)
        XCUIRemote.shared.press(.down)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertTrue(found[2].map(\.label).contains { app.buttons[$0].hasFocus }, app.debugDescription)
        attach("09-short-row")
        XCUIRemote.shared.press(.up)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertTrue(found[1].map(\.label).contains { app.buttons[$0].hasFocus }, app.debugDescription)
    }

    @MainActor
    func testBrokenFileSaysSo() throws {
        let app = try launch()
        openTab("Library", app: app)
        let broken = app.buttons["Broken File"]
        XCTAssertTrue(broken.waitForExistence(timeout: 20), app.debugDescription)
        focus(broken, app: app)
        XCUIRemote.shared.press(.playPause)
        let message = app.staticTexts["This video couldn't be played."]
        XCTAssertTrue(message.waitForExistence(timeout: 15), app.debugDescription)
        attach("06-broken")
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(message.waitForNonExistence(timeout: 5), app.debugDescription)
    }

    @MainActor
    func testServerSetup() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-indexServerURL", "", "-indexServerToken", ""]
        app.launch()
        XCTAssertTrue(app.buttons["Connect"].waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertFalse(app.buttons["Connect"].isEnabled)
        attach("07-setup")
    }

    @MainActor
    func testVideoPageFromCollection() throws {
        let app = try launch()
        XCTAssertTrue(app.staticTexts["Newest"].waitForExistence(timeout: 20), app.debugDescription)
        attach("10-home")
        openTab("Collections", app: app)
        let collection = app.buttons["Test Footage"]
        XCTAssertTrue(collection.waitForExistence(timeout: 10), app.debugDescription)
        attach("11-collections")
        focus(collection, app: app)
        XCUIRemote.shared.press(.select)
        let rick = app.buttons["Never Gonna Give You Up"]
        XCTAssertTrue(rick.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["AV1 Clip"].exists)
        attach("12-collection")
        focus(rick, app: app)
        XCUIRemote.shared.press(.select)

        let favorite = app.buttons["Favorite"], favorited = app.buttons["Favorited"]
        XCTAssertTrue(favorite.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["A made-up comment for the test."].waitForExistence(timeout: 10), app.debugDescription)
        attach("13-page")
        focus(favorite, app: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(favorited.waitForExistence(timeout: 5), app.debugDescription)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(favorite.waitForExistence(timeout: 5), app.debugDescription)
        let play = app.buttons["Play"].exists ? app.buttons["Play"] : app.buttons["Resume"]
        focus(play, app: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(waitForPosition(app, atLeast: 1), app.debugDescription)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(favorite.waitForExistence(timeout: 5), app.debugDescription)
        // Back has to leave the page from here too, not the app.
        XCUIRemote.shared.press(.up)
        XCUIRemote.shared.press(.up)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(rick.waitForExistence(timeout: 5), app.debugDescription)
    }

    @MainActor
    func testSearch() throws {
        let app = try launch()
        openTab("Search", app: app)
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        attach("14-search")
        // The keyboard only takes letters while it has the focus, and the tab still has it.
        XCUIRemote.shared.press(.down)
        field.typeText("Reykjavik")
        XCTAssertTrue(app.buttons["Björk — Live in Reykjavik"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["Lecture Notes"].exists)
        attach("15-found")
    }

    @MainActor
    func testShowsTheSavedListWhileTheServerIsAway() throws {
        let away = try TestServer.folder("INDEX_WORK").appendingPathComponent("server-away")
        defer { try? FileManager.default.removeItem(at: away) }
        let app = try launch()
        XCTAssertTrue(app.staticTexts["Newest"].waitForExistence(timeout: 20), app.debugDescription)
        // Time to save the list that shows while the server is away.
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        app.terminate()
        try Data().write(to: away)
        RunLoop.current.run(until: Date().addingTimeInterval(2))

        app.launch()
        XCTAssertTrue(app.staticTexts["Newest"].waitForExistence(timeout: 20), app.debugDescription)
        let note = app.staticTexts["The index server isn't answering. This is the list from last time."]
        XCTAssertTrue(note.waitForExistence(timeout: 20), app.debugDescription)
        attach("16-server-away")
        try FileManager.default.removeItem(at: away)
        XCTAssertTrue(note.waitForNonExistence(timeout: 60), app.debugDescription)
    }

    /// Moves the focus up to the tabs and along to this one. A tab opens as soon as it has the focus.
    @MainActor
    private func openTab(_ name: String, app: XCUIApplication) {
        let tab = app.tabBars.buttons[name]
        XCTAssertTrue(tab.waitForExistence(timeout: 20), app.debugDescription)
        focus(tab, app: app)
    }

    @MainActor
    private func launch() throws -> XCUIApplication {
        let (url, token) = try TestServer.address()
        let app = XCUIApplication()
        // Launch arguments win over saved settings and are not saved themselves.
        app.launchArguments = ["-indexServerURL", url, "-indexServerToken", token]
        app.launch()
        return app
    }

    /// Walks the focus to a card, by where it is compared to the card that has the focus now.
    @MainActor
    private func focus(_ target: XCUIElement, app: XCUIApplication) {
        // Any kind of element, because a menu that has the focus is not a button.
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        var last = CGRect.null
        for _ in 0..<30 {
            if target.hasFocus { return }
            guard focused.waitForExistence(timeout: 5) else { break }
            let from = focused.frame, to = target.frame
            // Up and down do nothing where the next row has no card, such as past the end of the last one.
            let isStuck = from == last
            last = from
            if to.midY > from.maxY, !isStuck {
                XCUIRemote.shared.press(.down)
            } else if to.midY < from.minY, !isStuck {
                XCUIRemote.shared.press(.up)
            } else {
                XCUIRemote.shared.press(to.midX > from.midX ? .right : .left)
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        }
        XCTAssertTrue(target.hasFocus, "The focus did not get to \(target)\n\(app.debugDescription)")
    }

    @MainActor
    private func waitForPosition(_ app: XCUIApplication, atLeast seconds: Int) -> Bool {
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if position(app) >= seconds { return true }
            // The clock hides after 3 seconds. Up shows it and does nothing else.
            if position(app) < 0 { XCUIRemote.shared.press(.up) }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return false
    }

    @MainActor
    private func waitForPosition(_ app: XCUIApplication, atMost seconds: Int) -> Bool {
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if (0...seconds).contains(position(app)) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return false
    }

    /// The seconds on the player's clock, or -1 without one.
    @MainActor
    private func position(_ app: XCUIApplication) -> Int {
        let label = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "[0-9:]+ / [0-9:]+")).firstMatch
        // One look at it, because the clock can hide between two.
        guard let text = (try? label.snapshot())?.label, let position = text.components(separatedBy: " / ").first else {
            return -1
        }
        return position.split(separator: ":").reduce(0) { $0 * 60 + (Int($1) ?? 0) }
    }

    @MainActor
    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
