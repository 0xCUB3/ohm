import Foundation

#if canImport(UniformTypeIdentifiers)
    import UniformTypeIdentifiers
#endif

/// Asks a Mac for the next piece of a picture, video or sound that a reply of one of its chats shows.
public struct ChatFileRequest: Codable, Sendable, Equatable {
    public let sessionID: UUID
    public var path: String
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

/// A local file referenced in a reply. Stores its path (absolute, `~/`, `file://`, or relative to a chat's folder)
/// without any `#page=N`, `#L123`, or `:line` suffix, plus optional PDF page and source line range.
public struct ChatFileLink: Sendable, Equatable, Hashable {
    // MARK: - Static Variables

    private static let extraImageExtensions: Set<String> = ["apng", "avif", "jfif", "webp", "heic", "heif"]
    private static let nonRasterImageExtensions: Set<String> = ["svg", "svgz"]
    private static let codeOrTextExtensions: Set<String> = [
        "swift", "js", "mjs", "cjs", "mts", "cts", "ts", "tsx", "jsx", "py", "pyi", "rb", "rs", "go", "cs", "c", "h",
        "cc", "cpp", "cxx", "hpp", "m", "mm", "java", "kt", "kts", "json", "jsonc", "json5", "jsonl", "ndjson", "yaml",
        "yml", "toml", "xml", "html", "htm", "xhtml", "svg", "css", "scss", "sass", "less", "md", "markdown", "mdx",
        "txt", "text", "sh", "zsh", "bash", "fish", "sql", "diff", "patch", "plist", "xcconfig", "xcstrings",
        "pbxproj", "entitlements", "ini", "conf", "cfg", "properties", "makefile", "dockerfile", "gitignore", "log",
        "csv", "tsv", "svelte", "vue", "astro", "lua", "php", "pl", "ex", "exs", "zig", "proto", "graphql", "gql",
        "metal", "glsl", "wgsl", "gradle", "groovy", "dart", "scala", "r", "jl", "rst", "tex", "bib", "cmake", "nix",
    ]
    private static let codeOrTextFilenames: Set<String> = [
        "makefile", "dockerfile", "podfile", "gemfile", "rakefile", "justfile", "brewfile", ".gitignore",
        ".gitattributes", ".editorconfig", ".zshrc", ".bashrc", ".bash_profile", ".profile",
    ]
    private static let leadingVerbPrefixes = [
        "open ", "view ", "see ", "read ", "show ", "check ", "inspect ", "edit ", "reveal ", "jump to ", "go to ",
    ]
    #if canImport(UniformTypeIdentifiers)
        private static let codeOrTextTypes: [UTType] = [
            .sourceCode, .text, .json, .yaml, .xml, .script, .shellScript,
        ]
        private static let browserTabTypes: [UTType] = [
            .html, .pdf, .svg, .image, .movie, .audio,
        ]
    #endif

    // MARK: - Variables

    public let path: String
    public let page: Int?
    public let lineRange: ClosedRange<Int>?
    public let column: Int?
    public let filename: String

    public var isPDF: Bool {
        (filename as NSString).pathExtension.lowercased() == "pdf"
    }

    public var isImage: Bool {
        Self.isImagePath(path)
    }

    /// Whether a browser tab shows this file natively (PDF, HTML, SVG, pictures, video, audio), rather than an editor.
    public var opensInBrowserTab: Bool {
        let loweredName = filename.lowercased()
        let ext = (loweredName as NSString).pathExtension
        guard !ext.isEmpty else { return false }
        if ["pdf", "html", "htm", "xhtml", "svg", "svgz"].contains(ext) || Self.extraImageExtensions.contains(ext) {
            return true
        }
        // Source extensions such as `.ts` (which UTType maps to MPEG-2 transport stream) always belong in an editor.
        if Self.codeOrTextFilenames.contains(loweredName) || Self.codeOrTextExtensions.contains(ext) {
            return false
        }
        #if canImport(UniformTypeIdentifiers)
            if let type = UTType(filenameExtension: ext) {
                return Self.browserTabTypes.contains { type.conforms(to: $0) }
            }
        #endif
        return [
            "png", "jpg", "jpeg", "gif", "tif", "tiff", "bmp", "ico", "mp4", "mov", "webm", "m4v", "mp3", "m4a", "wav",
        ]
        .contains(ext)
    }

    /// Quiet inline suffix for a referenced line or range, such as `:39` or `:39-42`.
    public var lineSuffix: String? {
        guard let lineRange else { return nil }
        if lineRange.lowerBound == lineRange.upperBound {
            return ":\(lineRange.lowerBound)"
        }
        return ":\(lineRange.lowerBound)-\(lineRange.upperBound)"
    }

    public static func isImagePath(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        guard !ext.isEmpty, !nonRasterImageExtensions.contains(ext) else { return false }
        if extraImageExtensions.contains(ext) { return true }
        #if canImport(UniformTypeIdentifiers)
            return UTType(filenameExtension: ext)?.conforms(to: .image) == true
        #else
            return ["png", "jpg", "jpeg", "gif", "tif", "tiff", "bmp", "ico"].contains(ext)
        #endif
    }

