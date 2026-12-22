import CryptoKit
import Foundation
import OSLog
import Synchronization

/// Everything in Ask that is text and not compiled logic: its prompts, what
/// each tool and site playbook says, the page its visuals are drawn in, and
/// the models it knows by name.
///
/// The app ships one pack. On a Mac, a newer one in
/// `~/Library/Application Support/Ohm/Ask/<version>/` takes its place when the
/// release key signed it, every file is as signed, and it fits this app.
/// `Scripts/ask-pack.py` makes one.
///
/// A pack only says things. It must hold exactly the files the shipped pack
/// holds, so it can't add a tool or leave one out, and which tools exist, what
/// they take, and what they may do without asking is compiled.
public struct AskPack: Sendable {
    // MARK: - Types

    public enum Prompt: String, CaseIterable, Sendable {
        case agentSkill = "agent-skill"
        case browserAgent = "browser-agent"
        case chatTitle = "chat-title"
        case codingTask = "coding-task"
        case exec
        case execPrivateSpace = "exec-private-space"
        case execPrivateSpaceTools = "exec-private-space-tools"
        case execTools = "exec-tools"
        case execWorkspace = "exec-workspace"
        case fullAccessAgent = "full-access-agent"
        case guardShell = "guard-shell"
        case math
        case mcp
        case visuals
        case web
    }

    public enum Visual: String, CaseIterable, Sendable {
        case script = "visual.js"
        case style = "visual.css"
        case layout = "dagre.min.js"
        case world = "world.json"
    }

    public struct Models: Decodable, Sendable {
        public let claude: [HarnessModel]
        /// Shown until Codex lists its own.
        public let codex: [HarnessModel]
        /// Shown until an agent lists its own, by provider.
        public let acp: [String: [HarnessModel]]
    }

    /// Why a pack isn't used.
    enum Refusal: Error, Equatable {
        case unreadable
        case unsigned
        case format(Int)
        case version
        case needsApp(String)
        /// Files it lacks or that Ohm doesn't know, such as an unknown tool's.
        case files([String])
        case changed(String)
        case models
    }

    /// An `X.Y.Z` version, as Ohm's own.
    struct Version: Comparable, Hashable, CustomStringConvertible {
        let description: String
        private let parts: [Int]

        init?(_ text: String) {
            guard text.wholeMatch(of: /\d{1,9}\.\d{1,9}\.\d{1,9}/) != nil else { return nil }
            parts = text.split(separator: ".").compactMap { Int($0) }
            description = parts.map(String.init).joined(separator: ".")
        }

        static func < (first: Self, second: Self) -> Bool { first.parts.lexicographicallyPrecedes(second.parts) }
    }

    private struct Manifest: Decodable {
        let format: Int
        let minimumAppVersion: String
        /// Left out of the shipped pack, which is as old as its app and sealed by its signature.
        let version: String?
        let files: [String: String]?
    }

    private struct State {
        var pack: AskPack?
        var refused: Set<Version> = []
    }

    /// Finds the bundle this code was built into.
    private final class Anchor {}

    // MARK: - Static Variables

    static let format = 1
    /// The key that signs Ohm's updates, `RELEASE_PUBLIC_KEY` in `Scripts/windows_update_feed.py`.
    private static let releaseKey = Data(base64Encoded: "x/dBoNAjtYIa+JKUUHY48NYepidnElHTo3w2VMyqzLA=")
        .flatMap { try? Curve25519.Signing.PublicKey(rawRepresentation: $0) }
    private static let logger = Logger(subsystem: "app.ohm.browser", category: "AskPack")
    private static let state = Mutex(State())

    /// The folder of the program that runs: `Contents/MacOS`, or `Contents/Helpers` for `ohm` and `ohmd`.
    private static let programFolder = (Bundle.main.executableURL ?? Bundle.main.bundleURL)
        .resolvingSymlinksInPath().deletingLastPathComponent()

    private static let programName = Bundle.main.executableURL?.lastPathComponent ?? "ohm"

