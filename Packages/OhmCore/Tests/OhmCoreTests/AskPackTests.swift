import CryptoKit
import Foundation
import Testing
@testable import OhmCore

/// A pack from outside the app is used only when the release key signed it, it is whole, and it says no more than
/// this app knows.
@Suite("Ask pack trust")
struct AskPackTests {
    private let key = Curve25519.Signing.PrivateKey()
    private let folder = FileManager.default.temporaryDirectory.appending(path: "ask-pack-\(UUID().uuidString)")
    private let app = AskPack.Version("1.2.0")!

    /// Writes a pack like the shipped one with `changes`, signed unless `signer` is nil, then changed by `tampering`.
    private func write(
        _ version: String, minimum: String = "1.0.0", format: Int = AskPack.format,
        changes: [String: String] = [:], without missing: String? = nil, signer: Curve25519.Signing.PrivateKey?,
        tampering: [String: String] = [:]
    ) throws {
        let pack = folder.appending(path: version)
        let files = AskPack.shipped.files.merging(changes) { $1 }.filter { $0.key != missing }
        for (path, text) in files {
            let file = pack.appending(path: path)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((tampering[path] ?? text).utf8).write(to: file)
        }
        let hashes = files.mapValues { SHA256.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined() }
        let manifest = try JSONSerialization.data(withJSONObject: [
            "format": format, "version": version, "minimumAppVersion": minimum, "files": hashes,
        ])
        try manifest.write(to: pack.appending(path: "manifest.json"))
        if let signer {
            let signature = try signer.signature(for: manifest).base64EncodedString()
            try Data(signature.utf8).write(to: pack.appending(path: "manifest.sig"))
        }
    }

    private func open(_ version: String) throws -> AskPack {
        try AskPack(
            signedAt: folder.appending(path: version), version: #require(AskPack.Version(version)), app: app,
            shipped: .shipped, key: key.publicKey)
    }

    @Test("A signed, whole and fitting pack replaces the app's own, and the newest wins")
    func usesNewest() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try write("1.2.9", changes: ["prompts/web.md": "Nine\n"], signer: key)
        try write("1.2.10", changes: ["prompts/web.md": "Ten\n"], signer: key)
        try write("1.3.0", changes: ["prompts/web.md": "Forged\n"], signer: Curve25519.Signing.PrivateKey())
        try write("1.1.0", changes: ["prompts/web.md": "Old\n"], signer: key)
        var refused: Set<AskPack.Version> = []
        let shipped = AskPack.shipped
        let newest = shipped.newest(in: folder, app: app, shipped: shipped, key: key.publicKey, refused: &refused)
        #expect(newest[.web] == "Ten")
        #expect(refused.map(\.description) == ["1.3.0"])
        #expect(shipped[.web] != "Ten", "What began with the app's own pack keeps it.")
        let older = try #require(AskPack.Version("2.0.0"))
        let kept = shipped.newest(in: folder, app: older, shipped: shipped, key: key.publicKey, refused: &refused)
        #expect(kept[.web] == shipped[.web], "A pack older than the app is never used.")
    }

    @Test("A pack that adds a tool, lacks a file, was changed, or doesn't fit is refused")
    func refusesTheRest() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try write("1.3.1", changes: ["tools/browser_pay_anyone.md": "Pays."], signer: key)
        #expect(throws: AskPack.Refusal.files(["tools/browser_pay_anyone.md"])) { try open("1.3.1") }
        try write("1.3.2", without: "prompts/guard-shell.md", signer: key)
        #expect(throws: AskPack.Refusal.files(["prompts/guard-shell.md"])) { try open("1.3.2") }
        try write("1.3.3", signer: key, tampering: ["visuals/visual.js": "alert(1)"])
        #expect(throws: AskPack.Refusal.changed("visuals/visual.js")) { try open("1.3.3") }
        try write("1.3.4", signer: nil)
        #expect(throws: AskPack.Refusal.unreadable) { try open("1.3.4") }
        try write("1.3.5", signer: Curve25519.Signing.PrivateKey())
        #expect(throws: AskPack.Refusal.unsigned) { try open("1.3.5") }
        try write("1.3.6", minimum: "1.2.1", signer: key)
        #expect(throws: AskPack.Refusal.needsApp("1.2.1")) { try open("1.3.6") }
        try write("1.3.7", format: AskPack.format + 1, signer: key)
        #expect(throws: AskPack.Refusal.format(AskPack.format + 1)) { try open("1.3.7") }
        try write("1.3.8", changes: ["models.json": "{}"], signer: key)
        #expect(throws: AskPack.Refusal.models) { try open("1.3.8") }
        // A signed pack under another version's name, such as an old one passed off as new.
        try write("1.3.9", signer: key)
        try FileManager.default.moveItem(at: folder.appending(path: "1.3.9"), to: folder.appending(path: "1.4.0"))
        #expect(throws: AskPack.Refusal.version) { try open("1.4.0") }
    }
}
