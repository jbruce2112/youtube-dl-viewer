#if canImport(ImageIO)
import CoreGraphics
import ImageIO
import XCTest
@testable import YouTubeDLViewerCore

final class ThumbnailImageTests: XCTestCase {
    private func png(width: Int, height: Int) throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func size(_ width: Int, _ height: Int) throws -> [Int] {
        let image = try XCTUnwrap(ThumbnailImage.filling(width: 600, height: 338, data: png(width: width, height: height)))
        return [image.width, image.height]
    }

    func testShrinksToFillTheCard() throws {
        let wide = try size(1280, 720)
        XCTAssertLessThanOrEqual(wide[0], 602)
        XCTAssertGreaterThanOrEqual(wide[0], 600)
        XCTAssertGreaterThanOrEqual(wide[1], 337)
    }

    /// The card crops a tall picture, so the width has to stay sharp and the height may run over.
    func testTallPictureStillCoversTheWidth() throws {
        let tall = try size(720, 1280)
        XCTAssertGreaterThanOrEqual(tall[0], 599)
        XCTAssertGreaterThan(tall[1], 1000)
    }

    func testSmallPictureKeepsItsSize() throws {
        XCTAssertEqual(try size(320, 180), [320, 180])
    }

    func testRejectsBytesThatAreNotAnImage() {
        XCTAssertNil(ThumbnailImage.filling(width: 600, height: 338, data: Data("not an image".utf8)))
    }
}
#endif