    private static let appVersion: Version? = {
        let info = programFolder.deletingLastPathComponent().appending(path: "Info.plist")
        let version =
            Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
            ?? NSDictionary(contentsOf: info)?["CFBundleShortVersionString"]
        return (version as? String).flatMap(Version.init)
    }()

    /// Where a newer pack is put, on a Mac alone.
    private static let installedFolder: URL? = {
        #if os(macOS)
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                .appending(path: "Ohm/Ask", directoryHint: .isDirectory)
        #else
            nil
        #endif
    }()

    /// The pack this app came with.
    static let shipped: AskPack = {
        let here = Bundle(for: Anchor.self)
        // `Bundle.module` knows the app's resources and the folder of the machine that built it, and ends a helper
        // tool in an app, whose resources lie one folder over.
        let places = [
            Bundle.main.resourceURL, here.resourceURL, programFolder,
            programFolder.deletingLastPathComponent().appending(path: "Resources"),
            here.bundleURL.deletingLastPathComponent(),
        ]
        for case let place? in places {
            if let folder = Bundle(url: place.appending(path: "OhmCore_OhmCore.bundle"))?
                .url(forResource: "AskPack", withExtension: nil),
                let pack = try? AskPack(unsignedAt: folder, version: appVersion)
            {
                return pack
            }
        }
        #if os(macOS)
            // `ohm` and `ohmd` are plain programs that may have been copied out of the app, which is no fault of theirs.
            if Bundle.main.object(forInfoDictionaryKey: "CFBundlePackageType") as? String != "APPL" {
                let name = programName
                FileHandle.standardError.write(
                    Data(
                        "\(name): this copy is missing files that come with Ohm. Use the \(name) inside Ohm.app.\n".utf8
                    ))
                exit(1)
            }
        #endif
        preconditionFailure("Ohm ships an Ask pack.")
    }()

    /// The pack in use. Something that must not change under way, such as a chat, keeps the one it began with.
    public static var current: AskPack { state.withLock { $0.pack } ?? latest() }

    // MARK: - Variables

    public let models: Models
    let version: Version?
    /// Each file's text by its path in the pack.
    let files: [String: String]

    // MARK: - Initializers