    public var isCodeOrText: Bool {
        let loweredName = filename.lowercased()
        if Self.codeOrTextFilenames.contains(loweredName) {
            return true
        }
        let ext = (loweredName as NSString).pathExtension
        guard !ext.isEmpty else { return false }
        if Self.codeOrTextExtensions.contains(ext) {
            return true
        }
        #if canImport(UniformTypeIdentifiers)
            if let type = UTType(filenameExtension: ext) {
                return Self.codeOrTextTypes.contains { type.conforms(to: $0) }
            }
        #endif
        return false
    }

    // MARK: - Initializers

    /// Parses `url` as a reference to a file on the chat's Mac, or returns nil for web, mail, or other non-file links.
    public init?(url: URL) {
        if let scheme = url.scheme?.lowercased(), scheme != "file" { return nil }
        guard url.host == nil || url.host?.isEmpty == true || url.host?.lowercased() == "localhost" else { return nil }
        self.init(rawPath: url.path(percentEncoded: false), fragment: url.fragment())
    }

    /// Parses a raw Markdown link target such as `pdfs/6s095/book.pdf#page=3`, `~/a.pdf`, `/abs/a.pdf`,
    /// `OrbitAskTabView.swift#L489`, or `file:///abs/a.pdf#page=2`.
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
        self.init(
            rawPath: String(parts[0]).removingPercentEncoding ?? String(parts[0]),
            fragment: parts.count > 1 ? String(parts[1]) : nil)
    }

    private init?(rawPath: String, fragment: String?) {
        let split = Self.splitLineSuffix(rawPath)
        let clean = split.path
        guard !clean.isEmpty, !clean.hasSuffix("/"), clean.contains("/") || !(clean as NSString).pathExtension.isEmpty
        else { return nil }
        self.path = clean
        self.page = Self.pageNumber(from: fragment)
        let fragmentLine = Self.lineRange(from: fragment)
        self.lineRange = fragmentLine ?? split.lineRange
        self.column = fragmentLine == nil ? split.column : nil
        self.filename = (clean as NSString).lastPathComponent
    }

    // MARK: - Actions

    /// Label to display inline for this file. Strips generic verb phrases such as `Open lab06.py` or `View lab06.py:39`
    /// when they add nothing beyond the file name and line number.
    public func displayTitle(for rawLabel: String) -> String {
        let trimmed = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "`"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return filename }
        if Self.matchesFileIdentity(trimmed, filename: filename, path: path) {
            return filename
        }
        let lowered = trimmed.lowercased()
        for prefix in Self.leadingVerbPrefixes where lowered.hasPrefix(prefix) {
            let remainder = String(trimmed.dropFirst(prefix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "`"))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if Self.matchesFileIdentity(remainder, filename: filename, path: path) {
                return filename
            }
        }
        return rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func matchesFileIdentity(_ candidate: String, filename: String, path: String) -> Bool {
        let stripped =
            candidate
            .replacing(/#(?:[lL]\d+(?:-[lL]?\d+)?|line=\d+(?:-[lL]?\d+)?|page=\d+)$/, with: "")
            .replacing(/:\d+(?:[:-]\d+)?$/, with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "`\"'“”"))
        let lowered = stripped.lowercased()
        let lowerFile = filename.lowercased()
        let lowerPath = path.lowercased()
        return lowered == lowerFile || lowered == lowerPath || lowered.hasSuffix("/" + lowerFile)
    }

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

    private static func lineRange(from fragment: String?) -> ClosedRange<Int>? {
        guard let fragment, !fragment.isEmpty else { return nil }
        for part in fragment.split(separator: "&") {
            if let match = part.wholeMatch(of: /^[lL](\d+)(?:-[lL]?(\d+))?$/) {
                return clampedLineRange(start: match.1, end: match.2)
            }
            let pair = part.split(separator: "=", maxSplits: 1)
            if pair.count == 2, pair[0].lowercased() == "line",
                let match = pair[1].wholeMatch(of: /^(\d+)(?:-[lL]?(\d+))?$/)
            {
                return clampedLineRange(start: match.1, end: match.2)
            }
        }
        return nil
    }

    private static func splitLineSuffix(_ path: String) -> (path: String, lineRange: ClosedRange<Int>?, column: Int?) {
        guard let match = path.firstMatch(of: /:(\d+)(?:(?:-(\d+))|(?::(\d+)))?$/) else {
            return (path, nil, nil)
        }
        let stripped = String(path[..<match.range.lowerBound])
        let column = match.3.flatMap { Int($0) }.map { max(1, $0) }
        return (stripped, clampedLineRange(start: match.1, end: match.2), column)
    }

    private static func clampedLineRange(start: Substring, end: Substring?) -> ClosedRange<Int>? {
        guard let rawStart = Int(start) else { return nil }
        let clampedStart = max(1, rawStart)
        guard let end else { return clampedStart...clampedStart }
        guard let rawEnd = Int(end) else { return clampedStart...clampedStart }
        return clampedStart...max(clampedStart, rawEnd)
    }

    private static func stripLineSuffix(_ path: String) -> String {
        path.replacing(/:\d+(?:[:-]\d+)?$/, with: "")
    }
}
