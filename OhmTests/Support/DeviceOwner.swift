@testable import Ohm

/// Stands in for Touch ID: answers `approves`, after doing what happens while the person is asked.
@MainActor
final class DeviceOwner: BrowserDeviceAuthenticating {
    var approves = true
    var meanwhile: @MainActor () -> Void = {}
    private(set) var asked = 0

    func authenticate(reason: String) async throws -> Bool {
        asked += 1
        meanwhile()
        return approves
    }
}
