import XCTest

@testable import OhmMobile

final class OrbitMobilePictureDragTests: XCTestCase {
    func testOnlyADownwardMovementOnAnUnzoomedPictureStartsADrag() {
        let down = CGPoint(x: 40, y: 300)
        XCTAssertTrue(OrbitMobilePictureDrag.begins(at: down, zoomScale: 1))
        XCTAssertFalse(OrbitMobilePictureDrag.begins(at: down, zoomScale: 2))
        XCTAssertFalse(OrbitMobilePictureDrag.begins(at: CGPoint(x: 0, y: -300), zoomScale: 1))
        XCTAssertFalse(OrbitMobilePictureDrag.begins(at: CGPoint(x: -300, y: 200), zoomScale: 1))
    }
}
