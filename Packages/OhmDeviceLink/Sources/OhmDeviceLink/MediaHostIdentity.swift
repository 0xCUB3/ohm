#if os(macOS)
    import CryptoKit
    import Foundation
    import Security
    import Synchronization

    /// The self-signed P-256 certificate this Mac's media port shows, made when first needed and never kept. Viewers pin
    /// the hash that comes with each offer.
    struct MediaHostIdentity: @unchecked Sendable {
        // MARK: - Types

        private enum DER {
            static func length(_ n: Int) -> [UInt8] {
                if n < 0x80 { return [UInt8(n)] }
                var bytes: [UInt8] = []
                var value = n
                while value > 0 {
                    bytes.insert(UInt8(value & 0xFF), at: 0)
                    value >>= 8
                }
                return [0x80 | UInt8(bytes.count)] + bytes
            }
            static func tlv(_ tag: UInt8, _ body: [UInt8]) -> [UInt8] { [tag] + length(body.count) + body }
            static func seq(_ items: [UInt8]...) -> [UInt8] { tlv(0x30, items.flatMap { $0 }) }
            static func set(_ items: [UInt8]...) -> [UInt8] { tlv(0x31, items.flatMap { $0 }) }
            static func oid(_ bytes: [UInt8]) -> [UInt8] { tlv(0x06, bytes) }
            static func utf8(_ text: String) -> [UInt8] { tlv(0x0C, Array(text.utf8)) }
            static func bits(_ bytes: [UInt8]) -> [UInt8] { tlv(0x03, [0x00] + bytes) }
            static func int(_ bytes: [UInt8]) -> [UInt8] {
                var value = bytes
                while value.count > 1 && value[0] == 0 && (value[1] & 0x80) == 0 { value.removeFirst() }
                if (value.first ?? 0) & 0x80 != 0 { value.insert(0, at: 0) }
                return tlv(0x02, value)
            }
            static func utcTime(_ date: Date) -> [UInt8] {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = TimeZone(secondsFromGMT: 0)
                formatter.dateFormat = "yyMMddHHmmss'Z'"
                return tlv(0x17, Array(formatter.string(from: date).utf8))
            }
        }

        // MARK: - Static Variables

        private static let cached = Mutex<MediaHostIdentity?>(nil)

        static var current: MediaHostIdentity? {
            cached.withLock { cached in
                if cached == nil { cached = make() }
                return cached
            }
        }

        // MARK: - Variables

        let identity: sec_identity_t
        let certSHA256: Data

        // MARK: - Actions

        private static func make() -> MediaHostIdentity? {
            let key = P256.Signing.PrivateKey()
            let ecdsaSHA256 = DER.seq(DER.oid([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02]))
            let name = DER.seq(DER.set(DER.seq(DER.oid([0x55, 0x04, 0x03]), DER.utf8("ohm-media"))))
            let now = Date()
            let validity = DER.seq(
                DER.utcTime(now.addingTimeInterval(-3_600)), DER.utcTime(now.addingTimeInterval(365 * 86_400)))
            let ecPubOID = DER.oid([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01])
            let p256OID = DER.oid([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07])
            let spki = DER.seq(DER.seq(ecPubOID, p256OID), DER.bits(Array(key.publicKey.x963Representation)))
            let tbs = DER.seq(
                DER.tlv(0xA0, DER.int([2])),
                DER.int((0..<8).map { _ in UInt8.random(in: 0...255) }),
                ecdsaSHA256, name, validity, name, spki)
            guard let signature = try? key.signature(for: Data(tbs)) else { return nil }
            let certDER = Data(DER.seq(tbs, ecdsaSHA256, DER.bits(Array(signature.derRepresentation))))
            let certSHA256 = Data(SHA256.hash(data: certDER))
            let sec1DER = Data(
                DER.seq(
                    DER.int([1]),
                    DER.tlv(0x04, Array(key.rawRepresentation)),
                    DER.tlv(0xA0, p256OID),
                    DER.tlv(0xA1, DER.bits(Array(key.publicKey.x963Representation)))))
            let kcPath = FileManager.default.temporaryDirectory
                .appendingPathComponent("ohm-media-\(UUID().uuidString).keychain-db").path
            var kc: SecKeychain?
            guard SecKeychainCreate(kcPath, 4, "temp", false, nil, &kc) == errSecSuccess, let kc else { return nil }
            defer {
                SecKeychainDelete(kc)
                try? FileManager.default.removeItem(atPath: kcPath)
            }
            var certItems: CFArray?
            var certFmt = SecExternalFormat.formatX509Cert
            var certType = SecExternalItemType.itemTypeCertificate
            guard SecItemImport(certDER as CFData, nil, &certFmt, &certType, [], nil, kc, &certItems) == errSecSuccess,
                let cert = (certItems as? [SecCertificate])?.first
            else { return nil }
            var keyItems: CFArray?
            var keyFmt = SecExternalFormat.formatOpenSSL
            var keyType = SecExternalItemType.itemTypePrivateKey
            guard SecItemImport(sec1DER as CFData, nil, &keyFmt, &keyType, [], nil, kc, &keyItems) == errSecSuccess
            else {
                return nil
            }
            var identity: SecIdentity?
            guard SecIdentityCreateWithCertificate(kc, cert, &identity) == errSecSuccess,
                let identity, let secIdentity = sec_identity_create(identity)
            else { return nil }
            return MediaHostIdentity(identity: secIdentity, certSHA256: certSHA256)
        }
    }
#endif
