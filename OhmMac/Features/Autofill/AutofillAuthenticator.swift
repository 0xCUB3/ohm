import Foundation
import LocalAuthentication

/// Asks before a saved password fills only on a Mac that has Touch ID, as
/// Safari does. Without a sensor the unlocked Mac is the person's word.
@MainActor
final class AutofillAuthenticator: BrowserDeviceAuthenticating {
    // MARK: - Variables

    private let system = SystemBrowserDeviceAuthenticator()

    /// Whether the Mac has a Touch ID sensor the person set up, even one out
    /// of reach under a closed lid, for which the system asks for the
    /// password instead.
    private var hasTouchID: Bool {
        let context = LAContext()
        var error: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) { return true }
        guard context.biometryType == .touchID, let code = error.flatMap({ LAError.Code(rawValue: $0.code) }) else {
            return false
        }
        return code != .biometryNotEnrolled && code != .biometryNotPaired
    }

    // MARK: - Actions - Authenticating

    func authenticate(reason: String) async throws -> Bool {
        guard hasTouchID else { return true }
        return try await system.authenticate(reason: reason)
    }
}
