import XCTest

/// Drives the sample library: grid, detail, watch state, favorites, playback, resume, search, and settings.
///
/// Run it with `scripts/test-ios.sh`, which starts an index server with a sample archive for the test.
final class LibraryFlowUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testBrowseDetailPlaybackAndSearch() throws {
        let app = try launch()

        let favorites = app.buttons["favorites-filter"]
        if !favorites.waitForExistence(timeout: 10) {
            attach(app, name: "missing-grid")
            XCTFail("The library screen did not appear\n\(app.debugDescription)")
            return
        }
        if favorites.label == "Showing Favorites" {
            favorites.tap()
            XCTAssertTrue(waitForLabel(favorites, "Show Favorites"), app.debugDescription)
        }

        let rick = app.buttons["Never Gonna Give You Up"]
        if !rick.waitForExistence(timeout: 8) {
            attach(app, name: "missing-grid")
            XCTFail("The sample grid did not list the Rick Astley video\n\(app.debugDescription)")
            return
        }
        XCTAssertTrue(app.buttons["Björk — Live in Reykjavik"].exists)
        XCTAssertTrue(app.buttons["Lecture Notes"].exists)
        attach(app, name: "01-grid")

        rick.tap()
        let play = app.buttons["Play"]
        let resume = app.buttons["Resume"]
        XCTAssertTrue(play.waitForExistence(timeout: 5) || resume.waitForExistence(timeout: 1), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Rick Astley"].exists)
        XCTAssertTrue(app.staticTexts["dQw4w9WgXcQ"].exists)
        XCTAssertTrue(app.buttons["YouTube"].exists)
        XCTAssertTrue(app.buttons["Share"].exists)
        attach(app, name: "02-detail")

        if app.buttons["Mark Watched"].exists {
            app.buttons["Mark Watched"].tap()
        }
        XCTAssertTrue(app.buttons["Mark Unwatched"].waitForExistence(timeout: 4))
        app.buttons["Mark Unwatched"].tap()
        XCTAssertTrue(app.buttons["Mark Watched"].waitForExistence(timeout: 4))

        if app.buttons["Favorited"].exists {
            app.buttons["Favorited"].tap()
            XCTAssertTrue(app.buttons["Favorite"].waitForExistence(timeout: 4))
        }
        XCTAssertTrue(app.buttons["Favorite"].waitForExistence(timeout: 4))
        app.buttons["Favorite"].tap()
        XCTAssertTrue(app.buttons["Favorited"].waitForExistence(timeout: 4))

        if play.exists {
            play.tap()
        } else {
            resume.tap()
        }
        if !app.buttons["Pause"].waitForExistence(timeout: 8) {
            attach(app, name: "play-failed")
            XCTFail("Playback did not start\n\(app.debugDescription)")
            return
        }
        attach(app, name: "03-playing")

        if app.buttons["Full screen"].waitForExistence(timeout: 2) {
            app.buttons["Full screen"].tap()
            XCTAssertTrue(app.buttons["Leave full screen"].waitForExistence(timeout: 3))
            attach(app, name: "04-fullscreen")
            app.buttons["Leave full screen"].tap()
        }

        let back = app.navigationBars.buttons["BackButton"]
        if back.exists {
            back.tap()
            XCTAssertTrue(app.buttons["Close the player"].waitForExistence(timeout: 4), app.debugDescription)
            attach(app, name: "05-mini")
        }

        XCTAssertTrue(favorites.waitForExistence(timeout: 4))
        if favorites.label != "Showing Favorites" {
            favorites.tap()
        }
        XCTAssertTrue(waitForLabel(favorites, "Showing Favorites"), app.debugDescription)
        XCTAssertTrue(app.buttons["Never Gonna Give You Up"].waitForExistence(timeout: 4))
        unfavoriteIfListed("Björk — Live in Reykjavik", app: app)
        unfavoriteIfListed("Lecture Notes", app: app)
        XCTAssertTrue(app.buttons["Never Gonna Give You Up"].exists)
        XCTAssertFalse(app.buttons["Björk — Live in Reykjavik"].exists)
        XCTAssertFalse(app.buttons["Lecture Notes"].exists)
        attach(app, name: "05b-favorites")
        favorites.tap()
        XCTAssertTrue(waitForLabel(favorites, "Show Favorites"), app.debugDescription)
        XCTAssertTrue(app.buttons["Björk — Live in Reykjavik"].waitForExistence(timeout: 4))

        let search = app.searchFields["Titles, channels, or filenames"]
        XCTAssertTrue(search.waitForExistence(timeout: 3), app.debugDescription)
        search.tap()
        search.typeText("Reykjavik")
        // Both cards are on screen until the search comes back.
        XCTAssertTrue(app.buttons["Never Gonna Give You Up"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Björk — Live in Reykjavik"].exists)
        attach(app, name: "06-search")

        if app.buttons["Close"].exists {
            app.buttons["Close"].tap()
        }
        app.buttons["Settings"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Include subfolders"].waitForExistence(timeout: 3), app.debugDescription)
        attach(app, name: "07-settings")
        app.buttons["Done"].tap()
    }

    @MainActor
    func testResumeStartsAtTheSavedPlace() throws {
        let app = try launch()
        let rick = app.buttons["Never Gonna Give You Up"]
        XCTAssertTrue(rick.waitForExistence(timeout: 20), app.debugDescription)
        rick.tap()
        let fromStart = app.buttons["Play from Start"]
        let play = app.buttons["Play"]
        XCTAssertTrue(play.waitForExistence(timeout: 5) || fromStart.exists, app.debugDescription)
        if fromStart.exists { fromStart.tap() } else { play.tap() }
        XCTAssertTrue(waitForPosition(app, atLeast: 1), app.debugDescription)
        for _ in 0..<4 { app.buttons["Forward 10 seconds"].tap() }
        XCTAssertTrue(waitForPosition(app, atLeast: 40), app.debugDescription)
        app.buttons["Close the player"].tap()

        let resume = app.buttons["Resume"]
        XCTAssertTrue(resume.waitForExistence(timeout: 5), app.debugDescription)
        resume.tap()
        XCTAssertTrue(waitForPosition(app, atLeast: 38), app.debugDescription)
        attach(app, name: "08-resumed")
    }

    @MainActor
    func testSelectSeveralVideos() throws {
        let app = try launch()
        let bjork = app.buttons["Björk — Live in Reykjavik"]
        let lecture = app.buttons["Lecture Notes"]
        XCTAssertTrue(bjork.waitForExistence(timeout: 20), app.debugDescription)
        let favorites = app.buttons["favorites-filter"]
        if favorites.label == "Showing Favorites" {
            favorites.tap()
            XCTAssertTrue(waitForLabel(favorites, "Show Favorites"), app.debugDescription)
        }

        startSelecting(app)
        XCTAssertFalse(app.buttons["chosen-watched"].isEnabled)
        bjork.tap()
        lecture.tap()
        XCTAssertTrue(app.navigationBars["2 Selected"].waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertTrue(bjork.isSelected)
        lecture.tap()
        XCTAssertTrue(app.navigationBars["1 Selected"].waitForExistence(timeout: 4), app.debugDescription)
        lecture.tap()
        attach(app, name: "09-selecting")
        app.buttons["chosen-favorite"].tap()

        // Acting on them ends the selection, and both are favorites now.
        XCTAssertTrue(favorites.waitForExistence(timeout: 4), app.debugDescription)
        favorites.tap()
        XCTAssertTrue(waitForLabel(favorites, "Showing Favorites"), app.debugDescription)
        XCTAssertTrue(bjork.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertTrue(lecture.waitForExistence(timeout: 4), app.debugDescription)

        startSelecting(app)
        app.buttons["Select All"].tap()
        XCTAssertTrue(app.buttons["Deselect All"].waitForExistence(timeout: 4), app.debugDescription)
        app.buttons["chosen-unfavorite"].tap()
        XCTAssertTrue(app.staticTexts["No Favorites"].waitForExistence(timeout: 8), app.debugDescription)
        favorites.tap()
        XCTAssertTrue(waitForLabel(favorites, "Show Favorites"), app.debugDescription)

        XCTAssertTrue(bjork.waitForExistence(timeout: 4), app.debugDescription)
        startSelecting(app)
        bjork.tap()
        lecture.tap()
        app.buttons["chosen-watched"].tap()
        for video in [bjork, lecture] {
            XCTAssertTrue(favorites.waitForExistence(timeout: 4), app.debugDescription)
            video.tap()
            XCTAssertTrue(app.buttons["Mark Unwatched"].waitForExistence(timeout: 4), app.debugDescription)
            app.navigationBars.buttons["BackButton"].tap()
        }
    }

    /// The mini player stays below the buttons that act on the selection.
    @MainActor
    func testSelectWhileAVideoPlays() throws {
        let app = try launch()
        let rick = app.buttons["Never Gonna Give You Up"]
        XCTAssertTrue(rick.waitForExistence(timeout: 20), app.debugDescription)
        rick.tap()
        let play = app.buttons["Play"]
        if play.waitForExistence(timeout: 4) { play.tap() } else { app.buttons["Resume"].tap() }
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 8), app.debugDescription)
        app.navigationBars.buttons["BackButton"].tap()
        let close = app.buttons["Close the player"]
        XCTAssertTrue(close.waitForExistence(timeout: 4), app.debugDescription)

        startSelecting(app)
        let watched = app.buttons["chosen-watched"]
        XCTAssertTrue(watched.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertLessThanOrEqual(watched.frame.maxY, close.frame.minY)
        app.buttons["Done"].tap()
        close.tap()
    }

    @MainActor
    private func startSelecting(_ app: XCUIApplication) {
        app.buttons["Library Options"].tap()
        let select = app.buttons["Select Videos"]
        XCTAssertTrue(select.waitForExistence(timeout: 4), app.debugDescription)
        select.tap()
        XCTAssertTrue(app.buttons["Select All"].waitForExistence(timeout: 4), app.debugDescription)
    }

    @MainActor
    private func launch() throws -> XCUIApplication {
        let environment = ProcessInfo.processInfo.environment
        guard let url = environment["INDEX_URL"], let token = environment["INDEX_TOKEN"] else {
            throw XCTSkip("Run scripts/test-ios.sh, which starts the index server this test needs.")
        }
        let app = XCUIApplication()
        // Launch arguments win over saved settings and are not saved themselves.
        app.launchArguments = ["-indexServerURL", url, "-indexServerToken", token]
        app.launch()
        return app
    }

    /// Reads the "0:41 / 3:32" label under the video.
    @MainActor
    private func waitForPosition(_ app: XCUIApplication, atLeast seconds: Int) -> Bool {
        let label = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "[0-9:]+ / [0-9:]+")).firstMatch
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if label.exists, let position = label.label.components(separatedBy: " / ").first {
                let value = position.split(separator: ":").reduce(0) { $0 * 60 + (Int($1) ?? 0) }
                if value >= seconds { return true }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return false
    }

    @MainActor
    private func waitForLabel(_ element: XCUIElement, _ label: String) -> Bool {
        let predicate = NSPredicate(format: "label == %@", label)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter().wait(for: [expectation], timeout: 4) == .completed
    }

    @MainActor
    private func unfavoriteIfListed(_ title: String, app: XCUIApplication) {
        let button = app.buttons[title]
        guard button.exists else { return }
        button.tap()
        if app.buttons["Favorited"].waitForExistence(timeout: 4) {
            app.buttons["Favorited"].tap()
            XCTAssertTrue(app.buttons["Favorite"].waitForExistence(timeout: 4))
        }
        let back = app.navigationBars.buttons["BackButton"]
        XCTAssertTrue(back.waitForExistence(timeout: 4))
        back.tap()
        XCTAssertTrue(app.buttons["favorites-filter"].waitForExistence(timeout: 4))
    }

    @MainActor
    private func attach(_ app: XCUIApplication, name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
