import Foundation
import OhmCore

extension VaultPasskeyMetadata {
    /// What a stored item says of its passkey, or nil when it isn't one.
    init?(account: String, stored: Data, using decoder: JSONDecoder = JSONDecoder()) {
        guard let metadata = try? decoder.decode(Self.self, from: stored),
            CredentialLibrary.account(of: metadata.id) == account
        else { return nil }
        self = metadata
    }
}

extension CredentialLibraryShelf.Label {
    /// A passkey's.
    init?(passkey account: String, metadata: Data) {
        guard let passkey = VaultPasskeyMetadata(account: account, stored: metadata) else { return nil }
        let used = passkey.lastUsedAt ?? passkey.createdAt
        self.init(
            id: passkey.id, spaceID: passkey.spaceID,
            subject: Data("\(passkey.rpId)/\(passkey.credentialIDBase64URL)".utf8), changedAt: used, updatedAt: used,
            progress: passkey.signCount)
    }
}
