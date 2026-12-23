import CryptoKit
import Foundation
import Security

/// What a passkey does as WebAuthn says, for Ohm's own pages and for the system's AutoFill alike. Who may ask, and
/// whether the person agreed, is settled before.
extension VaultPasskeyRecord {
    // MARK: - Actions - Making

    /// A new P-256 passkey for `rpId`, which nothing has kept yet.
    public static func make(
        rpId: String, userHandle: Data, userName: String, userDisplayName: String, spaceID: UUID,
        agentPolicy: VaultAgentPolicy? = nil
    ) throws -> VaultPasskeyRecord {
        VaultPasskeyRecord(
            metadata: VaultPasskeyMetadata(
                spaceID: spaceID, credentialID: try randomBytes(count: 32), rpId: rpId, userHandle: userHandle,
                userName: userName, userDisplayName: userDisplayName.isEmpty ? userName : userDisplayName,
                agentPolicy: agentPolicy, isBackupEligible: true),
            privateKeyData: P256.Signing.PrivateKey().derRepresentation)
    }

    /// What the site is told of a passkey just made.
    public func attestation(
        userVerified: Bool, isBackedUp: Bool
    ) throws -> (object: Data, authenticatorData: Data, publicKeySPKI: Data) {
        let key = try OhmVirtualPasskeyAuthenticator.importP256PrivateKey(from: privateKeyData).publicKey
        let data = Self.makeAttestationAuthenticatorData(
            rpId: metadata.rpId, signCount: metadata.signCount, credentialID: metadata.credentialID,
            cosePublicKey: Self.encodeCOSEP256PublicKey(key),
            flags: metadata.flags(userVerified: userVerified, isBackedUp: isBackedUp))
        return (Self.encodeNoneAttestationObject(authData: data), data, key.derRepresentation)
    }

    // MARK: - Actions - Signing in

    /// Signs in once. The count it signed with is yet to be noted.
    public func assertion(
        clientDataHash: Data, userVerified: Bool, isBackedUp: Bool, at date: Date = Date()
    ) throws -> (authenticatorData: Data, signature: Data, signCount: UInt32) {
        let count = metadata.nextSignCount(at: date)
        let data = Self.makeAssertionAuthenticatorData(
            rpId: metadata.rpId, signCount: count,
            flags: metadata.flags(userVerified: userVerified, isBackedUp: isBackedUp))
        let key = try OhmVirtualPasskeyAuthenticator.importP256PrivateKey(from: privateKeyData)
        return (data, try key.signature(for: data + clientDataHash).derRepresentation, count)
    }

    // MARK: - Actions - Encoding

    private static func makeAssertionAuthenticatorData(
        rpId: String,
        signCount: UInt32,
        flags: UInt8
    ) -> Data {
        var data = Data()
        data.reserveCapacity(37)
        data.append(contentsOf: SHA256.hash(data: Data(rpId.utf8)))
        data.append(flags)
        var counterBE = signCount.bigEndian
        data.append(Data(bytes: &counterBE, count: 4))
        return data
    }

    private static func makeAttestationAuthenticatorData(
        rpId: String,
        signCount: UInt32,
        credentialID: Data,
        cosePublicKey: Data,
        flags: UInt8
    ) -> Data {
        var data = Data()
        data.append(contentsOf: SHA256.hash(data: Data(rpId.utf8)))
        // AT (0x40) says a credential follows.
        data.append(flags | 0x40)
        var counterBE = signCount.bigEndian
        data.append(Data(bytes: &counterBE, count: 4))
        // Attested Credential Data: 16-byte AAGUID (all zeros) + 2-byte credIdLen + credId + COSE_Key
        data.append(Data(repeating: 0, count: 16))
        var lenBE = UInt16(credentialID.count).bigEndian
        data.append(Data(bytes: &lenBE, count: 2))
        data.append(credentialID)
        data.append(cosePublicKey)
        return data
    }

    /// Minimal deterministic CBOR encoder for ES256 COSE_Key:
    /// `{ 1: 2 (EC2), 3: -7 (ES256), -1: 1 (P-256), -2: x (32B), -3: y (32B) }`.
    private static func encodeCOSEP256PublicKey(_ publicKey: P256.Signing.PublicKey) -> Data {
        let raw = publicKey.rawRepresentation  // 64 bytes: x (32) || y (32)
        let x = raw.prefix(32)
        let y = raw.suffix(32)
        var out = Data()
        out.append(0xA5)  // CBOR map of 5 pairs
        out.append(contentsOf: [0x01, 0x02])  // 1 (kty): 2 (EC2)
        out.append(contentsOf: [0x03, 0x26])  // 3 (alg): -7 (ES256 -> major 1, value 6 => 0x26)
        out.append(contentsOf: [0x20, 0x01])  // -1 (crv): 1 (P-256)
        out.append(0x21)  // -2 (x)
        out.append(cborByteString(x))
        out.append(0x22)  // -3 (y)
        out.append(cborByteString(y))
        return out
    }

    /// Minimal CBOR encoder for `{ "fmt": "none", "attStmt": {}, "authData": bstr }`.
    private static func encodeNoneAttestationObject(authData: Data) -> Data {
        var out = Data()
        out.append(0xA3)  // CBOR map of 3 pairs
        out.append(cborTextString("fmt"))
        out.append(cborTextString("none"))
        out.append(cborTextString("attStmt"))
        out.append(0xA0)  // empty map {}
        out.append(cborTextString("authData"))
        out.append(cborByteString(authData))
        return out
    }

    private static func cborHeader(major: UInt8, length: Int) -> Data {
        let prefix = major << 5
        if length < 24 {
            return Data([prefix | UInt8(length)])
        } else if length <= Int(UInt8.max) {
            return Data([prefix | 24, UInt8(length)])
        } else if length <= Int(UInt16.max) {
            var val = UInt16(length).bigEndian
            var data = Data([prefix | 25])
            data.append(Data(bytes: &val, count: 2))
            return data
        } else {
            var val = UInt32(length).bigEndian
            var data = Data([prefix | 26])
            data.append(Data(bytes: &val, count: 4))
            return data
        }
    }

    private static func cborByteString(_ bytes: Data) -> Data {
        var data = cborHeader(major: 2, length: bytes.count)
        data.append(bytes)
        return data
    }

    private static func cborTextString(_ text: String) -> Data {
        let utf8 = Data(text.utf8)
        var data = cborHeader(major: 3, length: utf8.count)
        data.append(utf8)
        return data
    }

    private static func randomBytes(count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        guard status == errSecSuccess else {
            throw OhmVaultError.fillFailed("Secure random generation failed (status \(status)).")
        }
        return Data(bytes)
    }
}
