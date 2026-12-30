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
            attach(app, name: "04-fullscreen")
            // The controls hide by themselves. A tap brings them back.
            XCTAssertTrue(app.buttons["Show controls"].waitForExistence(timeout: 10), app.debugDescription)
            app.tapFullScreenControl("Leave full screen", until: app.buttons["Full screen"])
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
        XCTAssertTrue(app.buttons["Save Index Server"].waitForExistence(timeout: 3), app.debugDescription)
        attach(app, name: "07-settings")
        // The version is the last row, and the form only makes the rows that are near the screen.
        app.swipeUp()
        let version = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Version'")).firstMatch
        XCTAssertTrue(version.waitForExistence(timeout: 3), app.debugDescription)
        attach(app, name: "07b-settings-version")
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

    /// The list here still has the older place.
    @MainActor
    func testResumeGoesOnWhereAnotherDeviceStopped() async throws {
        try await TestServer.watchElsewhere("Lecture Notes", position: 20)
        let app = try launch()
        let lecture = app.buttons["Lecture Notes"]
        XCTAssertTrue(lecture.waitForExistence(timeout: 20), app.debugDescription)
        lecture.tap()
        let resume = app.buttons["Resume"]
        XCTAssertTrue(resume.waitForExistence(timeout: 10), app.debugDescription)
        try await TestServer.watchElsewhere("Lecture Notes", position: 80)
        resume.tap()
        XCTAssertTrue(waitForPosition(app, atLeast: 78), app.debugDescription)
        XCTAssertLessThan(position(app), 100)
    }

    /// The server goes away while a video plays, so the last place can't be saved. The app sends it later, even after it
    /// was closed in between.
    @MainActor
    func testLastPlaceIsSavedOnceTheServerIsBack() async throws {
        let away = try TestServer.folder("INDEX_WORK").appendingPathComponent("server-away")
        defer { try? FileManager.default.removeItem(at: away) }
        let app = try launch()
        playFromStart("Lecture Notes", app)
        XCTAssertTrue(waitForPosition(app, atLeast: 9), app.debugDescription)
        try Data().write(to: away)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        // The player goes on for a while with what it has read already, and then says that it stopped.
        let stopped = app.staticTexts["Playback stopped before the end. Press Play to continue from here."]
        XCTAssertTrue(stopped.waitForExistence(timeout: 130), app.debugDescription)
        let last = position(app)
        app.buttons["Close the player"].tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        app.terminate()

        try FileManager.default.removeItem(at: away)
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let before = try await storedPosition("Lecture Notes")
        XCTAssertLessThan(before, Double(last) - 5, "The server was meant to miss the last place.")
        app.launch()
        XCTAssertTrue(app.buttons["Lecture Notes"].waitForExistence(timeout: 20), app.debugDescription)
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        let after = try await storedPosition("Lecture Notes")
        XCTAssertEqual(after, Double(last), accuracy: 5)
    }

    @MainActor
    private func storedPosition(_ title: String) async throws -> Double {
        let rows = try await request("GET", "videos")["rows"] as? [[String: Any]]
        return try XCTUnwrap(rows?.first { $0["title"] as? String == title }?["watchPosition"] as? Double)
    }

    /// The server finds a new video by itself. The app shows it when someone comes back to it.
    @MainActor
    func testNewVideoArrivesWhenTheAppComesBack() async throws {
        let archive = try archiveFolder()
        let file = archive.appendingPathComponent("Fresh Arrival.mp4")
        defer { try? FileManager.default.removeItem(at: file) }
        let app = try launch()
        XCTAssertTrue(app.buttons["Lecture Notes"].waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertFalse(app.buttons["Fresh Arrival"].exists)
        try Data("sample video bytes".utf8).write(to: file)
        try await rescanOnServer()
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.buttons["Fresh Arrival"].waitForExistence(timeout: 10), app.debugDescription)
        attach(app, name: "09-new-video")

        try FileManager.default.removeItem(at: file)
        try await rescanOnServer()
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.buttons["Fresh Arrival"].waitForNonExistence(timeout: 10), app.debugDescription)
    }

    @MainActor
    func testMissingVideosAreRemovedOnlyAfterAsking() async throws {
        let archive = try archiveFolder()
        try await rescanOnServer()
        let sample = try await videoCount()
        let clips = (1...14).map { archive.appendingPathComponent("Missing Clip \($0).mp4") }
        defer { clips.forEach { try? FileManager.default.removeItem(at: $0) } }
        for (index, clip) in clips.enumerated() { try Data(repeating: 1, count: 100 + index).write(to: clip) }
        try await rescanOnServer()
        let app = try launch()
        // The newest videos are on top, and the grid only makes the cards that are near the screen.
        let clip = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Missing Clip'")).firstMatch
        XCTAssertTrue(clip.waitForExistence(timeout: 20), app.debugDescription)
        let before = try await videoCount()
        XCTAssertEqual(before, sample + 14)
        for clip in clips { try FileManager.default.removeItem(at: clip) }

        app.buttons["Settings"].firstMatch.tap()
        let rescan = app.buttons["Rescan"].firstMatch
        XCTAssertTrue(rescan.waitForExistence(timeout: 5), app.debugDescription)
        rescan.tap()
        let question = app.alerts["14 Videos Are Missing"]
        XCTAssertTrue(question.waitForExistence(timeout: 15), app.debugDescription)
        attach(app, name: "10-missing-videos")
        question.buttons["Keep Them"].tap()
        XCTAssertTrue(question.waitForNonExistence(timeout: 5))
        let kept = try await videoCount()
        XCTAssertEqual(kept, sample + 14)

        rescan.tap()
        XCTAssertTrue(question.waitForExistence(timeout: 15), app.debugDescription)
        question.buttons["Remove from Library"].tap()
        var left = before
        for _ in 0..<40 where left != sample {
            try await Task.sleep(for: .milliseconds(250))
            left = try await videoCount()
        }
        XCTAssertEqual(left, sample)
        app.buttons["Done"].tap()
        XCTAssertTrue(clip.waitForNonExistence(timeout: 5), app.debugDescription)
    }

    @MainActor
    func testReconnectsWhenTheServerIsBack() throws {
        let work = try TestServer.folder("INDEX_WORK")
        let away = work.appendingPathComponent("server-away")
        defer { try? FileManager.default.removeItem(at: away) }
        let app = try launch()
        let notes = app.buttons["Lecture Notes"]
        XCTAssertTrue(notes.waitForExistence(timeout: 20), app.debugDescription)
        // Time to save the list that shows while the server is away.
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        app.terminate()
        try Data().write(to: away)
        RunLoop.current.run(until: Date().addingTimeInterval(2))

        app.launch()
        XCTAssertTrue(notes.waitForExistence(timeout: 20), app.debugDescription)
        attach(app, name: "11-server-away")
        notes.tap()
        let watched = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Mark '")).firstMatch
        XCTAssertFalse(watched.waitForExistence(timeout: 3), "The details come from the server.")
        XCTAssertTrue(app.staticTexts["Server Is Away"].waitForExistence(timeout: 20), app.debugDescription)
        attach(app, name: "11b-video-server-away")
        app.navigationBars.buttons["BackButton"].tap()
        let search = app.searchFields["Titles, channels, or filenames"]
        XCTAssertTrue(search.waitForExistence(timeout: 4), app.debugDescription)
        search.tap()
        search.typeText("lecture")
        XCTAssertTrue(app.buttons["Never Gonna Give You Up"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(notes.exists, "The saved list can be searched without the server.")
        attach(app, name: "11c-search-server-away")
        notes.tap()
        try FileManager.default.removeItem(at: away)
        // Still on the same video, without a tap.
        XCTAssertTrue(watched.waitForExistence(timeout: 60), app.debugDescription)
        attach(app, name: "12-server-back")
    }

    @MainActor
    func testStatusShowsTheLastBackupAndAFailedOne() throws {
        let work = try TestServer.folder("INDEX_WORK")
        let away = work.appendingPathComponent("server-away")
        let backups = work.appendingPathComponent("data/backups")
        let files = FileManager.default
        defer { try? files.removeItem(at: away) }
        func pause(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
        // The server tries a backup as soon as it starts.
        func restart(changing change: () throws -> Void) throws {
            try Data().write(to: away)
            pause(2)
            try change()
            try files.removeItem(at: away)
            pause(5)
        }
        func status(_ app: XCUIApplication) {
            let options = app.buttons["Library Options"]
            XCTAssertTrue(options.waitForExistence(timeout: 20), app.debugDescription)
            options.tap()
            app.buttons["Library Status"].tap()
        }
        func text(_ app: XCUIApplication, _ words: String) -> XCUIElement {
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
        }

        // A file where the folder belongs makes every copy fail.
        try restart {
            try? files.removeItem(at: backups)
            try Data().write(to: backups)
        }
        let app = try launch()
        status(app)
        XCTAssertTrue(text(app, "The server will try again.").waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(text(app, "No backup yet.").exists, app.debugDescription)
        attach(app, name: "20-backup-failed")
        app.terminate()

        try restart { try files.removeItem(at: backups) }
        app.launch()
        status(app)
        XCTAssertTrue(text(app, "Last backup: ").waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(text(app, "The server will try again.").exists, app.debugDescription)
        attach(app, name: "21-backup-made")
    }

    @MainActor
    func testMarkStaysWhileTheVideoIsInThePlayer() throws {
        let app = try launch()
        playFromStart("Lecture Notes", app)
        app.buttons["Forward 10 seconds"].tap()
        XCTAssertTrue(waitForPosition(app, atLeast: 10), app.debugDescription)
        app.buttons["Pause"].tap()
        app.buttons["Mark Watched"].tap()
        XCTAssertTrue(app.buttons["Mark Unwatched"].waitForExistence(timeout: 4))
        // The player reports its place every two seconds.
        XCTAssertFalse(app.buttons["Mark Watched"].waitForExistence(timeout: 6), "The player undid the mark.")
        app.buttons["Mark Unwatched"].tap()
        XCTAssertTrue(app.staticTexts["Unwatched"].waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Unwatched"].waitForNonExistence(timeout: 6), "The player undid the mark.")
    }

    @MainActor
    func testQuickSkipsAddUp() throws {
        let app = try launch()
        playFromStart("Lecture Notes", app)
        app.buttons["Pause"].tap()
        let forward = app.buttons["Forward 10 seconds"]
        XCTAssertTrue(forward.exists, app.debugDescription)
        // One tap event, so the test does not wait for the app in between. The simulator delivers only three of its four
        // taps, to any button, so three skips have to count here.
        forward.tap(withNumberOfTaps: 4, numberOfTouches: 1)
        XCTAssertTrue(waitForPosition(app, atLeast: 30), app.debugDescription)
        // Separate taps all arrive. The clock shows where the skips lead at once, so it also has to stay there.
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let before = position(app)
        XCTAssertGreaterThanOrEqual(before, 30, "The player did not get there.")
        for _ in 0..<4 { forward.tap() }
        XCTAssertTrue(waitForPosition(app, atLeast: before + 40), app.debugDescription)
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        XCTAssertGreaterThanOrEqual(position(app), before + 40, "The player did not get there.")
    }

    @MainActor
    func testVideoThatCannotOpenSaysSo() throws {
        let app = try launch()
        let broken = app.buttons["Broken File"]
        XCTAssertTrue(app.buttons["Lecture Notes"].waitForExistence(timeout: 20), app.debugDescription)
        for _ in 0..<4 where !(broken.exists && broken.isHittable) { app.swipeUp() }
        broken.tap()
        XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["Play"].tap()
        let problem = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'be played' OR label CONTAINS 'stopped before'")).firstMatch
        XCTAssertTrue(problem.waitForExistence(timeout: 20), app.debugDescription)
        attach(app, name: "20-cannot-open")
    }

    @MainActor
    private func playFromStart(_ title: String, _ app: XCUIApplication) {
        XCTAssertTrue(app.buttons[title].waitForExistence(timeout: 20), app.debugDescription)
        app.buttons[title].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Mark '")).firstMatch.waitForExistence(timeout: 5))
        let start = app.buttons["Play from Start"]
        (start.exists ? start : app.buttons["Play"]).tap()
        XCTAssertTrue(app.sliders["Playback position"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(waitForPosition(app, atLeast: 1), app.debugDescription)
    }

    private func archiveFolder() throws -> URL { try TestServer.folder("INDEX_ARCHIVE") }

    /// Asks the server directly, as another device would.
    @MainActor
    private func request(_ method: String, _ suffix: String) async throws -> [String: Any] {
        let (base, token) = try TestServer.address()
        func send(_ method: String, _ path: String) async throws -> [String: Any] {
            var request = URLRequest(url: try XCTUnwrap(URL(string: base + path)))
            request.httpMethod = method
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if method != "GET" { request.httpBody = Data("{}".utf8) }
            let (data, _) = try await URLSession.shared.data(for: request)
            return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let catalog = try await send("GET", "/v1/catalog")
        let library = try XCTUnwrap((catalog["libraries"] as? [[String: Any]])?.first?["database"] as? String)
        return try await send(method, "/v1/libraries/\(library)/\(suffix)")
    }

    @MainActor
    private func rescanOnServer() async throws {
        _ = try await request("POST", "rescan")
        for _ in 0..<60 {
            if try await request("GET", "rescan")["running"] as? Bool == false { return }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTFail("The rescan did not finish.")
    }

    @MainActor
    private func videoCount() async throws -> Int {
        let answer = try await request("GET", "count")
        return try XCTUnwrap(answer["count"] as? Int)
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
    func testCommentsTagsAndLibraryStatus() throws {
        let app = try launch()
        let rick = app.buttons["Never Gonna Give You Up"]
        let radio = app.buttons["Radio Hour"]
        XCTAssertTrue(rick.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(radio.exists, app.debugDescription)
        attach(app, name: "10-grid-with-sound-only")

        rick.tap()
        XCTAssertTrue(app.staticTexts["360p (640×360)"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["H.264"].exists, app.debugDescription)
        let comment = app.staticTexts["A made-up comment for the test."]
        XCTAssertTrue(comment.waitForExistence(timeout: 5), app.debugDescription)
        attach(app, name: "11-detail")
        app.swipeUp()
        attach(app, name: "12-comments")
        app.swipeDown()

        app.buttons["Test Footage"].tap()
        XCTAssertTrue(radio.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(rick.waitForExistence(timeout: 5), app.debugDescription)
        attach(app, name: "13-collection")

        app.buttons["Collections"].tap()
        let all = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "All Videos")).firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 5), app.debugDescription)
        attach(app, name: "14-collections")
        all.tap()
        XCTAssertTrue(radio.waitForExistence(timeout: 5), app.debugDescription)

        app.buttons["Library Options"].tap()
        app.buttons["Library Status"].tap()
        XCTAssertTrue(app.staticTexts["Running time"].waitForExistence(timeout: 5)
            || app.otherElements.matching(NSPredicate(format: "label BEGINSWITH %@", "Running time")).firstMatch.exists,
            app.debugDescription)
        attach(app, name: "16-status-top")
        let unread = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Files the server couldn't read")).firstMatch
        for page in 0..<8 where !unread.isHittable {
            app.swipeUp()
            attach(app, name: "17-status-\(page)")
        }
        unread.tap()
        app.swipeUp()
        attach(app, name: "18-status-cleanup")
        // The grid behind the sheet has a button with this name too.
        app.collectionViews.buttons["Broken File"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Broken File.mp4"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Couldn't be read"].exists, app.debugDescription)
        attach(app, name: "19-opened-from-status")
    }

    @MainActor
    private func launch() throws -> XCUIApplication {
        let (url, token) = try TestServer.address()
        let app = XCUIApplication()
        // Launch arguments win over saved settings and are not saved themselves.
        app.launchArguments = ["-indexServerURL", url, "-indexServerToken", token, "-libraryLayout", "grid"]
        app.launch()
        return app
    }

    /// Reads the "0:41 / 3:32" label under the video.
    @MainActor
    private func waitForPosition(_ app: XCUIApplication, atLeast seconds: Int) -> Bool {
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if position(app) >= seconds { return true }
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
