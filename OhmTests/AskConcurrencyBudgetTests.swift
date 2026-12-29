import OhmCore
import XCTest

@testable import Ohm

final class AskConcurrencyBudgetTests: XCTestCase {
    func testMemoryRaisesTheBudgetAndPressureLowersItWithinBounds() {
        let tiers = [(0, 4), (16, 4), (17, 6), (32, 6), (33, 8), (64, 8), (65, 12), (512, 12)]
        for (memory, calm) in tiers {
            func budget(_ pressure: DeviceMemoryPressure) -> Int {
                AskConcurrencyBudget.maxConcurrentLocalTurns(physicalMemoryGB: memory, pressure: pressure)
            }
            XCTAssertEqual(budget(.normal), calm, "\(memory) GB")
            XCTAssertEqual(budget(.warning), calm / 2, "\(memory) GB")
            XCTAssertEqual(budget(.critical), 2, "\(memory) GB")
        }
    }
}
