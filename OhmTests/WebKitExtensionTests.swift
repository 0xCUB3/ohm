import CryptoKit
import Security
import WebKit
import XCTest

@testable import Ohm

@available(macOS 15.4, *)
@MainActor
final class WebKitExtensionTests: XCTestCase {
    // MARK: - Types

    /// A Chrome Web Store package signed by keys of its own.
    private struct SignedPackage {
        let own: SecKey
        let store = P256.Signing.PrivateKey()
        let identity: Data
        var storeKey: Data { Data(SHA256.hash(data: store.publicKey.derRepresentation)) }
        var extensionID: String {
            String(decoding: identity.flatMap { [97 + $0 >> 4, 97 + $0 & 15] }, as: UTF8.self)
        }
        private let ownKey: Data

        init() throws {
            let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048] as CFDictionary
            own = try XCTUnwrap(SecKeyCreateRandomKey(attributes, nil))
            let key = try XCTUnwrap(SecKeyCopyPublicKey(own))
            ownKey = try XCTUnwrap(SecKeyCopyExternalRepresentation(key, nil)) as Data
            identity = Data(SHA256.hash(data: ownKey).prefix(16))
        }

        func data(archive: Data, signing signed: Data? = nil, includesStore: Bool = true) throws -> Data {
            let header = Self.field(1, identity)
            let message =
                Data("CRX3 SignedData\0".utf8) + Self.integer(header.count) + header + (signed ?? archive)
            let ownSignature = try XCTUnwrap(
                SecKeyCreateSignature(own, .rsaSignatureMessagePKCS1v15SHA256, message as CFData, nil) as Data?)
            var proofs = Self.field(2, Self.field(1, ownKey) + Self.field(2, ownSignature))
            if includesStore {
                let signature = try store.signature(for: message).derRepresentation
                proofs += Self.field(3, Self.field(1, store.publicKey.derRepresentation) + Self.field(2, signature))
            }
            proofs += Self.field(10000, header)
            return Data("Cr24".utf8) + Self.integer(3) + Self.integer(proofs.count) + proofs + archive
        }

        private static func integer(_ value: Int) -> Data {
            withUnsafeBytes(of: UInt32(value).littleEndian) { Data($0) }
        }

        private static func field(_ number: Int, _ data: Data) -> Data {
            varint(number << 3 | 2) + varint(data.count) + data
        }

        private static func varint(_ value: Int) -> Data {
            var value = value
            var bytes = Data()
            while value >= 0x80 {
                bytes.append(UInt8(value & 0x7f | 0x80))
                value >>= 7
            }
            return bytes + [UInt8(value)]
        }
    }

    private final class Delegate: NSObject, WKWebExtensionControllerDelegate {}

    // MARK: - Actions - Packages

    func testOnlyAPackageBothKeysSignedForItsOwnIdentifierVerifies() throws {
        let package = try SignedPackage()
        let archive = Data("the extension's files".utf8)
        func verify(_ data: Data, as id: String? = nil) throws -> Data {
            try ChromeExtensionPackage(verifying: data, as: id ?? package.extensionID, storeKey: package.storeKey)
                .archive
        }

        XCTAssertEqual(try verify(package.data(archive: archive)), archive)
        XCTAssertThrowsError(try verify(package.data(archive: Data("changed".utf8), signing: archive)))
        XCTAssertThrowsError(try verify(package.data(archive: archive, includesStore: false)))
        XCTAssertThrowsError(try verify(package.data(archive: archive), as: String(repeating: "a", count: 32)))
        XCTAssertThrowsError(try verify(package.data(archive: archive).prefix(40)))
        XCTAssertThrowsError(
            try ChromeExtensionPackage(verifying: package.data(archive: archive), as: package.extensionID),
            "Only the store's own key counts outside tests")
    }

    // MARK: - Actions - Profiles

    func testEachProfileKeepsItsOwnExtensionsBetweenLaunches() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data(
            #"{"manifest_version":3,"name":"Sample","version":"1.0","host_permissions":["https://example.com/*"]}"#
                .utf8
        ).write(to: source.appendingPathComponent("manifest.json"))
        let archive = root.appendingPathComponent("sample.zip")
        let zip = try Process.run(
            URL(fileURLWithPath: "/usr/bin/ditto"), arguments: ["-c", "-k", source.path, archive.path])
        zip.waitUntilExit()
        let delegate = Delegate()
        func profile(_ name: String) -> WebKitExtensionProfile {
            WebKitExtensionProfile(
                id: UUID(), folder: root.appendingPathComponent(name), store: .nonPersistent(), delegate: delegate,
                pools: { [] })
        }

        let id = String(repeating: "b", count: 32)
        let first = profile("first")
        let web = try await WKWebExtension(resourceBaseURL: archive)
        try await first.install(WebKitExtensionRecord(id: id, granting: web), from: archive)
        let other = profile("other")
        await other.start()
        XCTAssertNotNil(first.contexts[id])
        XCTAssertTrue(other.records.isEmpty)

        first.setPinned(false, id)
        let relaunched = profile("first")
        await relaunched.start()
        let context = try XCTUnwrap(relaunched.contexts[id])
        XCTAssertEqual(relaunched.record(id)?.pinned, false)
        XCTAssertTrue(context.hasAccess(to: URL(string: "https://example.com/page")!))
        XCTAssertFalse(context.hasAccess(to: URL(string: "https://example.org/")!))

        await relaunched.setEnabled(false, id)
        XCTAssertTrue(relaunched.contexts.isEmpty)
        await relaunched.remove(id)
        let removed = profile("first")
        await removed.start()
        XCTAssertTrue(removed.records.isEmpty)
    }
}
