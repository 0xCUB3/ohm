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

    func testLettingGoClosesPastTheDistanceOrWithAFlickDown() {
        XCTAssertTrue(drag(200).closes(at: 0))
        XCTAssertTrue(drag(30).closes(at: 1_500))
        XCTAssertFalse(drag(30).closes(at: 0))
        XCTAssertFalse(drag(200).closes(at: -600))
        XCTAssertFalse(drag(-200).closes(at: 1_500))
    }

    private func drag(_ height: CGFloat) -> OrbitMobilePictureDrag {
        OrbitMobilePictureDrag(translation: CGSize(width: 0, height: height))
    }
}
