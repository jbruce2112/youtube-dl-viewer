import XCTest

/// Checks that a video shows a moving picture, not only sound, wherever the player goes and whichever video came before.
///
/// Run it with `scripts/test-ios.sh`. Every clip there is a test pattern that never holds still.
final class PlayerPictureUITests: XCTestCase {
    private let h264 = "Never Gonna Give You Up"
    private let otherH264 = "Lecture Notes"
    private let vp9 = "Björk — Live in Reykjavik"
    private let av1 = "AV1 Clip"

    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    @MainActor
    func testPictureAfterClosingThePlayer() throws {
        let app = try launch()
        for title in [h264, otherH264, vp9, av1, h264] {
            play(title, app)
            expectPicture(.detail, app, "\(title), after closing the last video")
            app.buttons["Close the player"].tap()
            goBack(app)
        }
    }

    @MainActor
    func testPictureForAV1InEveryContainer() throws {
        let app = try launch()
        for title in [av1, "AV1 in webm", "AV1 in mp4"] {
            play(title, app)
            expectPicture(.detail, app, title)
            app.buttons["Close the player"].tap()
            goBack(app)
        }
    }

    /// The simulator has no VP9 hardware, so this covers VP9 in software.
    @MainActor
    func testPictureForVP9InEveryContainer() throws {
        let app = try launch()
        for title in [vp9, "VP9 in mkv", "VP9 in mp4", "VP9 10 bit"] {
            play(title, app)
            expectPicture(.detail, app, title)
            app.buttons["Forward 10 seconds"].tap()
            expectPicture(.detail, app, "\(title), after a skip")
            app.buttons["Close the player"].tap()
            goBack(app)
        }
    }

    @MainActor
    func testPictureWhenAnotherVideoIsInTheMiniPlayer() throws {
        let app = try launch()
        for title in [h264, otherH264, vp9, av1, h264] {
            play(title, app)
            expectPicture(.detail, app, "\(title), started over the mini player")
            goBack(app)
            expectPicture(.mini, app, "\(title), in the mini player")
        }
    }

    @MainActor
    func testPictureFollowsTheVideoBetweenScreens() throws {
        let app = try launch()
        for title in [h264, vp9, av1] {
            play(title, app)
            expectPicture(.detail, app, "\(title), first")
            goBack(app)
            expectPicture(.mini, app, "\(title), in the mini player")
            app.buttons[otherH264].tap()
            expectPicture(.mini, app, "\(title), with another video selected")
            app.buttons["Show the video that's playing"].tap()
            expectPicture(.detail, app, "\(title), back from the mini player")
            app.buttons["Full screen"].tap()
            expectPicture(.fullScreen, app, "\(title), full screen")
            app.buttons["Leave full screen"].tap()
            expectPicture(.detail, app, "\(title), after full screen")
            app.buttons["Close the player"].tap()
            goBack(app)
        }
    }

    /// The picture moves while the video is still opening.
    @MainActor
    func testPictureWhenLeavingRightAway() throws {
        let app = try launch()
        for title in [h264, vp9, av1, otherH264] {
            play(title, app)
            goBack(app)
            app.buttons["Show the video that's playing"].tap()
            expectPicture(.detail, app, "\(title), left and came back while opening")
            goBack(app)
            expectPicture(.mini, app, "\(title), in the mini player after that")
        }
    }

    private enum Place { case detail, mini, fullScreen }

    @MainActor
    private func launch() throws -> XCUIApplication {
        let (url, token) = try TestServer.address()
        let app = XCUIApplication()
        app.launchArguments = ["-indexServerURL", url, "-indexServerToken", token, "-favoritesOnly", "NO", "-libraryLayout", "grid"]
        app.launch()
        XCTAssertTrue(app.buttons[h264].waitForExistence(timeout: 20), app.debugDescription)
        return app
    }

    @MainActor
    private func play(_ title: String, _ app: XCUIApplication) {
        XCTAssertTrue(app.buttons[title].waitForExistence(timeout: 5), title)
        app.buttons[title].tap()
        let start = app.buttons.matching(NSPredicate(format: "label IN {'Play from Start', 'Mark Watched', 'Mark Unwatched'}")).firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 5), title)
        let fromStart = app.buttons["Play from Start"]
        if fromStart.exists {
            fromStart.tap()
        } else {
            // The mini player has a Play button too while it is paused. The large one is the detail screen's.
            app.buttons.matching(identifier: "Play").allElementsBoundByIndex.max { $0.frame.width < $1.frame.width }?.tap()
        }
        XCTAssertTrue(app.sliders["Playback position"].waitForExistence(timeout: 8), title)
    }

    @MainActor
    private func goBack(_ app: XCUIApplication) {
        app.navigationBars.buttons["BackButton"].tap()
        XCTAssertTrue(app.buttons["favorites-filter"].waitForExistence(timeout: 4))
    }

    /// Passes once two looks in a row show a picture that is not black and is not the same.
    @MainActor
    private func expectPicture(_ place: Place, _ app: XCUIApplication, _ what: String, line: UInt = #line) {
        var last: [UInt8] = []
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
            let screenshot = XCUIScreen.main.screenshot()
            guard let area = area(place, app), let pixels = Self.pixels(screenshot.image, area) else { continue }
            let lit = pixels.filter { $0 > 60 }.count
            let changed = zip(pixels, last).filter { abs(Int($0) - Int($1)) > 40 }.count
            if last.count == pixels.count, lit > pixels.count / 5, changed > pixels.count / 200 { return }
            last = pixels
        }
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "no picture: \(what)"
        shot.lifetime = .keepAlways
        add(shot)
        XCTFail("No moving picture: \(what)", line: line)
    }

    /// The middle of the video, in points.
    @MainActor
    private func area(_ place: Place, _ app: XCUIApplication) -> CGRect? {
        switch place {
        case .detail:
            let slider = app.sliders["Playback position"]
            let pause = app.buttons["Back 10 seconds"]
            guard slider.exists, pause.exists else { return nil }
            let width = slider.frame.width
            let height = width * 9 / 16
            return CGRect(x: slider.frame.minX, y: pause.frame.midY - 30 - height, width: width, height: height)
                .insetBy(dx: width / 8, dy: height / 8)
        case .mini:
            let mini = app.buttons["Show the video that's playing"]
            guard mini.exists else { return nil }
            return CGRect(x: mini.frame.minX, y: mini.frame.midY - 27, width: 96, height: 54).insetBy(dx: 10, dy: 8)
        case .fullScreen:
            guard app.buttons["Leave full screen"].exists else { return nil }
            let slider = app.sliders["Playback position"]
            guard slider.exists else { return nil }
            let middle = CGPoint(x: app.frame.midX, y: slider.frame.minY / 2)
            return CGRect(x: middle.x - 150, y: middle.y - 60, width: 300, height: 120)
        }
    }

    private static func pixels(_ image: UIImage, _ area: CGRect) -> [UInt8]? {
        let scaled = area.applying(CGAffineTransform(scaleX: image.scale, y: image.scale))
        guard let cropped = image.cgImage?.cropping(to: scaled) else { return nil }
        let width = 96, height = 54
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
        // The fourth byte of each pixel is unused.
        return bytes.enumerated().filter { $0.offset % 4 != 3 }.map(\.element)
    }
}
