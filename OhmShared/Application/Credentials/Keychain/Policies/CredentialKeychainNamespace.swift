import Foundation

/// The Keychain services Ohm files secrets under: one library for the whole
/// browser, which no Space owns, so nothing that happens to a Space reaches a
/// password, code or passkey.
enum CredentialKeychainNamespace {
    // MARK: - Static Variables

    static let productionPrefix = ProductIdentity.serviceNamespace

    // MARK: - Actions - Library

    static func service(prefix: String = productionPrefix) -> String { "\(prefix).library.credential" }

    /// What logins hold beside their passwords, notes and code keys, one item
    /// per login under the login's own account.
    static func extrasService(prefix: String = productionPrefix) -> String { "\(service(prefix: prefix))-extras" }

    /// Passkeys: their private keys, with what they are for in the open.
    static func passkeysService(prefix: String = productionPrefix) -> String { "\(service(prefix: prefix))-passkeys" }

    /// When this device used each login and passkey, which stays on it.
    static func usesService(prefix: String = productionPrefix) -> String { "\(service(prefix: prefix))-used" }

    /// Which Spaces are locked now, for the AutoFill extension.
    static func locksService(prefix: String = productionPrefix) -> String { "\(service(prefix: prefix))-locked" }

    /// What became of the items of a Space that stay in iCloud for older
    /// builds, where they are not in the library under their own name.
    static func settledService(prefix: String = productionPrefix) -> String { "\(service(prefix: prefix))-settled" }

    // MARK: - Actions - Spaces

    /// Where builds before the library filed each Space's secrets.
    static func spacesPrefix(_ prefix: String = productionPrefix) -> String { "\(prefix).space." }

    static func service(ofSpace spaceID: UUID, prefix: String = productionPrefix) -> String {
        "\(spacesPrefix(prefix))\(spaceID.uuidString.lowercased()).credential"
    }
}
