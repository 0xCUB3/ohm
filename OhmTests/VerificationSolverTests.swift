import XCTest

@testable import Ohm

final class VerificationSolverTests: XCTestCase {
    func testTilesSelectImagesMatchingThePromptAndSynonyms() async {
        let solver = VerificationSolver(
            classify: { data in
                switch String(decoding: data, as: UTF8.self) {
                case "traffic": return ["traffic light": 0.92]
                case "car": return ["car": 0.88]
                case "bike": return ["bicycle": 0.81]
                default: return ["tree": 0.2]
                }
            },
            recognizeText: { _ in "AB12" },
            transcribe: { _ in "hello world" })
        let images = [Data("traffic".utf8), Data("car".utf8), Data("bike".utf8), Data("tree".utf8)]
        let traffic = await solver.tiles(matching: "Select all images with traffic lights", images: images)
        XCTAssertEqual(traffic, [0])
        let bicycle = await solver.tiles(matching: "Please click each image containing a bicycle", images: images)
        XCTAssertEqual(bicycle, [2])
        let car = await solver.tiles(matching: "Select all squares with cars", images: images)
        XCTAssertEqual(car, [1])
    }

    func testTargetsStripPromptFramingAndSplitAlternatives() {
        XCTAssertEqual(VerificationSolver.targets(in: "Select all images with traffic lights"), ["traffic lights"])
        XCTAssertEqual(
            VerificationSolver.targets(in: "Please click each image containing a fire hydrant?"), ["fire hydrant"])
        XCTAssertEqual(
            VerificationSolver.targets(in: "Select all images with buses or taxis"), ["buses", "taxis"])
    }

    func testTextAndWordsTrimAndRejectEmptyAnswers() async {
        let solver = VerificationSolver(
            classify: { _ in [:] }, recognizeText: { _ in " 7x9k " }, transcribe: { _ in "  " })
        let text = await solver.text(in: Data("image".utf8))
        XCTAssertEqual(text, "7x9k")
        let words = await solver.words(in: Data("audio".utf8))
        XCTAssertNil(words)
    }
}
