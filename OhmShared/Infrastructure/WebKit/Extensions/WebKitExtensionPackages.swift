import CryptoKit
import Foundation

/// The Chrome Web Store packages this Mac keeps, each once however many Spaces
/// use it. WebKit runs an extension from its package as the store signed it,
/// so another engine can install the same file.
struct WebKitExtensionPackages: Sendable {
    // MARK: - Types

    /// A newer version the store offers.
    struct Update: Sendable {
        let extensionID: String
        let version: String
    }

    private final class UpdateReader: NSObject, XMLParserDelegate {
        private(set) var updates: [Update] = []
        private var extensionID: String?

        func parser(
            _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
            attributes: [String: String]
        ) {
            if name == "app" { extensionID = attributes["appid"] }
            guard name == "updatecheck", attributes["status"] == "ok", let extensionID,
                let version = attributes["version"]
            else { return }
            updates.append(Update(extensionID: extensionID, version: version))
        }
    }

    // MARK: - Static Variables

    /// The Chrome version the store is asked for packages for.
    private static let chromeVersion = "150.0.0.0"
    private static let service = "https://clients2.google.com/service/update2/crx"
    /// How many extensions one update check names, which keeps its address short.
    private static let checkLimit = 20

    // MARK: - Variables

    let folder: URL

    // MARK: - Actions - Files

    func file(_ name: String) -> URL { folder.appendingPathComponent(name) }

    /// Keeps `data`, which verifies as the extension's package, and answers
    /// its name in the folder.
    private func keep(_ data: Data, as extensionID: String) throws -> String {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The same package twice is one file.
        let digest = SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
        let name = "\(extensionID)-\(digest).crx"
        if !FileManager.default.fileExists(atPath: file(name).path) {
            try data.write(to: file(name), options: .atomic)
        }
        return name
    }

    /// Removes the packages `used` does not name.
    func prune(keeping used: Set<String>) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where !used.contains(name) { try? FileManager.default.removeItem(at: file(name)) }
    }

    // MARK: - Actions - Store

    /// Keeps the extension's package, once its signatures check out: the file
    /// at `source`, or with none there, the store's newest.
    func package(of extensionID: String, at source: String?) async throws -> String {
        if let source, let data = try? Data(contentsOf: URL(fileURLWithPath: source), options: .mappedIfSafe) {
            _ = try ChromeExtensionPackage(verifying: data, as: extensionID)
            return try keep(data, as: extensionID)
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let query = Self.query("redirect", ["id=\(extensionID)&installsource=ondemand&uc"])
        let (download, response) = try await session.download(from: query)
        defer { try? FileManager.default.removeItem(at: download) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let data = try Data(contentsOf: download, options: .mappedIfSafe)
        _ = try ChromeExtensionPackage(verifying: data, as: extensionID)
        return try keep(data, as: extensionID)
    }

    /// The extensions of `versions` the store has a newer version of.
    static func updates(for versions: [String: String]) async -> [Update] {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        var updates: [Update] = []
        var asked = versions.sorted { $0.key < $1.key }[...]
        while !asked.isEmpty {
            let query = query("updatecheck", asked.prefix(checkLimit).map { "id=\($0.key)&v=\($0.value)&uc" })
            asked = asked.dropFirst(checkLimit)
            guard let (data, _) = try? await session.data(from: query) else { continue }
            let reader = UpdateReader()
            let parser = XMLParser(data: data)
            parser.delegate = reader
            parser.parse()
            updates += reader.updates
        }
        return updates
    }

    private static func query(_ response: String, _ extensions: [String]) -> URL {
        guard var components = URLComponents(string: service) else { preconditionFailure("The store's address reads.") }
        components.queryItems =
            [
                URLQueryItem(name: "response", value: response),
                URLQueryItem(name: "prodversion", value: chromeVersion),
                URLQueryItem(name: "acceptformat", value: "crx3"),
            ] + extensions.map { URLQueryItem(name: "x", value: $0) }
        guard let url = components.url else { preconditionFailure("The store's address reads.") }
        return url
    }
}
