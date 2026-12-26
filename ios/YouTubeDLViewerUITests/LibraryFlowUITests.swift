import XCTest

/// Drives the sample library: grid, detail, watch state, favorites, playback, search, and settings.
///
/// Requires the archive from `scripts/make-sample-archive.sh` at `/tmp/youtube-dl-viewer-sample`,
/// including a real mp4 for the Rick Astley file, and an index server that already has that folder.
/// `--library` selects the video folder for this launch. The catalog comes from the index server.
final class LibraryFlowUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testBrowseDetailPlaybackAndSearch() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--library", "/tmp/youtube-dl-viewer-sample"]
        app.launch()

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
        XCTAssertTrue(app.buttons["Björk — Live in Reykjavik"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["Never Gonna Give You Up"].exists)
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
