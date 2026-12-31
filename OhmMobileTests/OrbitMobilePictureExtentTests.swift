import XCTest

@testable import OhmMobile

final class OrbitMobilePictureExtentTests: XCTestCase {
    func testDecodingKeepsEveryPictureWithinTheBudgetAndATallOneReadable() {
        XCTAssertEqual(OrbitMobilePictureExtent(size: CGSize(width: 1_600, height: 1_000)).decodedSide, 1_600)

        let screenshot = decoded(CGSize(width: 1_280, height: 16_000))
        XCTAssertGreaterThan(screenshot.width, 900)
        let photo = decoded(CGSize(width: 8_000, height: 6_000))
        let strip = decoded(CGSize(width: 900, height: 90_000))
        for size in [screenshot, photo, strip] {
            XCTAssertLessThanOrEqual(size.width * size.height, OrbitMobilePictureExtent.maxPixels)
            XCTAssertLessThanOrEqual(max(size.width, size.height), OrbitMobilePictureExtent.maxSide)
        }
    }

    func testOnlyAnAnimationWithinTheBudgetPlays() {
        let recording = CGSize(width: 1_200, height: 800)
        XCTAssertTrue(OrbitMobilePictureExtent(size: recording, frameCount: 240).animates)
        XCTAssertFalse(OrbitMobilePictureExtent(size: recording, frameCount: 1).animates)
        XCTAssertFalse(OrbitMobilePictureExtent(size: recording, frameCount: 5_000).animates)
        XCTAssertFalse(OrbitMobilePictureExtent(size: CGSize(width: 8_000, height: 8_000), frameCount: 2).animates)
    }

    private func decoded(_ size: CGSize) -> CGSize {
        let scale = CGFloat(OrbitMobilePictureExtent(size: size).decodedSide) / max(size.width, size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }
}
