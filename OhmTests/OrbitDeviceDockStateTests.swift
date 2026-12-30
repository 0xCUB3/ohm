import OhmAgentRuntime
import XCTest

@testable import Ohm

/// Opening a device takes as long as it takes to boot, and the dock can close, lock or go to another device meanwhile.
/// Whatever comes late must not keep a device nobody sees, nor take one from who opened it again.
@MainActor
final class OrbitDeviceDockStateTests: XCTestCase {
    // MARK: - Tests

    func testADeviceThatOpensAfterTheDockClosedIsGivenUp() async throws {
        let (dock, leases, model) = makeDock()
        dock.open(deviceID: "phone")
        try await waitUntil("the phone to open") { leases.opening == ["phone"] }
        dock.close(in: model, ask: nil)
        leases.finish("phone")

        try await waitUntil("the phone to be given up") { leases.calls == ["take phone", "give up phone"] }
        XCTAssertNil(dock.activeDevice)
        // The menu it was picked from can still be open.
        dock.pick("phone")
        XCTAssertNil(dock.requestedDeviceID)
    }

    func testALateOpeningLeavesANewerOneOfTheSameDeviceAlone() async throws {
        let (dock, leases, model) = makeDock()
        dock.open(deviceID: "phone")
        try await waitUntil("the phone to open") { leases.opening == ["phone"] }
        dock.close(in: model, ask: nil)
        dock.open(deviceID: "phone")
        try await waitUntil("the phone to open again") { leases.opening == ["phone", "phone"] }
        leases.finish("phone")
        leases.finish("phone")

        try await waitUntil("the dock to show the phone") { dock.activeDevice?.id == "phone" }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(leases.held, ["phone"])
        XCTAssertFalse(leases.calls.contains("give up phone"))
    }

    func testAnotherDeviceTakesThePlaceOfTheLastOne() async throws {
        let (dock, leases, _) = makeDock()
        dock.open(deviceID: "phone")
        try await waitUntil("the phone to open") { leases.opening == ["phone"] }
        dock.pick("tablet")
        try await waitUntil("the tablet to open") { leases.opening.contains("tablet") }
        leases.finish("tablet")
        leases.finish("phone")
        try await waitUntil("only the tablet to be held") { leases.held == ["tablet"] && leases.opening.isEmpty }

        dock.pick("phone")
        try await waitUntil("the phone to open") { leases.opening == ["phone"] }
        leases.finish("phone")
        try await waitUntil("only the phone to be held") { leases.held == ["phone"] }
        XCTAssertEqual(dock.activeDevice?.id, "phone")
    }

    func testAWindowThatClosesItsDockLeavesTheDeviceToTheOther() async throws {
        let (_, source, model) = makeDock()
        let leases = OrbitDeviceLeases(source: source)
        let (first, second) = (OrbitDeviceDockState(leases: leases), OrbitDeviceDockState(leases: leases))
        first.open(deviceID: "phone")
        try await waitUntil("the phone to open") { source.opening == ["phone"] }
        source.finish("phone")
        try await waitUntil("the first window to show the phone") { first.activeDevice != nil }

        // Closing while the other window is still opening the same device doesn't take it from there either.
        second.open(deviceID: "phone")
        try await waitUntil("the phone to open again") { source.opening == ["phone"] }
        first.close(in: model, ask: nil)
        source.finish("phone")
        try await waitUntil("the second window to show the phone") { second.activeDevice != nil }
        first.open(deviceID: "phone")
        try await waitUntil("the phone to open once more") { source.opening == ["phone"] }
        source.finish("phone")
        try await waitUntil("both windows to show the phone") { first.activeDevice != nil }
        first.close(in: model, ask: nil)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(source.held, ["phone"])
        XCTAssertFalse(source.calls.contains("give up phone"))

        second.close(in: model, ask: nil)
        try await waitUntil("the last window to give the phone up") { source.held.isEmpty }
    }

    func testDevicesFoundAfterTheDockClosedOpenNone() async throws {
        let (dock, leases, model) = makeDock()
        dock.open(deviceID: nil)
        leases.running = "phone"
        async let late = dock.findDevices(rescanning: false)
        try await waitUntil("the search to begin") { leases.isSearching }
        dock.close(in: model, ask: nil)
        // Opened again before the first search ends, it goes by its own.
        dock.open(deviceID: nil)
        leases.finishSearch()
        _ = await late
        XCTAssertNil(dock.requestedDeviceID)
        XCTAssertEqual(leases.calls, [])

        async let current = dock.findDevices(rescanning: false)
        try await waitUntil("the next search to begin") { leases.isSearching }
        leases.finishSearch()
        _ = await current
        XCTAssertEqual(dock.requestedDeviceID, "phone")
    }

    // MARK: - Actions - Fixtures

    private func makeDock() -> (OrbitDeviceDockState, DeviceLeases, BrowserRootModel) {
        let browser = BrowserStore.hostingPages(.preview)
        let leases = DeviceLeases()
        let model = BrowserRootModel(
            browser: browser, pages: BrowserPagePool(browser: browser), chrome: BrowserChromeState(),
            spaceAccess: BrowserSpaceAccessController(core: browser.core, authenticator: DeviceOwner()),
            windowState: nil, startupBehavior: .lastActiveTab)
        return (OrbitDeviceDockState(leases: OrbitDeviceLeases(source: leases)), leases, model)
    }
}

/// Devices that open when the test says so.
@MainActor
private final class DeviceLeases: OrbitDeviceLeasing {
    private(set) var calls: [String] = []
    private(set) var held: Set<String> = []
    var running: String?
    private var openings: [(id: String, answer: CheckedContinuation<Void, Never>)] = []
    private var search: CheckedContinuation<Void, Never>?

    var opening: [String] { openings.map(\.id) }
    var isSearching: Bool { search != nil }

    func finish(_ id: String) {
        guard let index = openings.firstIndex(where: { $0.id == id }) else { return XCTFail("\(id) isn't opening.") }
        openings.remove(at: index).answer.resume()
    }

    func finishSearch() {
        search?.resume()
        search = nil
    }

    func devices(rescanning: Bool) async -> OhmDeviceDiscoveryReport {
        await withCheckedContinuation { search = $0 }
        return OhmDeviceDiscoveryReport(
            devices: running.map { [device($0)] } ?? [], xcodeAvailable: true, devicectlAvailable: true,
            androidAvailable: false)
    }

    func takeDevice(_ id: String) async throws -> OhmDeviceInfo {
        calls.append("take \(id)")
        await withCheckedContinuation { openings.append((id, $0)) }
        held.insert(id)
        return device(id)
    }

    func giveUpDevice(_ id: String) async {
        calls.append("give up \(id)")
        held.remove(id)
    }

    private func device(_ id: String) -> OhmDeviceInfo {
        OhmDeviceInfo(id: id, name: id, platform: .ios, state: .booted)
    }
}
