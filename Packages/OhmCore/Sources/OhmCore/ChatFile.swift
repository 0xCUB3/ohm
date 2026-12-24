import Foundation

/// Asks a Mac for the next piece of a picture, video or sound that a reply of one of its chats shows.
public struct ChatFileRequest: Codable, Sendable, Equatable {
    public let sessionID: UUID
    public let path: String
    /// How many pixels a picture's longer side needs at most, or nil for the file as it is.
    public let pixels: Int?
    /// How much of the file the device has, and when that version of it was made.
    public var offset = 0
    public var modified: Int?

    public init(sessionID: UUID, path: String, pixels: Int? = nil) {
        self.sessionID = sessionID
        self.path = path
        self.pixels = pixels
    }
}

/// A piece of such a file. One that starts at 0 begins a new version, and one that reaches `size` is the last.
public struct ChatFilePiece: Codable, Sendable, Equatable {
    /// When the file was last changed, in nanoseconds since 1970.
    public let modified: Int
    public let size: Int
    public let offset: Int
    public let data: Data

    public init(modified: Int, size: Int, offset: Int, data: Data) {
        self.modified = modified
        self.size = size
        self.offset = offset
        self.data = data
    }
}

/// A local file referenced in a reply: its path (absolute, `~/`, `file://`, or relative to a chat's folder)
/// without any `#page=N` fragment or `:line` suffix, plus the 1-based PDF page requested by `#page=N`, if any.
public struct ChatFileLink: Sendable, Equatable, Hashable {
    // MARK: - Variables

    public let path: String
    public let page: Int?
    public let filename: String

    public var isPDF: Bool {
        (filename as NSString).pathExtension.lowercased() == "pdf"
    }

    // MARK: - Initializers

    /// Parses `url` as a reference to a file on the chat's Mac, or returns nil for web, mail, or other non-file links.
    public init?(url: URL) {
        if let scheme = url.scheme?.lowercased(), scheme != "file" { return nil }
        guard url.host == nil || url.host?.isEmpty == true || url.host?.lowercased() == "localhost" else { return nil }
        let rawPath = url.path(percentEncoded: false)
        let clean = Self.stripLineSuffix(rawPath)
        guard !clean.isEmpty, !clean.hasSuffix("/") else { return nil }
        guard clean.contains("/") || !(clean as NSString).pathExtension.isEmpty else { return nil }
        self.init(path: clean, page: Self.pageNumber(from: url.fragment()))
    }

    /// Parses a raw Markdown link target such as `pdfs/6s095/book.pdf#page=3`, `~/a.pdf`, `/abs/a.pdf`,
    /// or `file:///abs/a.pdf#page=2`.
    public init?(target: String) {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("file://") {
            guard let url = URL(string: trimmed) else { return nil }
            self.init(url: url)
            return
        }
        if trimmed.contains("://") || trimmed.hasPrefix("mailto:") || trimmed.hasPrefix("tel:")
            || trimmed.hasPrefix("#") || trimmed.hasPrefix("data:") || trimmed.hasPrefix("javascript:")
        {
            return nil
        }
        let parts = trimmed.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let rawPath = String(parts[0]).removingPercentEncoding ?? String(parts[0])
        let fragment = parts.count > 1 ? String(parts[1]) : nil
        let clean = Self.stripLineSuffix(rawPath)
        guard !clean.isEmpty, !clean.hasSuffix("/") else { return nil }
        guard clean.contains("/") || !(clean as NSString).pathExtension.isEmpty else { return nil }
        self.init(path: clean, page: Self.pageNumber(from: fragment))
    }

    private init(path: String, page: Int?) {
        self.path = path
        self.page = page
        self.filename = (path as NSString).lastPathComponent
    }

    // MARK: - Actions

    /// Resolves `path` against `workspacePath` on the host. Absolute paths and `~/` resolve on their own;
    /// relative paths require an absolute `workspacePath`.
    public static func resolve(_ path: String, in workspacePath: String?) -> String? {
        let withoutFragment = path.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
        let decoded = String(withoutFragment)
        let clean: String
        if decoded.hasPrefix("file://"), let url = URL(string: decoded), url.isFileURL {
            clean = stripLineSuffix(url.path(percentEncoded: false))
        } else {
            clean = stripLineSuffix(decoded)
        }
        guard !clean.isEmpty else { return nil }
        if clean.hasPrefix("/") {
            return clean
        }
        if clean == "~" || clean.hasPrefix("~/") {
            return (clean as NSString).expandingTildeInPath
        }
        guard let workspacePath, workspacePath.hasPrefix("/") else { return nil }
        return URL(filePath: workspacePath, directoryHint: .isDirectory)
            .appending(path: clean).standardizedFileURL.path(percentEncoded: false)
    }

    private static func pageNumber(from fragment: String?) -> Int? {
        guard let fragment, !fragment.isEmpty else { return nil }
        for part in fragment.split(separator: "&") {
            let pair = part.split(separator: "=", maxSplits: 1)
            if pair.count == 2, pair[0].lowercased() == "page", let number = Int(pair[1]), number >= 1 {
                return number
            }
        }
        return nil
    }

    private static func stripLineSuffix(_ path: String) -> String {
        path.replacing(/:\d+(?:[:-]\d+)?$/, with: "")
    }
}
