import Foundation
import Observation

/// Whether the person's passwords, passkeys and codes are on all their devices,
/// through iCloud Keychain. It is on until they turn it off, which deletes
/// nothing anywhere: what is in iCloud stays there, and what is saved from then
/// on stays on this device. Turned on again, all of that goes to iCloud too.
@Observable
@MainActor
final class PasswordSync {
    // MARK: - Static Variables

    static let shared = PasswordSync()
    nonisolated private static let key = "ohm.passwords.syncs"

    /// The choice as code away from the main actor reads it.
    nonisolated static var isOn: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    // MARK: - Variables

    var isOn = PasswordSync.isOn {
        didSet {
            guard isOn != oldValue else { return }
            UserDefaults.standard.set(isOn, forKey: Self.key)
            Task { await SavedSignInWatch.active?.look(anew: true) }
        }
    }
}
