import CryptoKit
import Foundation
import Security

/// A Chrome Web Store package whose signatures check out: the archive inside
/// is the one the extension's own key and the store's key signed.
struct ChromeExtensionPackage: Sendable {
    // MARK: - Types

    enum Failure: Error { case malformed, unverified }

    /// The length-delimited fields of a protobuf message, the only kind the
    /// package's header uses.
    private struct Message {
        let fields: [(number: UInt64, data: Data)]

        init(_ data: Data) throws {
            let bytes = [UInt8](data)
            var fields: [(UInt64, Data)] = []
            var index = 0
            func varint() throws -> UInt64 {
                var value: UInt64 = 0
                for shift in stride(from: UInt64(0), to: 64, by: 7) {
                    guard index < bytes.count else { throw Failure.malformed }
                    let byte = bytes[index]
                    index += 1
                    value |= UInt64(byte & 0x7f) << shift
                    if byte < 0x80 { return value }
                }
                throw Failure.malformed
            }
            while index < bytes.count {
                let tag = try varint()
                let length = try varint()
                guard tag & 7 == 2, length <= UInt64(bytes.count - index) else { throw Failure.malformed }
                fields.append((tag >> 3, Data(bytes[index..<index + Int(length)])))
                index += Int(length)
            }
            self.fields = fields
        }

        func first(_ number: UInt64) throws -> Data {
            guard let field = fields.first(where: { $0.number == number }) else { throw Failure.malformed }
            return field.data
        }
    }

    // MARK: - Static Variables

    static let maximumSize = 256 << 20
    /// The SHA-256 of the key the Chrome Web Store signs every package with.
    static let storeKey = Data([
        0x61, 0xf7, 0xf2, 0xa6, 0xbf, 0xcf, 0x74, 0xcd, 0x0b, 0xc1, 0xfe, 0x24, 0x97, 0xcc, 0x9b, 0x04,
        0x25, 0x4c, 0x65, 0x8f, 0x79, 0xf2, 0x14, 0x53, 0x92, 0x86, 0x7e, 0xa8, 0x36, 0x63, 0x67, 0xcf,
    ])

    // MARK: - Variables

    /// The extension's files, as a ZIP archive.
    let archive: Data

    // MARK: - Initializers

    /// Verifies `package` as the extension `extensionID`, whose identifier is
    /// the start of its public key's hash spelled in the letters a to p.
    init(verifying package: Data, as extensionID: String, storeKey: Data = Self.storeKey) throws {
        guard package.count > 12, package.count <= Self.maximumSize, package.prefix(4) == Data("Cr24".utf8),
            Self.integer(in: package, at: 4) == 3
        else { throw Failure.malformed }
        let headerLength = Self.integer(in: package, at: 8)
        guard headerLength <= package.count - 12 else { throw Failure.malformed }
        let start = package.startIndex + 12
        let header = try Message(package[start..<start + headerLength])
        let archive = Data(package[(start + headerLength)...])
        let signedHeader = try header.first(10000)
        let identity = try Message(signedHeader).first(1)
        guard Self.identifier(identity) == extensionID else { throw Failure.unverified }

        let signed =
            Data("CRX3 SignedData\0".utf8) + withUnsafeBytes(of: UInt32(signedHeader.count).littleEndian) { Data($0) }
            + signedHeader + archive
        var ownKeySigned = false
        var storeSigned = false
        for proof in header.fields where proof.number == 2 || proof.number == 3 {
            let fields = try Message(proof.data)
            let key = try fields.first(1)
            let hash = Data(SHA256.hash(data: key))
            let isOwnKey = hash.prefix(16) == identity
            let isStoreKey = hash == storeKey
            guard isOwnKey || isStoreKey else { continue }
            let signature = try fields.first(2)
            let valid =
                proof.number == 2
                ? Self.rsa(key, signed: signed, signature: signature)
                : Self.ecdsa(key, signed: signed, signature: signature)
            guard valid else { throw Failure.unverified }
            ownKeySigned = ownKeySigned || isOwnKey
            storeSigned = storeSigned || isStoreKey
        }
        guard ownKeySigned, storeSigned else { throw Failure.unverified }
        self.archive = archive
    }

    // MARK: - Actions - Verification

    private static func rsa(_ key: Data, signed: Data, signature: Data) -> Bool {
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
        guard let key = SecKeyCreateWithData(key as CFData, attributes as CFDictionary, nil) else { return false }
        return SecKeyVerifySignature(
            key, .rsaSignatureMessagePKCS1v15SHA256, signed as CFData, signature as CFData, nil)
    }

    private static func ecdsa(_ key: Data, signed: Data, signature: Data) -> Bool {
        guard let key = try? P256.Signing.PublicKey(derRepresentation: key),
            let signature = try? P256.Signing.ECDSASignature(derRepresentation: signature)
        else { return false }
        return key.isValidSignature(signature, for: signed)
    }

    // MARK: - Actions - Reading

    private static func integer(in data: Data, at offset: Int) -> Int {
        let start = data.startIndex + offset
        return data[start..<start + 4].reversed().reduce(0) { $0 << 8 | Int($1) }
    }

    private static func identifier(_ identity: Data) -> String {
        String(decoding: identity.flatMap { [97 + $0 >> 4, 97 + $0 & 15] }, as: UTF8.self)
    }
}