    /// The pack in `folder` as it is, for the one the app came with and a developer's own.
    init(unsignedAt folder: URL, version: Version? = nil) throws {
        let folder = folder.resolvingSymlinksInPath()
        let depth = folder.pathComponents.count
        var files: [String: String] = [:]
        let found = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles)
        for case let file as URL in found ?? .init() {
            guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            let path = file.resolvingSymlinksInPath().pathComponents.dropFirst(depth).joined(separator: "/")
            if path == "manifest.json" || path == "manifest.sig" { continue }
            files[path] = try String(contentsOf: file, encoding: .utf8)
        }
        try self.init(files: files, version: version)
    }

    /// The pack in `folder` if `key` signed it, it is whole, and it fits `app` and `shipped`'s files.
    init(
        signedAt folder: URL, version: Version, app: Version, shipped: AskPack, key: Curve25519.Signing.PublicKey
    ) throws {
        guard let signed = try? Data(contentsOf: folder.appending(path: "manifest.json")),
            let signature = try? String(contentsOf: folder.appending(path: "manifest.sig"), encoding: .utf8)
        else { throw Refusal.unreadable }
        guard let signature = Data(base64Encoded: signature.trimmingCharacters(in: .whitespacesAndNewlines)),
            key.isValidSignature(signature, for: signed)
        else { throw Refusal.unsigned }
        guard let manifest = try? JSONDecoder().decode(Manifest.self, from: signed), let hashes = manifest.files
        else { throw Refusal.unreadable }
        guard manifest.format == Self.format else { throw Refusal.format(manifest.format) }
        guard manifest.version == version.description else { throw Refusal.version }
        guard let minimum = Version(manifest.minimumAppVersion), minimum <= app else {
            throw Refusal.needsApp(manifest.minimumAppVersion)
        }
        let differing = Set(hashes.keys).symmetricDifference(shipped.files.keys)
        guard differing.isEmpty else { throw Refusal.files(differing.sorted()) }
        var files: [String: String] = [:]
        for (path, hash) in hashes {
            // What is checked is what is used: the file is read once.
            guard let data = try? Data(contentsOf: folder.appending(path: path)),
                SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == hash,
                let text = String(data: data, encoding: .utf8)
            else { throw Refusal.changed(path) }
            files[path] = text
        }
        try self.init(files: files, version: version)
    }

    private init(files: [String: String], version: Version?) throws {
        guard let models = files["models.json"],
            let models = try? JSONDecoder().decode(Models.self, from: Data(models.utf8)), !models.claude.isEmpty,
            !models.codex.isEmpty
        else { throw Refusal.models }
        self.models = models
        self.files = files
        self.version = version
    }

    // MARK: - Actions - Choosing

    /// Looks for a newer pack, which becomes the current one. A new chat asks for this; the rest use `current`.
    public static func latest() -> AskPack {
        state.withLock { state in
            #if DEBUG
                // A developer's own folder, such as this package's, read again for each new chat.
                if let path = ProcessInfo.processInfo.environment["OHM_ASK_PACK"] {
                    let own = try? AskPack(unsignedAt: URL(filePath: path, directoryHint: .isDirectory))
                    let fits = own.map { Set($0.files.keys) == Set(shipped.files.keys) } == true
                    if !fits { logger.notice("The Ask pack in OHM_ASK_PACK isn't whole; using the app's own.") }
                    let pack = fits ? own ?? shipped : shipped
                    state.pack = pack
                    return pack
                }
            #endif
            var pack = state.pack ?? shipped
            if let folder = installedFolder, let app = appVersion, let key = releaseKey {
                pack = pack.newest(in: folder, app: app, shipped: shipped, key: key, refused: &state.refused)
            }
            state.pack = pack
            return pack
        }
    }

    /// The newest pack in `folder` that may take this one's place, or this one. A refused one is logged once.
    func newest(
        in folder: URL, app: Version, shipped: AskPack, key: Curve25519.Signing.PublicKey,
        refused: inout Set<Version>
    ) -> AskPack {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        // The app's own pack is as new as the app.
        let current = version ?? app
        for candidate in names.compactMap(Version.init).sorted(by: >)
        where candidate > current && !refused.contains(candidate) {
            do {
                return try AskPack(
                    signedAt: folder.appending(path: candidate.description, directoryHint: .isDirectory),
                    version: candidate, app: app, shipped: shipped, key: key)
            } catch {
                refused.insert(candidate)
                Self.logger.notice(
                    "Ask pack \(candidate, privacy: .public) isn't used: \(String(describing: error), privacy: .public)"
                )
            }
        }
        return self
    }

    // MARK: - Actions - Reading

    public subscript(prompt: Prompt) -> String { text("prompts/\(prompt.rawValue).md") }

    public subscript(visual: Visual) -> String { text("visuals/\(visual.rawValue)") }

    /// What the agent is told `tool` does.
    public func description(ofTool tool: String) -> String { text("tools/\(tool).md") }

    /// The tools this pack describes, which are always the shipped pack's.
    public var describedTools: [String] {
        files.keys.filter { $0.hasPrefix("tools/") }.map { String($0.dropFirst("tools/".count).dropLast(".md".count)) }
    }

    /// A site playbook. Its file starts with one line that sums it up, then an empty one.
    public func playbook(_ name: String) -> (summary: String, markdown: String) {
        let parts = text("skills/\(name).md").split(separator: "\n\n", maxSplits: 1)
        return (String(parts.first ?? ""), String(parts.dropFirst().first ?? ""))
    }

    /// Every pack holds what the shipped one holds, so only a name that was never a file is missing.
    private func text(_ path: String) -> String {
        guard let text = files[path] else { preconditionFailure("Ohm's Ask pack has no \(path).") }
        return text.hasSuffix("\n") ? String(text.dropLast()) : text
    }
}
