import XCTest

@testable import Ohm

@MainActor
final class OrbitCommandPaletteTests: XCTestCase {
    func testDefaultCommandBarModePersistence() {
        let suiteName = "ohm.tests.commandbar.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = BrowserDeviceAppearanceStore(defaults: defaults)
        XCTAssertEqual(store.defaultCommandBarMode, .search)

        store.defaultCommandBarMode = .ask
        let reloaded = BrowserDeviceAppearanceStore(defaults: defaults)
        XCTAssertEqual(reloaded.defaultCommandBarMode, .ask)
    }

    func testTwoWayTabModeTogglePreservesTypedQuery() {
        let controller = OrbitCommandPaletteController()
        controller.open(mode: .search, canUseAsk: true, initialQuery: "https://example.com")
        XCTAssertEqual(controller.mode, .search)
        XCTAssertTrue(controller.selectAllOnFocus)

        controller.query = "compare flight prices"
        XCTAssertTrue(controller.toggleMode(canUseAsk: true))
        XCTAssertEqual(controller.mode, .ask)
        XCTAssertEqual(controller.query, "compare flight prices")
        XCTAssertFalse(controller.selectAllOnFocus)

        XCTAssertTrue(controller.toggleMode(canUseAsk: true))
        XCTAssertEqual(controller.mode, .search)
        XCTAssertEqual(controller.query, "compare flight prices")
    }

    func testTabDoesNotToggleOnCommandsOrWhenAskUnavailable() {
        let controller = OrbitCommandPaletteController()
        controller.open(mode: .search, canUseAsk: true, initialQuery: "")
        controller.query = "> sidebar"
        XCTAssertFalse(controller.toggleMode(canUseAsk: true))
        XCTAssertEqual(controller.mode, .search)

        controller.query = "hello"
        XCTAssertFalse(controller.toggleMode(canUseAsk: false))
        XCTAssertEqual(controller.mode, .search)
    }

    func testOpenHonorsDefaultModeAndExplicitShortcutOverrides() {
        let controller = OrbitCommandPaletteController()

        // ⌘K / ⌘T (`mode: nil`) respects the persisted default mode when Ask is available.
        controller.open(mode: nil, canUseAsk: true, defaultMode: .ask, opensInNewTab: true)
        XCTAssertEqual(controller.mode, .ask)
        XCTAssertTrue(controller.opensInNewTab)

        // Private / locked windows fall back cleanly to `.search`.
        controller.open(mode: nil, canUseAsk: false, defaultMode: .ask)
        XCTAssertEqual(controller.mode, .search)

        // Explicit ⌘L (`mode: .search`) overrides an `.ask` default.
        controller.open(mode: .search, canUseAsk: true, defaultMode: .ask, initialQuery: "apple.com")
        XCTAssertEqual(controller.mode, .search)
        XCTAssertTrue(controller.selectAllOnFocus)

        // Explicit Ask (`mode: .ask`) overrides a `.search` default.
        controller.open(mode: .ask, canUseAsk: true, defaultMode: .search)
        XCTAssertEqual(controller.mode, .ask)
    }

    func testAskDispatchForegroundVsBackgroundWorkingShelf() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = OhmLocalArchive<[BrowserAskThread]>(url: dir.appending(path: "threads.json"))
        let backend = HoldingAskBackend()
        let store = AskSessionStore(
            local: backend,
            remote: backend,
            deviceLink: DeviceLinkSessionStore(bridge: OhmDeviceLinkBridge(), hosting: nil),
            archive: archive
        )

        var openedInSidebar: [UUID] = []

        func dispatch(prompt: String, background: Bool) -> BrowserAskThread {
            let thread = store.startTask(prompt: prompt, select: false)
            if !background {
                openedInSidebar.append(thread.id)
            }
            return thread
        }

        // Foreground Return dispatches and opens in the right-hand Ask sidebar.
        let foreground = dispatch(prompt: "Summarize this page", background: false)
        XCTAssertEqual(openedInSidebar, [foreground.id])
        XCTAssertEqual(store.thread(foreground.id)?.lifecycleState, .working)

        // Background ⌘Return launches straight into the Working shelf without opening the sidebar.
        let background = dispatch(prompt: "Audit build times", background: true)
        XCTAssertEqual(openedInSidebar, [foreground.id])
        let buckets = store.triageBuckets(workingShelfEnabled: true)
        XCTAssertTrue(buckets.working.contains { $0.id == background.id })
        XCTAssertTrue(store.shellStatusThreads().contains { $0.id == background.id })

        store.stop(foreground.id)
        store.stop(background.id)
    }
}

@MainActor
private final class HoldingAskBackend: BrowserAskBackend {
    func providers() async -> [BrowserAskProvider] { [] }
    func run(_ _: BrowserAskTurnRequest) -> AsyncStream<BrowserAskEvent> {
        AsyncStream { _ in }
    }
    func stop(threadID _: UUID, turnID _: UUID, remoteSessionID _: UUID?, hostDeviceID _: UUID?) async {}
    func answer(approvalID _: UUID, allowed _: Bool, hostDeviceID _: UUID?) async {}
    func shutdown() async {}
}
