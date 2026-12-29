import XCTest

@testable import Ohm

@MainActor
final class BrowserPersistenceFlushTests: XCTestCase {
    // MARK: - Types

    private final class FlushRecorder: EngineBinding {
        let integration = BrowserEngineRegistration.chromium
        let flushed: XCTestExpectation

        init(flushed: XCTestExpectation) {
            self.flushed = flushed
        }

        func attach(to engines: Engines) {}
        func run(_ command: EngineCommand) {}
        func flushPersistentData() async { flushed.fulfill() }
    }

    // MARK: - Actions - Quitting

    /// A session that keeps changing never settles, so quitting gives up on
    /// its saves. The engines must already have written their cookies.
    func testQuittingFlushesEnginesBeforeSavesThatNeverSettle() async throws {
        let application = try BrowserMacApplication()
        let flushed = expectation(description: "engines flushed")
        application.browser.core.engines.register(FlushRecorder(flushed: flushed), isDefault: false)
        let space = try XCTUnwrap(application.browser.shownSpace)
        // Always queued ahead of a save's return to the main actor, so every pass finds a new edit.
        var edits = 0
        var isEditing = true
        func edit() {
            guard isEditing else { return }
            edits += 1
            application.browser.updateSpaceIdentity(
                space.id, name: "Edit \(edits)", symbol: space.settings.symbol, accent: space.settings.accent)
            DispatchQueue.main.async { edit() }
        }
        edit()
        let quit = Task { await application.flushPendingPersistenceBeforeQuit() }

        await fulfillment(of: [flushed], timeout: 2)
        isEditing = false
        await quit.value
    }
}
