import XCTest

/// Drives the sample library with the remote. Run it with `scripts/test-tvos.sh`, which starts the server it needs.
final class LibraryFlowUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testPlaySkipPauseAndResume() throws {
        let app = try launch()
        let lecture = app.buttons["Lecture Notes"]
        XCTAssertTrue(lecture.waitForExistence(timeout: 20), app.debugDescription)
        attach("01-library")
        focus(lecture, app: app)
        attach("02-focused")

        let remote = XCUIRemote.shared
        remote.press(.select)
        XCTAssertTrue(waitForPosition(app, atLeast: 1), app.debugDescription)
        attach("03-playing")
        for _ in 0..<3 {
            remote.press(.right)
        }
        XCTAssertTrue(waitForPosition(app, atLeast: 30), app.debugDescription)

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
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 5), app.debugDescription)
        // Lets the player finish fading out.
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        attach("05-back")
        focus(lecture, app: app)
        remote.press(.select)
        XCTAssertTrue(waitForPosition(app, atLeast: 25), "It did not resume\n\(app.debugDescription)")
        remote.press(.menu)
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 5), app.debugDescription)
    }

    @MainActor
    func testHoldingAnEdgeGoesOnSkipping() throws {
        let app = try launch()
        let lecture = app.buttons["Lecture Notes"]
        XCTAssertTrue(lecture.waitForExistence(timeout: 20), app.debugDescription)
        focus(lecture, app: app)
        let remote = XCUIRemote.shared
        remote.press(.select)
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
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 5), app.debugDescription)
    }

    @MainActor
    func testPlaysVP9AndAV1() throws {
        let app = try launch()
        for title in ["VP9 in mkv", "VP9 in mp4", "VP9 10 bit", "AV1 Clip", "AV1 in webm", "AV1 in mp4"] {
            let card = app.buttons[title]
            XCTAssertTrue(card.waitForExistence(timeout: 20), app.debugDescription)
            focus(card, app: app)
            XCUIRemote.shared.press(.select)
            XCTAssertTrue(waitForPosition(app, atLeast: 3), "\(title) did not play\n\(app.debugDescription)")
            attach("08-\(title)")
            XCUIRemote.shared.press(.menu)
            XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 5), app.debugDescription)
        }
    }

    @MainActor
    func testBrokenFileSaysSo() throws {
        let app = try launch()
        let broken = app.buttons["Broken File"]
        XCTAssertTrue(broken.waitForExistence(timeout: 20), app.debugDescription)
        focus(broken, app: app)
        XCUIRemote.shared.press(.select)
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
        let focused = app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        for _ in 0..<30 {
            if target.hasFocus { return }
            guard focused.waitForExistence(timeout: 5) else { break }
            let from = focused.frame, to = target.frame
            if to.midY > from.maxY {
                XCUIRemote.shared.press(.down)
            } else if to.midY < from.minY {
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
        guard label.exists, let position = label.label.components(separatedBy: " / ").first else { return -1 }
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
