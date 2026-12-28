import XCTest

extension XCUIApplication {
    /// Brings back the full screen controls if they are hidden, and taps one.
    ///
    /// They hide after 3 seconds of playing. On a busy Mac that can come between finding a button and tapping it, so
    /// this looks again until `result` shows that the tap arrived. A late tap only brings the controls back.
    @MainActor
    func tapFullScreenControl(
        _ label: String, until result: XCUIElement, file: StaticString = #filePath, line: UInt = #line
    ) {
        let show = buttons["Show controls"]
        for _ in 0..<8 {
            // Unlike `tap()`, a snapshot of a button that is gone is not a test failure.
            if let frame = try? buttons[label].snapshot().frame {
                coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: frame.midX, dy: frame.midY))
                    .tap()
                if result.waitForExistence(timeout: 2) { return }
            } else if show.exists {
                show.tap()
            } else {
                _ = show.waitForExistence(timeout: 1)
            }
        }
        XCTAssertTrue(result.exists, "\(label) did nothing\n\(debugDescription)", file: file, line: line)
    }
}
