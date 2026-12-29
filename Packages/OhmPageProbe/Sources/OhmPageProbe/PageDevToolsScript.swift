import Foundation
import OhmCore

// MARK: - Types

public struct PageDevToolsSource: Codable, Sendable, Hashable {
    public let file: String
    public let line: Int?
    public let column: Int?

    public init(file: String, line: Int? = nil, column: Int? = nil) {
        self.file = file
        self.line = line
        self.column = column
    }

    /// Itself inside whatever folder it is in, or only its name when it says where on a disk it is or leaves the folder.
    var withoutLocalPath: PageDevToolsSource {
        let parts = file.split(whereSeparator: { $0 == "/" || $0 == "\\" })
        let isDrive = parts.first?.hasSuffix(":") == true
        guard let name = parts.last,
            file.hasPrefix("/") || file.hasPrefix("\\") || file.hasPrefix("~") || isDrive || parts.contains("..")
        else { return self }
        return PageDevToolsSource(file: String(name), line: line, column: column)
    }
}

public struct PageDevToolsOwnerFrame: Codable, Sendable, Hashable {
    public let name: String
    public let source: PageDevToolsSource?

    public init(name: String, source: PageDevToolsSource? = nil) {
        self.name = name
        self.source = source
    }
}

public struct PageDevToolsBounds: Codable, Sendable, Hashable {
    private static let maxLength = 100_000.0
    private static let maxOffset = 1_000_000.0

    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    /// Itself, or nil when no page could lay an element out there.
    var plausible: PageDevToolsBounds? {
        let lengths = 0...Self.maxLength
        let offsets = -Self.maxOffset...Self.maxOffset
        // A range holds neither NaN nor an infinity.
        return lengths.contains(width) && lengths.contains(height) && offsets.contains(x) && offsets.contains(y)
            ? self : nil
    }

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public struct PageDevToolsContrast: Codable, Sendable, Hashable {
    public let ratio: Double
    public let foreground: String
    public let background: String
    public let aa: Bool
    public let aaLarge: Bool
    public let aaa: Bool

    public init(ratio: Double, foreground: String, background: String, aa: Bool, aaLarge: Bool, aaa: Bool) {
        self.ratio = ratio
        self.foreground = foreground
        self.background = background
        self.aa = aa
        self.aaLarge = aaLarge
        self.aaa = aaa
    }
}

public struct PageDevToolsDOMStep: Codable, Sendable, Hashable {
    public let index: Int
    public let shadow: Bool
    /// Whether the step goes into the document a frame shows.
    public let frame: Bool?

    public init(index: Int, shadow: Bool = false, frame: Bool? = nil) {
        self.index = index
        self.shadow = shadow
        self.frame = frame
    }
}

public struct PageDevToolsErrorSummary: Codable, Sendable, Hashable {
    public let consoleErrors: Int
    public let hydrationErrors: Int
    public let failedRequests: Int
    public let total: Int
    /// The first error in a few words.
    public let headline: String?
    /// Where the first error is, as in `Cart.tsx:42`.
    public let sourceLine: String?
    /// Each error with where it is, the first ones only.
    public let details: [String]

    public init(
        consoleErrors: Int, hydrationErrors: Int, failedRequests: Int, headline: String?, sourceLine: String? = nil,
        details: [String] = []
    ) {
        self.consoleErrors = max(0, consoleErrors)
        self.hydrationErrors = max(0, hydrationErrors)
        self.failedRequests = max(0, failedRequests)
        self.total = self.consoleErrors + self.failedRequests
        self.headline = headline
        self.sourceLine = sourceLine
        self.details = details
    }
}

/// A request a page made, as far as it takes to tell one from another.
public struct PageDevToolsRequest: Sendable, Hashable {
    /// How far apart the page's hook and its resource timing may say that one request began.
    private static let startTolerance: TimeInterval = 1

    /// The address without what one of the two records may leave out: its fragment and the values of its secrets.
    private let address: String
    private let method: String
    private let started: Date

    public init(url: String, method: String, started: Date) {
        address = PageDevToolsScript.sanitizeAddress(String(url.prefix { $0 != "#" }))
        (self.method, self.started) = (method, started)
    }

    /// The places in `requests` of those that only repeat another. WebKit's resource timing tells of each request the
    /// page's hooks told of already, and knows no method. Each hooked request takes one such entry, the nearest.
    public static func repeats(in requests: [PageDevToolsRequest]) -> Set<Int> {
        var timings: [String: [Int]] = [:]
        for (index, request) in requests.enumerated() where request.method.isEmpty {
            timings[request.address, default: []].append(index)
        }
        var repeats: Set<Int> = []
        guard !timings.isEmpty else { return repeats }
        for hooked in requests where !hooked.method.isEmpty {
            let distance = { abs(requests[$0].started.timeIntervalSince(hooked.started)) }
            let nearest = (timings[hooked.address] ?? []).filter { !repeats.contains($0) }
                .min { distance($0) < distance($1) }
            if let nearest, distance(nearest) <= startTolerance { repeats.insert(nearest) }
        }
        return repeats
    }
}

/// What a dev server's script in the page says of a hot update.
public enum PageDevToolsHotUpdate: Sendable {
    /// One began. What goes wrong from here on is the new code's.
    case began
    /// One is in place, and the page runs the new code.
    case applied

    private static let beginnings = [
        "[fast refresh] rebuilding", "[webpack-dev-server] app updated. recompiling", "[hmr] checking for updates",
    ]
    private static let endings = [
        "[vite] hot updated", "[fast refresh] done", "[hmr] app is up to date", "[hmr] updated modules",
    ]

    /// Nil when `message`, one of the page's console, says no such thing.
    public init?(_ message: String) {
        guard message.hasPrefix("[") else { return nil }
        let start = message.prefix(64).lowercased()
        if Self.endings.contains(where: start.hasPrefix) {
            self = .applied
        } else if Self.beginnings.contains(where: start.hasPrefix) {
            self = .began
        } else {
            return nil
        }
    }
}

public struct PageDevToolsInspection: Codable, Sendable, Hashable {
    public let found: Bool
    public let tag: String?
    public let id: String?
    public let classes: [String]
    public private(set) var componentName: String?
    public private(set) var framework: String?
    public private(set) var source: PageDevToolsSource?
    public private(set) var ownerStack: [PageDevToolsOwnerFrame]
    public let testID: String?
    public let selector: String?
    public let outerHTML: String?
    public let bounds: PageDevToolsBounds?
    public let styles: [String: String]
    public let role: String?
    public let accessibleName: String?
    public let contrast: PageDevToolsContrast?
    /// Something in the element was masked, itself or what it holds.
    public let isPasswordOrVaultMasked: Bool
    /// The element, or one it lies in, holds a password, a code, a token or what Vault filled.
    public let isSensitive: Bool
    public private(set) var sourceMapURL: String?
    public let error: String?

    public init(
        found: Bool, tag: String? = nil, id: String? = nil, classes: [String] = [],
        componentName: String? = nil, framework: String? = nil, source: PageDevToolsSource? = nil,
        ownerStack: [PageDevToolsOwnerFrame] = [], testID: String? = nil, selector: String? = nil,
        outerHTML: String? = nil, bounds: PageDevToolsBounds? = nil, styles: [String: String] = [:],
        role: String? = nil, accessibleName: String? = nil, contrast: PageDevToolsContrast? = nil,
        isPasswordOrVaultMasked: Bool = false, isSensitive: Bool = false, sourceMapURL: String? = nil,
        error: String? = nil
    ) {
        self.found = found
        self.tag = tag
        self.id = id
        self.classes = classes
        self.componentName = componentName
        self.framework = framework
        self.source = source
        self.ownerStack = ownerStack
        self.testID = testID
        self.selector = selector
        self.outerHTML = outerHTML
        self.bounds = bounds
        self.styles = styles
        self.role = role
        self.accessibleName = accessibleName
        self.contrast = contrast
        self.isPasswordOrVaultMasked = isPasswordOrVaultMasked
        self.isSensitive = isSensitive
        self.sourceMapURL = sourceMapURL
        self.error = error
    }

    /// Leaves out bounds that make no sense, and takes an element saved before `isSensitive` for what its mask says.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        found = try values.decode(Bool.self, forKey: .found)
        tag = try values.decodeIfPresent(String.self, forKey: .tag)
        id = try values.decodeIfPresent(String.self, forKey: .id)
        classes = try values.decode([String].self, forKey: .classes)
        componentName = try values.decodeIfPresent(String.self, forKey: .componentName)
        framework = try values.decodeIfPresent(String.self, forKey: .framework)
        source = try values.decodeIfPresent(PageDevToolsSource.self, forKey: .source)
        ownerStack = try values.decode([PageDevToolsOwnerFrame].self, forKey: .ownerStack)
        testID = try values.decodeIfPresent(String.self, forKey: .testID)
        selector = try values.decodeIfPresent(String.self, forKey: .selector)
        outerHTML = try values.decodeIfPresent(String.self, forKey: .outerHTML)
        bounds = (try? values.decodeIfPresent(PageDevToolsBounds.self, forKey: .bounds))?.plausible
        styles = try values.decode([String: String].self, forKey: .styles)
        role = try values.decodeIfPresent(String.self, forKey: .role)
        accessibleName = try values.decodeIfPresent(String.self, forKey: .accessibleName)
        contrast = try values.decodeIfPresent(PageDevToolsContrast.self, forKey: .contrast)
        isPasswordOrVaultMasked = try values.decode(Bool.self, forKey: .isPasswordOrVaultMasked)
        isSensitive = try values.decodeIfPresent(Bool.self, forKey: .isSensitive) ?? isPasswordOrVaultMasked
        sourceMapURL = try values.decodeIfPresent(String.self, forKey: .sourceMapURL)
        error = try values.decodeIfPresent(String.self, forKey: .error)
    }

    /// The same element with the component `framework` found for it in the page's own world.
    public func joined(with framework: PageDevToolsInspection) -> PageDevToolsInspection {
        var joined = self
        joined.componentName = framework.componentName
        joined.framework = framework.framework
        joined.source = framework.source ?? source
        joined.ownerStack = framework.ownerStack
        joined.sourceMapURL = framework.sourceMapURL
        return joined
    }

    /// Older inspections may still have address attributes, even cut off partway through a value.
    public var exportableHTML: String? {
        guard let outerHTML,
            outerHTML.range(
                of: #"(?i)\s"# + PageDevToolsScript.addressAttribute + #"\s*="#, options: .regularExpression) == nil
        else { return nil }
        return outerHTML
    }

    /// The same element with each source that no folder vouches for down to its file's name.
    public func withoutLocalPaths() -> PageDevToolsInspection {
        var shown = self
        shown.source = source?.withoutLocalPath
        shown.ownerStack = ownerStack.map { PageDevToolsOwnerFrame(name: $0.name, source: $0.source?.withoutLocalPath) }
        // Vite serves files outside its root by their whole path.
        if sourceMapURL?.contains("/@fs/") == true { shown.sourceMapURL = nil }
        return shown
    }
}

/// What the person's click, or their Escape, in the element picker came to.
public struct PageDevToolsPick: Codable, Sendable, Hashable {
    public enum Status: String, Codable, Sendable {
        case picked
        /// The person took back the element with the same `mark` by Shift-clicking it again.
        case takenBack
        /// The person pressed ⌘C to copy the element rather than ask about it.
        case copied
        case cancelled
    }

    public let status: Status
    /// The person held Shift, so the picker stays for another element.
    public let continuePicking: Bool
    /// Names an element that stays marked on the page while the person picks more.
    public let mark: Int?
    /// The part of the view that shows the element, or nil when nothing there may be pictured.
    public let crop: PageDevToolsBounds?
    /// The way to the element from the document's root, by which the page's own world finds it again.
    public let path: [PageDevToolsDOMStep]?
    public let inspection: PageDevToolsInspection?

    public init(
        status: Status, continuePicking: Bool = false, mark: Int? = nil, crop: PageDevToolsBounds? = nil,
        path: [PageDevToolsDOMStep]? = nil, inspection: PageDevToolsInspection? = nil
    ) {
        self.status = status
        self.continuePicking = continuePicking
        self.mark = mark
        self.crop = crop
        self.path = path
        self.inspection = inspection
    }
}

/// On-demand DOM/component inspector and cleanly teardown-capable loopback dev telemetry scripts.
public enum PageDevToolsScript {
    // MARK: - Static Variables

    public static let maxTelemetryEntries = 100
    public static let maxTelemetryBytes = 4096
    public static let maxOuterHTMLChars = 600
    public static let maxOwnerStackFrames = 6
    public static let maxComponentNameChars = 160
    public static let maxSourcePathChars = 512
    public static let maxHeadlineChars = 72
    public static let loopbackHandlerName = "ohmDevTelemetry"

    private static let hydrationMarkers: [String] = [
        "hydration failed",
        "hydration completed but contains mismatches",
        "hydration node mismatch",
        "hydration_mismatch",
        "hydration mismatch",
        "text content does not match",
        "didn't match",
        "did not match",
        "minified react error #418",
        "minified react error #419",
        "minified react error #422",
        "minified react error #423",
        "minified react error #425",
    ]

    /// Names of address parameters whose values are secrets, for a regular expression in Swift or JavaScript.
    private static let secretParameters =
        #"(?:[\w.-]*(?:token|secret|passw(?:or)?d|api[_-]?key|signature|credential)|key|code|auth|authorization|"#
        + #"session|session_?id|sid|cookie|sig|bearer|jwt|otp)"#
    private static let secretParameterRx = try! NSRegularExpression(
        pattern: #"([?&#;]"# + secretParameters + #"=)[^&#;\s"']*"#, options: .caseInsensitive)

    fileprivate static let addressAttribute =
        "(?:href|src|action|formaction|poster|cite|data|srcset|xlink:href|imagesrcset|ping|background|srcdoc)"

    private static let unsafeSchemes = ["javascript:", "data:", "vbscript:", "blob:"]

    private static let pathPrefixesToStrip = [
        "webpack-internal:///./",
        "webpack-internal:///",
        "app-pages-browser:///./",
        "app-pages-browser:///",
        "webpack://_N_E/./",
        "webpack://./",
        "webpack://",
        "rsc://React/Server/",
        "(app-pages-browser)/./",
        "(app-pages-browser)/",
        "(rsc)/./",
        "(rsc)/",
        "(ssr)/./",
        "(ssr)/",
        "file://",
        "/@fs",
    ]

    // MARK: - Actions - Origin & Validation

    /// Strict narrow loopback dev origin check (`localhost`, `*.localhost`, `127.x.y.z`, `[::1]`).
    /// Explicitly excludes LAN ranges such as `192.168.x.x` and `file://`.
    public static func isLoopbackDevOrigin(_ url: URL?) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return false
        }
        let host = (url.host ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host.isEmpty { return false }
        if host == "localhost" || host.hasSuffix(".localhost") || host == "::1" { return true }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        return octets.count == 4 && octets.first == "127" && octets.allSatisfy { UInt8($0) != nil }
    }

    public static func isHydrationError(_ text: String) -> Bool {
        let lower = text.lowercased()
        return hydrationMarkers.contains { lower.contains($0) }
    }

    /// An error's own words in one short line: without what every uncaught one starts with, or what JavaScriptCore adds.
    public static func headline(of error: String) -> String {
        let line = error.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let words = line.trimmingCharacters(in: .whitespaces)
            .replacing(#/^Uncaught (?:\(in promise\) )?/#, with: "")
            .replacing(#/^(?:[A-Z]\w*)?Error: /#, with: "")
            .replacing(#/\.? \((?:In '|evaluating ').*$/#, with: "")
        guard words.count > maxHeadlineChars else { return words }
        return words.prefix(maxHeadlineChars - 1).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// The file's name and line of an error's `source`, or nil when that is the page's own document.
    public static func sourceLine(of source: String?, line: Int) -> String? {
        guard line > 0, let path = source.flatMap(normalizeSourcePath),
            let name = path.split(separator: "/").last, name.contains("."), !path.hasSuffix("/")
        else { return nil }
        return "\(name):\(line)"
    }

    /// Normalizes an untrusted framework source path from the page, rejecting control chars and dangerous schemes.
    public static func normalizeSourcePath(_ raw: String) -> String? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty,
            !cleaned.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
        else { return nil }

        let lower = cleaned.lowercased()
        if unsafeSchemes.contains(where: { lower.hasPrefix($0) }) { return nil }

        // If it's an http/https dev-server URL, keep only its path (never credentials or query tokens).
        if lower.hasPrefix("http://") || lower.hasPrefix("https://"), let url = URL(string: cleaned) {
            cleaned = url.path
        } else {
            if let q = cleaned.firstIndex(of: "?") { cleaned = String(cleaned[..<q]) }
            if let h = cleaned.firstIndex(of: "#") { cleaned = String(cleaned[..<h]) }
        }

        if let decoded = cleaned.removingPercentEncoding,
            !decoded.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
        {
            cleaned = decoded
        }

        for prefix in pathPrefixesToStrip where cleaned.lowercased().hasPrefix(prefix.lowercased()) {
            cleaned = String(cleaned.dropFirst(prefix.count))
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        if cleaned.count > maxSourcePathChars {
            cleaned = String(cleaned.prefix(maxSourcePathChars))
        }
        return cleaned
    }

    /// `address` without the name and password it may carry, and with the values of secret parameters redacted.
    public static func sanitizeAddress(_ address: String) -> String {
        var clean = address
        if var parts = URLComponents(string: address), parts.user != nil || parts.password != nil {
            parts.user = nil
            parts.password = nil
            // An address that can't be written again without them is not written at all.
            clean = parts.string ?? SecretRedactor.placeholder
        }
        clean = secretParameterRx.stringByReplacingMatches(
            in: clean, range: NSRange(location: 0, length: clean.utf16.count),
            withTemplate: "$1\(SecretRedactor.placeholder)")
        return SecretRedactor.redact(clean)
    }

    /// Resolves `raw` relative to `workspaceRoot` and returns a safe relative path only if it stays inside the root.
    public static func resolveWorkspacePath(_ raw: String, workspaceRoot: String) -> String? {
        guard let normalized = normalizeSourcePath(raw) else { return nil }
        let rootURL = URL(fileURLWithPath: workspaceRoot, isDirectory: true).standardizedFileURL
            .resolvingSymlinksInPath()
        let rootPath = rootURL.path
        guard !rootPath.isEmpty else { return nil }

        func relative(_ url: URL) -> String? {
            let path = url.standardizedFileURL.resolvingSymlinksInPath().path
            if path == rootPath { return "" }
            let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
            return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : nil
        }

        let inRoot = rootURL.appendingPathComponent(normalized)
        guard normalized.hasPrefix("/") else { return relative(inRoot) }
        if let path = relative(URL(fileURLWithPath: normalized)) { return path }
        // A dev server names a source by its address, `/src/App.tsx`, which starts at the folder it serves.
        guard let served = relative(inRoot), FileManager.default.fileExists(atPath: inRoot.path) else { return nil }
        return served
    }

    /// Sanitizes untrusted inspection output using `SecretRedactor` and strict length/path validation.
    public static func sanitizeInspection(
        _ raw: PageDevToolsInspection, knownSecrets: [String] = [], workspaceRoot: String? = nil
    ) -> PageDevToolsInspection {
        func scrub(_ value: String?, limit: Int) -> String? {
            guard let value else { return nil }
            let clean = SecretRedactor.redact(value, knownSecrets: knownSecrets)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return nil }
            return clean.count > limit ? String(clean.prefix(limit)) : clean
        }

        func cleanSource(_ source: PageDevToolsSource?) -> PageDevToolsSource? {
            guard let source, let rawPath = normalizeSourcePath(source.file) else { return nil }
            let finalPath: String
            if let workspaceRoot {
                guard let relative = resolveWorkspacePath(rawPath, workspaceRoot: workspaceRoot) else { return nil }
                finalPath = relative
            } else {
                finalPath = rawPath
            }
            guard !finalPath.isEmpty else { return nil }
            let safePath = SecretRedactor.redact(finalPath, knownSecrets: knownSecrets)
            let line = source.line.flatMap { $0 > 0 ? $0 : nil }
            let col = source.column.flatMap { $0 > 0 ? $0 : nil }
            return PageDevToolsSource(file: safePath, line: line, column: col)
        }

        let cleanFrames = raw.ownerStack.prefix(maxOwnerStackFrames).compactMap { frame -> PageDevToolsOwnerFrame? in
            guard let name = scrub(frame.name, limit: maxComponentNameChars) else { return nil }
            return PageDevToolsOwnerFrame(name: name, source: cleanSource(frame.source))
        }

        var cleanStyles: [String: String] = [:]
        for (key, value) in raw.styles.prefix(32) {
            if let safeKey = scrub(key, limit: 48), let safeVal = scrub(value, limit: 160) {
                cleanStyles[safeKey] = safeVal
            }
        }

        let safeMapURL: String? = raw.sourceMapURL.flatMap { candidate in
            guard let url = URL(string: candidate), isLoopbackDevOrigin(url) else { return nil }
            return SecretRedactor.redact(url.absoluteString, knownSecrets: knownSecrets)
        }

        let rawHTMLRedacted = raw.outerHTML.map { SecretRedactor.redact($0, knownSecrets: knownSecrets) }
        let htmlContainedSecret = raw.outerHTML != nil && rawHTMLRedacted != raw.outerHTML
        let safeHTML = rawHTMLRedacted.map {
            $0.count > maxOuterHTMLChars ? String($0.prefix(maxOuterHTMLChars)) : $0
        }
        let nameContainedSecret =
            raw.accessibleName.map { SecretRedactor.redact($0, knownSecrets: knownSecrets) != $0 } ?? false
        let isSensitive = raw.isSensitive || htmlContainedSecret || nameContainedSecret

        let safeContrast = raw.contrast.flatMap { contrast -> PageDevToolsContrast? in
            guard (1...21).contains(contrast.ratio), let foreground = scrub(contrast.foreground, limit: 64),
                let background = scrub(contrast.background, limit: 64)
            else { return nil }
            return PageDevToolsContrast(
                ratio: contrast.ratio, foreground: foreground, background: background, aa: contrast.aa,
                aaLarge: contrast.aaLarge, aaa: contrast.aaa)
        }

        return PageDevToolsInspection(
            found: raw.found,
            tag: scrub(raw.tag, limit: 48),
            id: scrub(raw.id, limit: 120),
            classes: raw.classes.prefix(24).compactMap { scrub($0, limit: 80) },
            componentName: scrub(raw.componentName, limit: maxComponentNameChars),
            framework: scrub(raw.framework, limit: 24),
            source: cleanSource(raw.source),
            ownerStack: cleanFrames,
            testID: scrub(raw.testID, limit: 160),
            selector: scrub(raw.selector, limit: 800),
            outerHTML: safeHTML,
            bounds: raw.bounds?.plausible,
            styles: cleanStyles,
            role: scrub(raw.role, limit: 64),
            accessibleName: isSensitive
                ? raw.accessibleName.map { _ in SecretRedactor.placeholder } : scrub(raw.accessibleName, limit: 240),
            contrast: safeContrast,
            isPasswordOrVaultMasked: raw.isPasswordOrVaultMasked,
            isSensitive: isSensitive,
            sourceMapURL: safeMapURL,
            error: scrub(raw.error, limit: 300))
    }

    public static func parseInspection(
        from raw: Any?, knownSecrets: [String] = [], workspaceRoot: String? = nil
    ) -> PageDevToolsInspection? {
        guard let raw, JSONSerialization.isValidJSONObject(raw),
            let data = try? JSONSerialization.data(withJSONObject: raw),
            let decoded = try? JSONDecoder().decode(PageDevToolsInspection.self, from: data)
        else { return nil }
        return sanitizeInspection(decoded, knownSecrets: knownSecrets, workspaceRoot: workspaceRoot)
    }

    /// Reads what `pickElementScript(session:)` or `pickElementScript(atX:y:)` answered, sanitized as an inspection is.
    public static func parsePick(
        from raw: Any?, knownSecrets: [String] = [], workspaceRoot: String? = nil
    ) -> PageDevToolsPick? {
        guard let raw, JSONSerialization.isValidJSONObject(raw),
            let data = try? JSONSerialization.data(withJSONObject: raw),
            let pick = try? JSONDecoder().decode(PageDevToolsPick.self, from: data)
        else { return nil }
        switch pick.status {
        case .cancelled: return PageDevToolsPick(status: .cancelled)
        case .takenBack: return PageDevToolsPick(status: .takenBack, continuePicking: true, mark: pick.mark)
        case .picked, .copied: break
        }
        guard let inspection = pick.inspection, inspection.found else { return nil }
        let sanitized = sanitizeInspection(inspection, knownSecrets: knownSecrets, workspaceRoot: workspaceRoot)
        return PageDevToolsPick(
            status: pick.status, continuePicking: pick.continuePicking, mark: pick.mark,
            crop: sanitized.isPasswordOrVaultMasked || sanitized.isSensitive ? nil : pick.crop?.plausible,
            path: pick.path,
            inspection: sanitized)
    }

    /// Truncates `text` safely to at most `maxBytes` UTF-8 bytes.
    public static func truncateUTF8(_ text: String, maxBytes: Int = maxTelemetryBytes) -> String {
        guard text.utf8.count > maxBytes else { return text }
        var end = text.utf8.index(text.utf8.startIndex, offsetBy: max(0, maxBytes))
        while end > text.startIndex, end.samePosition(in: text) == nil {
            end = text.utf8.index(before: end)
        }
        return String(text[..<end])
    }

    // MARK: - Actions - Scripts

    /// Going into the frames a script may read and back out, for whatever may pick or name an element inside one. A
    /// frame of another site stays one element, as its document can't be read.
    private static let framesJS = #"""
        const documentIn = (el) => {
          if (!/^i?frame$/i.test(el?.tagName || '')) return null;
          try { return el.contentDocument; } catch (_) { return null; }
        };
        // The frame that shows the element's document, or null in the document this runs in.
        const frameOf = (el) => {
          const view = el.ownerDocument.defaultView;
          if (!view || view === window) return null;
          try { return view.frameElement; } catch (_) { return null; }
        };
        // Whether the page still has the element, which a frame that went or loaded another document takes with it.
        const isHere = (el) => {
          for (let cur = el; cur; cur = frameOf(cur)) {
            if (!cur.isConnected || !cur.ownerDocument.defaultView) return false;
          }
          return true;
        };
        // Where a frame's document begins in the document around it, and how much larger it is shown there.
        const frameSpace = (frame) => {
          const rect = frame.getBoundingClientRect();
          const { paddingLeft, paddingTop } = getComputedStyle(frame);
          const scaleX = rect.width / frame.offsetWidth || 1;
          const scaleY = rect.height / frame.offsetHeight || 1;
          return {
            left: rect.left + (frame.clientLeft + (parseFloat(paddingLeft) || 0)) * scaleX,
            top: rect.top + (frame.clientTop + (parseFloat(paddingTop) || 0)) * scaleY,
            scaleX, scaleY
          };
        };
        // The element's box as the view shows it, out through every frame it is in.
        const viewRect = (el) => {
          let { left, top, width, height } = el.getBoundingClientRect();
          for (let frame = frameOf(el); frame; frame = frameOf(frame)) {
            const space = frameSpace(frame);
            [left, top] = [space.left + left * space.scaleX, space.top + top * space.scaleY];
            [width, height] = [width * space.scaleX, height * space.scaleY];
          }
          return { left, top, width, height, right: left + width, bottom: top + height };
        };
        // A selector for something in a frame names the frame first: `#preview >>> button`.
        const INTO_FRAME = ' >>> ';
        const findBySelector = (selector) => {
          let scope = document;
          let el = null;
          for (const part of selector.split(INTO_FRAME)) {
            try { el = scope?.querySelector(part); } catch (_) { return null; }
            scope = documentIn(el);
          }
          return el || null;
        };

        """#

    /// The way from the document's root to an element, through open shadow roots and the frames `framesJS` reads, or null
    /// once it is cut off from it.
    private static let pathToJS = """
        const pathTo = (el) => {
          const steps = [];
          let cur = el;
          while (cur && cur !== document.documentElement) {
            const parent = cur.parentNode;
            if (!parent) return null;
            const shadow = parent.nodeType === 11 && Boolean(parent.host);
            const frame = parent.nodeType === 9 ? frameOf(cur) : null;
            const index = Array.prototype.indexOf.call(parent.children || [], cur);
            if (index < 0) return null;
            steps.unshift(frame ? { index, shadow, frame: true } : { index, shadow });
            cur = shadow ? parent.host : frame || parent;
          }
          return steps;
        };
        """

    /// Runs in `.agent` world to resolve a snapshot `ref` to a zero-mutation DOM path for `.page`-world inspection.
    public static func resolveRefPathScript(ref: String) -> String {
        """
        (() => {
          const REF = \(ProbeScript.encodeJSONString(ref));
          \(ProbeScript.resolveProbeEntryJSHelper)
          const entry = resolveProbeEntry(globalThis.__ohmProbeMap, REF);
          if (!entry || !entry.el || !entry.el.isConnected) {
            return { ok: false, error: 'Reference not found in current snapshot.' };
          }
          if (entry.frameChain && entry.frameChain.length > 0) {
            try {
              const docOrigin = originForDocument(entry.el.ownerDocument, location.origin);
              if (docOrigin !== location.origin) {
                return { ok: false, crossOrigin: true, error: 'Cannot inspect elements inside cross-origin frames.' };
              }
            } catch (_) {
              return { ok: false, crossOrigin: true, error: 'Cannot inspect elements inside cross-origin frames.' };
            }
          }
          const el = entry.el;
          if (el.ownerDocument && el.ownerDocument !== document) {
            return { ok: false, crossOrigin: true, error: 'Cannot inspect elements inside cross-origin frames.' };
          }
          \(framesJS)
          \(pathToJS)
          const steps = pathTo(el);
          if (!steps) return { ok: false, error: 'Could not locate element in document.' };
          const rect = el.getBoundingClientRect();
          const off = viewportOffsetForFrameChain(entry.frameChain);
          return {
            ok: true,
            steps,
            x: rect.left + off.x + rect.width / 2,
            y: rect.top + off.y + rect.height / 2
          };
        })()
        """
    }

    /// On-demand element inspector returning framework component-to-source mapping, owner stack,
    /// redacted outerHTML, computed CSS, accessible role/name, bounds, and WCAG contrast ratio.
    /// Leaves ZERO persistent globals or DOM mutations in the page.
    public static func inspectElementScript(
        ref: String? = nil, selector: String? = nil, x: Double? = nil, y: Double? = nil,
        pathSteps: [PageDevToolsDOMStep]? = nil
    ) -> String {
        inspectorScript(
            ref: ref, selector: selector, x: x, y: y, pathSteps: pathSteps,
            running: "return inspectElement(resolveTarget());")
    }

    /// Reads only what component made the element at `path`, which the page's own world alone knows, as an inspection to
    /// `joined(with:)` another. Null when the document no longer has a `tag` there.
    public static func frameworkScript(path: [PageDevToolsDOMStep], tag: String) -> String {
        inspectorScript(
            pathSteps: path,
            running: """
                const el = STEPS.length ? resolveTarget() : null;
                if (!el || el.tagName.toLowerCase() !== \(ProbeScript.encodeJSONString(tag))) return null;
                const found = inspectFramework(el);
                return found && {
                  found: true, classes: [], styles: {}, isPasswordOrVaultMasked: false, isSensitive: false, ...found
                };
                """)
    }

    /// The inspector's functions around `body`, which decides what to inspect and when.
    private static func inspectorScript(
        ref: String? = nil, selector: String? = nil, x: Double? = nil, y: Double? = nil,
        pathSteps: [PageDevToolsDOMStep]? = nil, running body: String
    ) -> String {
        let stepsJSON: String
        if let pathSteps,
            let data = try? JSONEncoder().encode(pathSteps),
            let str = String(data: data, encoding: .utf8)
        {
            stepsJSON = str
        } else {
            stepsJSON = "null"
        }
        let xJSON = x.map { $0.isFinite ? String($0) : "null" } ?? "null"
        let yJSON = y.map { $0.isFinite ? String($0) : "null" } ?? "null"
        return """
            (() => {
              const REF = \(ref.map(ProbeScript.encodeJSONString) ?? "null");
              const SEL = \(selector.map(ProbeScript.encodeJSONString) ?? "null");
              const PX = \(xJSON);
              const PY = \(yJSON);
              const STEPS = \(stepsJSON);
              const MAX_HTML = \(maxOuterHTMLChars);
              const MAX_FRAMES = \(maxOwnerStackFrames);

              \(framesJS)

              const cleanStr = (v, maxLen = 240) => {
                if (typeof v !== 'string') return null;
                const s = v.replace(/\\s+/g, ' ').trim();
                return s ? (s.length > maxLen ? s.slice(0, maxLen) : s) : null;
              };

              const redactText = (str) => {
                if (typeof str !== 'string' || !str) return '';
                let out = str;
                out = out.replace(/-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\\s\\S]*?(?:-----END [A-Z0-9 ]*PRIVATE KEY-----|$)/g, '[REDACTED]');
                out = out.replace(/\\b(?:gh[pousr]|github_pat)_[A-Za-z0-9_]{20,}/g, '[REDACTED]');
                out = out.replace(/\\bsk-(?:ant-|proj-)?(?=[A-Za-z0-9_-]*[0-9])[A-Za-z0-9_-]{20,}/g, '[REDACTED]');
                out = out.replace(/\\bAIza[0-9A-Za-z_-]{30,}/g, '[REDACTED]');
                out = out.replace(/\\bxox[abposr]-[A-Za-z0-9-]{10,}/g, '[REDACTED]');
                out = out.replace(/\\b(?:AKIA|ASIA)[0-9A-Z]{16}\\b/g, '[REDACTED]');
                out = out.replace(/\\b(Bearer|Basic)\\s+[A-Za-z0-9._~+\\/=-]{16,}/gi, '$1 [REDACTED]');
                out = out.replace(/(\\b[a-z][a-z0-9+.-]*:\\/\\/)[^\\s"<>\\/?#]+@/gi, '$1');
                out = out.replace(/([?&#;]\(secretParameters)=)[^&#;\\s"']*/gi, '$1[REDACTED]');
                return out;
              };

              const cssEscape = (v) => {
                if (typeof CSS !== 'undefined' && typeof CSS.escape === 'function') return CSS.escape(v);
                return String(v).replace(/[^a-zA-Z0-9_-]/g, '\\\\$&');
              };

              const selectorInDocument = (el) => {
                const scope = el.ownerDocument;
                if (el.id) {
                  const byId = '#' + cssEscape(el.id);
                  try { if (scope.querySelectorAll(byId).length === 1) return byId; } catch (_) {}
                }
                const testId = el.getAttribute('data-testid');
                if (testId) {
                  const byTest = '[data-testid="' + String(testId).replace(/\\\\/g, '\\\\\\\\').replace(/"/g, '\\\\"') + '"]';
                  try { if (scope.querySelectorAll(byTest).length === 1) return byTest; } catch (_) {}
                }
                const parts = [];
                let cur = el;
                const isUnique = () => {
                  try { return scope.querySelectorAll(parts.join(' > ')).length === 1; } catch (_) { return false; }
                };
                for (let depth = 0; cur && cur.nodeType === 1 && cur !== scope.documentElement && depth < 24; depth++) {
                  const tag = cur.tagName.toLowerCase();
                  if (cur.id) { parts.unshift('#' + cssEscape(cur.id)); break; }
                  let part = tag;
                  if (typeof cur.className === 'string') {
                    const cls = cur.className.split(/\\s+/).filter((c) => c && !c.startsWith('__') && c.length < 40).slice(0, 2);
                    if (cls.length) part += '.' + cls.map(cssEscape).join('.');
                  }
                  const parent = cur.parentElement;
                  if (parent) {
                    const sameTag = Array.from(parent.children).filter((k) => k.tagName === cur.tagName);
                    if (sameTag.length > 1) part += ':nth-of-type(' + (sameTag.indexOf(cur) + 1) + ')';
                  }
                  parts.unshift(part);
                  if (depth >= 5 && isUnique()) break;
                  cur = parent;
                }
                return parts.join(' > ') || el.tagName.toLowerCase();
              };

              const buildSelector = (el) => {
                const frame = frameOf(el);
                return (frame ? buildSelector(frame) + INTO_FRAME : '') + selectorInDocument(el);
              };

              const resolveTarget = () => {
                if (Array.isArray(STEPS) && STEPS.length > 0) {
                  let cur = document.documentElement;
                  for (const step of STEPS) {
                    if (!cur) return null;
                    const root = step.shadow ? cur.shadowRoot : step.frame ? documentIn(cur) : cur;
                    if (!root || !root.children || step.index < 0 || step.index >= root.children.length) return null;
                    cur = root.children[step.index];
                  }
                  return cur && cur.nodeType === 1 ? cur : null;
                }
                if (SEL) return findBySelector(SEL);
                if (PX !== null && PY !== null) {
                  let hit = document.elementFromPoint(PX, PY);
                  while (hit && hit.shadowRoot) {
                    const inner = hit.shadowRoot.elementFromPoint(PX, PY);
                    if (!inner || inner === hit) break;
                    hit = inner;
                  }
                  return hit || null;
                }
                if (REF) {
                  const byAttr = document.querySelector('[data-ohm-ref="' + String(REF).replace(/"/g, '') + '"]');
                  if (byAttr) return byAttr;
                  if (globalThis.__ohmProbeMap instanceof Map && globalThis.__ohmProbeMap.has(REF)) {
                    return globalThis.__ohmProbeMap.get(REF)?.el || null;
                  }
                }
                return null;
              };

              const safePosInt = (v) => (typeof v === 'number' && Number.isSafeInteger(v) && v > 0 ? v : null);

              const parseStackFrame = (stack) => {
                if (!stack) return null;
                const text = typeof stack === 'string' ? stack : (typeof stack.stack === 'string' ? stack.stack : null);
                if (!text) return null;
                const lines = text.split(/\\r?\\n/);
                for (const rawLine of lines) {
                  const line = rawLine.trim();
                  if (!line || line === 'Error' || line.includes('react-dom') || line.includes('react_jsx') ||
                      line.includes('react.development') || line.includes('chunk-')) continue;
                  // V8/Chromium: at Component (http://localhost:3000/src/App.tsx:12:5)
                  let m = /^at\\s+(?:async\\s+)?(?:([^\\s(]+)\\s+)?\\(?(.+?):(\\d+):(\\d+)\\)?$/.exec(line);
                  if (m) {
                    return { name: m[1] || null, file: m[2], line: safePosInt(parseInt(m[3], 10)), column: safePosInt(parseInt(m[4], 10)) };
                  }
                  // JavaScriptCore/Safari: Component@http://localhost:3000/src/App.tsx:12:5
                  m = /^(?:([^@\\s]+)@)?(.+?):(\\d+):(\\d+)$/.exec(line);
                  if (m && (m[2].includes('/') || m[2].includes('.'))) {
                    return { name: m[1] || null, file: m[2], line: safePosInt(parseInt(m[3], 10)), column: safePosInt(parseInt(m[4], 10)) };
                  }
                }
                return null;
              };

              const isUserComponentName = (name) => {
                if (!name || typeof name !== 'string') return false;
                return name !== 'Anonymous' && name !== 'Fragment' && name !== 'React.Fragment' && name.length <= 160;
              };

              const fiberComponentName = (fiber) => {
                if (!fiber) return null;
                const t = fiber.type || fiber.elementType;
                if (!t) return null;
                if (typeof t === 'string') return null;
                if (typeof t === 'function') return cleanStr(t.displayName || t.name, 160);
                if (typeof t === 'object') {
                  return cleanStr(t.displayName || t.name || t.render?.displayName || t.render?.name || t.type?.displayName || t.type?.name, 160);
                }
                return null;
              };

              const fiberSource = (fiber) => {
                if (!fiber) return null;
                const ds = fiber._debugSource;
                if (ds && typeof ds.fileName === 'string') {
                  return {
                    file: ds.fileName,
                    line: safePosInt(ds.lineNumber),
                    column: safePosInt(ds.columnNumber),
                    rawURL: ds.fileName.startsWith('http') ? ds.fileName : null
                  };
                }
                const parsed = parseStackFrame(fiber._debugStack);
                if (parsed && parsed.file) {
                  return {
                    file: parsed.file,
                    line: parsed.line || null,
                    column: parsed.column || null,
                    rawURL: parsed.file.startsWith('http') ? parsed.file : null
                  };
                }
                return null;
              };

              const inspectReact = (el) => {
                let cur = el;
                let fiber = null;
                while (cur && cur.nodeType === 1 && !fiber) {
                  const keys = Object.keys(cur);
                  for (const k of keys) {
                    if (k.startsWith('__reactFiber$') || k.startsWith('__reactInternalInstance$')) {
                      fiber = cur[k];
                      break;
                    }
                  }
                  cur = cur.parentElement;
                }
                if (!fiber) return null;
                const frames = [];
                const seen = new Set();
                let source = fiberSource(fiber);
                let walk = fiber._debugOwner || fiber.return;
                let guard = 0;
                while (walk && frames.length < MAX_FRAMES && guard++ < 64) {
                  const name = fiberComponentName(walk);
                  const src = fiberSource(walk);
                  if (!source && src) source = src;
                  if (isUserComponentName(name)) {
                    const key = name + '|' + (src?.file || '') + '|' + (src?.line || '');
                    if (!seen.has(key)) {
                      seen.add(key);
                      frames.push({ name, source: src ? { file: src.file, line: src.line, column: src.column } : null, rawURL: src?.rawURL || null });
                    }
                  }
                  walk = walk._debugOwner || walk.return;
                }
                // Include component directly on the fiber itself if it's a component fiber.
                const directName = fiberComponentName(fiber);
                if (isUserComponentName(directName)) {
                  const src = fiberSource(fiber);
                  frames.unshift({ name: directName, source: src ? { file: src.file, line: src.line, column: src.column } : null, rawURL: src?.rawURL || null });
                }
                const trimmed = frames.slice(0, MAX_FRAMES);
                const top = trimmed[0] || null;
                const primarySource = top?.source || (source ? { file: source.file, line: source.line, column: source.column } : null);
                const rawURL = top?.rawURL || source?.rawURL || null;
                let sourceMapURL = null;
                if (rawURL) {
                  try {
                    const u = new URL(rawURL, location.href);
                    if (u.origin === location.origin && /^(localhost|127\\.\\d+\\.\\d+\\.\\d+|\\[::1\\]|.+\\.localhost)$/i.test(u.hostname)) {
                      sourceMapURL = u.origin + u.pathname + '.map';
                    }
                  } catch (_) {}
                }
                return {
                  framework: 'react',
                  componentName: top?.name || null,
                  source: primarySource,
                  ownerStack: trimmed.map((f) => ({ name: f.name, source: f.source })),
                  sourceMapURL
                };
              };

              const inspectSvelte = (el) => {
                let cur = el;
                const frames = [];
                while (cur && cur.nodeType === 1 && frames.length < MAX_FRAMES) {
                  const meta = cur.__svelte_meta;
                  if (meta && meta.loc && typeof meta.loc.file === 'string') {
                    const file = meta.loc.file;
                    const base = file.split('/').pop()?.replace(/\\.svelte$/i, '') || file;
                    const src = {
                      file,
                      line: typeof meta.loc.line === 'number' ? safePosInt(meta.loc.line + 1) : null,
                      column: typeof meta.loc.char === 'number' ? safePosInt(meta.loc.char + 1) : null
                    };
                    if (!frames.length || frames[frames.length - 1].source?.file !== file) {
                      frames.push({ name: base, source: src });
                    }
                  }
                  cur = cur.parentElement;
                }
                if (!frames.length) return null;
                return {
                  framework: 'svelte',
                  componentName: frames[0].name,
                  source: frames[0].source,
                  ownerStack: frames,
                  sourceMapURL: null
                };
              };

              const inspectVue = (el) => {
                let cur = el;
                let inst = null;
                while (cur && cur.nodeType === 1 && !inst) {
                  if (cur.__vueParentComponent) inst = cur.__vueParentComponent;
                  else if (cur.__vue__) inst = cur.__vue__;
                  cur = cur.parentElement;
                }
                if (!inst) return null;
                const frames = [];
                let walk = inst;
                let guard = 0;
                while (walk && frames.length < MAX_FRAMES && guard++ < 40) {
                  const type = walk.type || walk.$options || {};
                  const file = typeof type.__file === 'string' ? type.__file : null;
                  const name = cleanStr(type.__name || type.name || (file ? file.split('/').pop()?.replace(/\\.vue$/i, '') : null), 160);
                  if (name || file) {
                    frames.push({
                      name: name || 'Anonymous',
                      source: file ? { file, line: 1, column: 1 } : null
                    });
                  }
                  walk = walk.parent || walk.$parent || null;
                }
                if (!frames.length) return null;
                return {
                  framework: 'vue',
                  componentName: frames[0].name,
                  source: frames[0].source,
                  ownerStack: frames,
                  sourceMapURL: null
                };
              };

              \(ProbeScript.sensitiveElementJSHelper)
              const SECRET_FIELD_RE = /secret|token|api[-_]?key/i;
              // Vault keeps what it filled in the window of the document it filled it in, a frame's in the frame's.
              const isVaultFilled = (node) =>
                node.ownerDocument?.defaultView?.__ohmVaultFilledElements?.has?.(node) === true;
              const isSensitiveNode = (node) => isSensitiveElement(node) || isVaultFilled(node) || (isElementLike(node) &&
                /^(input|textarea|select)$/i.test(node.tagName) &&
                (SECRET_FIELD_RE.test(node.getAttribute('name') || '') || SECRET_FIELD_RE.test(node.id || '')));
              // Whether `el` or anything it lies in, through shadow roots and frames, holds a secret.
              const isWithinSensitive = (el) => {
                for (let cur = el; cur; cur = cur.parentElement || cur.getRootNode()?.host || frameOf(cur)) {
                  if (isSensitiveNode(cur)) return true;
                }
                return false;
              };

              const REDACTED = '[REDACTED]';
              // The words in `root` up to `limit`, less those of anything that holds a secret.
              const safeText = (root, limit = 240) => {
                let text = '';
                const read = (node) => {
                  if (text.length > limit * 2) return;
                  if (node.nodeType === 3) { text += node.data.replace(/\\s+/g, ' '); return; }
                  if (node.nodeType !== 1 || /^(script|style|noscript|template|textarea)$/i.test(node.tagName)) return;
                  if (isSensitiveNode(node)) { text += ' ' + REDACTED + ' '; return; }
                  for (const child of node.childNodes) read(child);
                };
                if (root) isWithinSensitive(root) ? text = REDACTED : read(root);
                return cleanStr(redactText(text), limit);
              };

              // Vault marks elements, not copies of them, so the element and its copy are walked side by side. The copy
              // belongs to a document that runs nothing.
              const redactHTML = (el) => {
                let masked = false;
                const copied = document.implementation.createHTMLDocument('').importNode(el, true);
                const walk = (real, copy, isSecret) => {
                  if (isSecret) masked = true;
                  for (const attribute of Array.from(copy.attributes)) {
                    const { name, value } = attribute;
                    if (/^\(addressAttribute)$/i.test(name)) {
                      copy.removeAttributeNode(attribute);
                      continue;
                    }
                    const isNamedSecret = /^data-(token|secret|api-?key|auth)/i.test(name);
                    if (isNamedSecret) masked = true;
                    const isKept = isSecret ? /^(type|name|id|class|role|autocomplete)$/i.test(name) : !isNamedSecret;
                    const clean = isKept ? redactText(value) : REDACTED;
                    if (clean !== value) attribute.value = clean;
                  }
                  if (isSecret) {
                    if (copy.childNodes.length) copy.textContent = REDACTED;
                    return;
                  }
                  copy.content?.replaceChildren?.();
                  const copies = Array.from(copy.children);
                  Array.from(real.children).forEach((child, index) => {
                    if (copies[index]) walk(child, copies[index], isSensitiveNode(child));
                  });
                };
                walk(el, copied, isWithinSensitive(el));
                let html = redactText(copied.outerHTML || '');
                if (html.length > MAX_HTML) html = html.slice(0, MAX_HTML - 1) + '…';
                return { html, masked };
              };

              const parseColor = (raw) => {
                if (!raw || typeof raw !== 'string') return null;
                const s = raw.trim().toLowerCase();
                if (s === 'transparent') return [0, 0, 0, 0];
                let m = /^rgba?\\(\\s*([\\d.]+)[,\\s]+([\\d.]+)[,\\s]+([\\d.]+)(?:\\s*[,\\/]\\s*([\\d.]+%?))?\\s*\\)$/.exec(s);
                if (m) {
                  let a = 1;
                  if (m[4] !== undefined) a = m[4].endsWith('%') ? parseFloat(m[4]) / 100 : parseFloat(m[4]);
                  return [Number(m[1]), Number(m[2]), Number(m[3]), Math.max(0, Math.min(1, a))];
                }
                m = /^#([0-9a-f]{3,8})$/.exec(s);
                if (m) {
                  const h = m[1];
                  if (h.length === 3) return [parseInt(h[0]+h[0],16), parseInt(h[1]+h[1],16), parseInt(h[2]+h[2],16), 1];
                  if (h.length === 6) return [parseInt(h.slice(0,2),16), parseInt(h.slice(2,4),16), parseInt(h.slice(4,6),16), 1];
                  if (h.length === 8) return [parseInt(h.slice(0,2),16), parseInt(h.slice(2,4),16), parseInt(h.slice(4,6),16), parseInt(h.slice(6,8),16)/255];
                }
                return null;
              };

              const blend = (top, bottom) => {
                const a = top[3] + bottom[3] * (1 - top[3]);
                if (a <= 0) return [0, 0, 0, 0];
                return [
                  (top[0] * top[3] + bottom[0] * bottom[3] * (1 - top[3])) / a,
                  (top[1] * top[3] + bottom[1] * bottom[3] * (1 - top[3])) / a,
                  (top[2] * top[3] + bottom[2] * bottom[3] * (1 - top[3])) / a,
                  a
                ];
              };

              const luminance = ([r, g, b]) => {
                const ch = (v) => {
                  const c = v / 255;
                  return c <= 0.03928 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
                };
                return 0.2126 * ch(r) + 0.7152 * ch(g) + 0.0722 * ch(b);
              };

              const formatRGBA = (c) => {
                const r = Math.round(c[0]), g = Math.round(c[1]), b = Math.round(c[2]);
                return c[3] >= 0.999 ? 'rgb(' + r + ', ' + g + ', ' + b + ')' : 'rgba(' + r + ', ' + g + ', ' + b + ', ' + Number(c[3].toFixed(2)) + ')';
              };

              const computeContrast = (el, cs) => {
                const fg = parseColor(cs.color);
                if (!fg) return null;
                let bg = [0, 0, 0, 0];
                let cur = el;
                while (cur && cur.nodeType === 1) {
                  const parsed = parseColor(getComputedStyle(cur).backgroundColor);
                  if (parsed && parsed[3] > 0) {
                    bg = blend(bg, parsed);
                    if (bg[3] >= 0.999) break;
                  }
                  cur = cur.parentElement || frameOf(cur);
                }
                if (bg[3] < 0.999) bg = blend(bg, [255, 255, 255, 1]);
                const effFg = fg[3] < 0.999 ? blend(fg, bg) : fg;
                const l1 = luminance(effFg), l2 = luminance(bg);
                const ratio = Math.round(((Math.max(l1, l2) + 0.05) / (Math.min(l1, l2) + 0.05)) * 100) / 100;
                const fontSize = parseFloat(cs.fontSize) || 16;
                const fontWeight = parseInt(cs.fontWeight, 10) || 400;
                const isLarge = fontSize >= 24 || (fontSize >= 18.66 && fontWeight >= 700);
                return {
                  ratio,
                  foreground: formatRGBA(effFg),
                  background: formatRGBA(bg),
                  aa: ratio >= (isLarge ? 3.0 : 4.5),
                  aaLarge: ratio >= 3.0,
                  aaa: ratio >= (isLarge ? 4.5 : 7.0)
                };
              };

              const inferRole = (el) => {
                const explicit = cleanStr(el.getAttribute('role'), 64);
                if (explicit) return explicit;
                const tag = el.tagName.toLowerCase();
                if (tag === 'a' && el.hasAttribute('href')) return 'link';
                if (tag === 'button') return 'button';
                if (tag === 'textarea') return 'textbox';
                if (tag === 'img') return 'img';
                if (tag === 'nav') return 'navigation';
                if (tag === 'select') return el.multiple ? 'listbox' : 'combobox';
                if (/^h[1-6]$/.test(tag)) return 'heading';
                if (tag === 'input') {
                  const t = (el.getAttribute('type') || el.type || 'text').toLowerCase();
                  const m = { submit: 'button', reset: 'button', button: 'button', checkbox: 'checkbox', radio: 'radio', search: 'searchbox', range: 'slider' };
                  return m[t] || 'textbox';
                }
                return tag;
              };

              const inferAccessibleName = (el) => {
                if (isWithinSensitive(el)) return REDACTED;
                const said = (name) => cleanStr(redactText(el.getAttribute(name) || ''), 240);
                const labelledBy = (el.getAttribute('aria-labelledby') || '').split(/\\s+/).filter(Boolean)
                  .map((id) => safeText(el.ownerDocument.getElementById(id)) || '').join(' ');
                let label = null;
                if (el.id) {
                  try { label = el.ownerDocument.querySelector('label[for="' + cssEscape(el.id) + '"]'); } catch (_) {}
                }
                return said('aria-label') || cleanStr(labelledBy, 240) || safeText(label) || said('alt') ||
                  said('title') || safeText(el);
              };

              const inspectFramework = (el) => inspectReact(el) || inspectSvelte(el) || inspectVue(el);

              const inspectElement = (el) => {
                if (!el) {
                  return {
                    found: false, classes: [], ownerStack: [], styles: {}, isPasswordOrVaultMasked: false, isSensitive: false,
                    error: 'Target element not found.'
                  };
                }

                const fw = inspectFramework(el);
                const dataSource = cleanStr(el.getAttribute('data-source'), 512);
                let fallbackSource = null;
                if (!fw?.source && dataSource) {
                  const m = /^(.+?)(?::(\\d+)(?::(\\d+))?)?$/.exec(dataSource);
                  if (m) fallbackSource = {
                    file: m[1],
                    line: m[2] ? safePosInt(parseInt(m[2], 10)) : null,
                    column: m[3] ? safePosInt(parseInt(m[3], 10)) : null
                  };
                }
                const cs = getComputedStyle(el);
                const rect = viewRect(el);
                const styles = {
                  display: cs.display,
                  position: cs.position,
                  flexDirection: cs.flexDirection,
                  gap: cs.gap,
                  padding: cs.padding,
                  margin: cs.margin,
                  fontSize: cs.fontSize,
                  lineHeight: cs.lineHeight,
                  fontWeight: cs.fontWeight,
                  fontFamily: cs.fontFamily,
                  color: cs.color,
                  backgroundColor: cs.backgroundColor,
                  borderRadius: cs.borderRadius,
                  zIndex: cs.zIndex,
                  opacity: cs.opacity
                };
                const { html, masked } = redactHTML(el);
                const classes = typeof el.className === 'string'
                  ? el.className.split(/\\s+/).filter(Boolean).slice(0, 24)
                  : [];
                return {
                  found: true,
                  tag: el.tagName.toLowerCase(),
                  id: cleanStr(el.id, 120),
                  classes,
                  componentName: fw?.componentName || null,
                  framework: fw?.framework || null,
                  source: fw?.source || fallbackSource,
                  ownerStack: fw?.ownerStack || [],
                  testID: cleanStr(el.getAttribute('data-testid'), 160),
                  selector: buildSelector(el),
                  outerHTML: html,
                  bounds: {
                    x: Math.round(rect.left * 100) / 100,
                    y: Math.round(rect.top * 100) / 100,
                    width: Math.round(rect.width * 100) / 100,
                    height: Math.round(rect.height * 100) / 100
                  },
                  styles,
                  role: inferRole(el),
                  accessibleName: inferAccessibleName(el),
                  contrast: computeContrast(el, cs),
                  isPasswordOrVaultMasked: masked,
                  isSensitive: isWithinSensitive(el),
                  sourceMapURL: fw?.sourceMapURL || null
                };
              };

              \(body)
            })()
            """
    }

    /// Lets the person point at an element, and answers the next one they pick as a `PageDevToolsPick`.
    /// A click picks and ends the picker. A Shift-click picks and keeps it, and running this again for the same
    /// `session` waits for the next. It draws in a closed shadow root and leaves nothing in the page once it ends.
    ///
    /// Run it in the `.agent` world, where the page's scripts can neither find it nor change what it calls. Events
    /// cross worlds, so it takes only those the person made.
    public static func pickElementScript(session: UUID) -> String {
        pickElementScript(session: session, takesScriptedEvents: false)
    }

    /// `takesScriptedEvents` lets a test point and click without a window.
    static func pickElementScript(session: UUID, takesScriptedEvents: Bool) -> String {
        inspectorScript(
            running: """
                const KEY = \(pickerKey(session));
                const TAKES_SCRIPTED = \(takesScriptedEvents);

                """ + overlayJS + pathToJS + "\n" + pickingJS + pickerJS)
    }

    /// Answers the element at a point of the view, as the picker would, without showing anything. For the `.agent` world.
    public static func pickElementScript(atX x: Double, y: Double) -> String {
        guard x.isFinite, y.isFinite else { return "({ status: 'cancelled', continuePicking: false })" }
        return inspectorScript(
            running: pathToJS + "\n" + pickingJS + """
                const el = hit(\(x) / viewScale() + viewLeft(), \(y) / viewScale() + viewTop(), null);
                return el ? picked(el, false) : cancelled;
                """)
    }

    /// Ends the picker of `session` from outside the page, as Escape does from inside it.
    public static func cancelPickingScript(session: UUID) -> String {
        """
        (() => {
          const picker = globalThis[\(pickerKey(session))];
          if (!picker || typeof picker.cancel !== 'function') return false;
          picker.cancel();
          return true;
        })()
        """
    }

    /// Where one session's picker waits for its next turn, a name no script can guess and define first.
    private static func pickerKey(_ session: UUID) -> String { "'__ohmDevPicker_\(session.uuidString)'" }

    /// Outlines the element `selector` names for a moment, bringing it into view first. False when it is gone.
    public static func highlightElementScript(selector: String) -> String {
        """
        (() => {
          \(framesJS)
          const el = findBySelector(\(ProbeScript.encodeJSONString(selector)));
          if (!el) return false;
          \(overlayJS)
          document.getElementById('ohm-dev-highlight-host')?.remove();
          const still = matchMedia('(prefers-reduced-motion: reduce)').matches;
          const first = viewRect(el);
          if (first.bottom < 0 || first.right < 0 || first.top > innerHeight || first.left > innerWidth) {
            el.scrollIntoView({ block: 'center', inline: 'nearest', behavior: 'instant' });
          } else if (frameOf(el)) {
            el.scrollIntoView({ block: 'nearest', inline: 'nearest', behavior: 'instant' });
          }
          const { host, box, mount, frameBox } = makeOverlay('ohm-dev-highlight-host');
          mount();
          const follow = () => {
            if (!host.isConnected) return;
            frameBox(el);
            requestAnimationFrame(follow);
          };
          frameBox(el);
          requestAnimationFrame(follow);
          box.style.setProperty('opacity', '1', 'important');
          if (!still) {
            setTimeout(() => {
              box.style.setProperty('transition', 'opacity 450ms ease-out', 'important');
              box.style.setProperty('opacity', '0', 'important');
            }, 250);
          }
          setTimeout(() => host.remove(), 700);
          return true;
        })()
        """
    }

    /// The outline both the picker and the highlight draw, with the element's padding in a faint green and its margin in
    /// a faint amber. Styles go through CSSOM, which a page's content policy leaves alone, and the host joins the top
    /// layer so an open dialog can't cover it. Needs `framesJS`.
    private static let overlayJS = #"""
        const makeOverlay = (id) => {
          const style = (node, values) => {
            for (const [name, value] of Object.entries(values)) node.style.setProperty(name, value, 'important');
          };
          const make = (values) => {
            const node = document.createElementNS('http://www.w3.org/1999/xhtml', 'div');
            style(node, values);
            return node;
          };
          const host = make({
            all: 'initial', display: 'block', position: 'fixed', inset: '0', width: 'auto', height: 'auto', margin: '0',
            padding: '0', border: '0', background: 'transparent', overflow: 'visible', 'max-width': 'none',
            'max-height': 'none', 'pointer-events': 'none', 'z-index': '2147483647'
          });
          host.id = id;
          host.setAttribute('aria-hidden', 'true');
          const root = host.attachShadow({ mode: 'closed' });
          const box = make({
            position: 'fixed', left: '0', top: '0', 'box-sizing': 'border-box', 'pointer-events': 'none', opacity: '0',
            outline: '1.5px solid rgba(0, 122, 255, 0.9)', 'outline-offset': '-1.5px', 'border-radius': '3px',
            background: 'rgba(0, 122, 255, 0.06)'
          });
          // Each is a frame of its own color around what lies inside it. They hang from the box, so they move with it.
          const [margins, paddings] = ['rgba(255, 159, 10, 0.15)', 'rgba(52, 199, 89, 0.15)'].map((color) => make({
            position: 'absolute', 'box-sizing': 'border-box', border: `0 solid ${color}`, 'pointer-events': 'none'
          }));
          box.append(margins, paddings);
          root.append(box);
          const mount = () => {
            let dialogs = [];
            try { dialogs = document.querySelectorAll('dialog:modal'); } catch (_) {}
            (dialogs[dialogs.length - 1] || document.documentElement).append(host);
            try {
              host.popover = 'manual';
              host.showPopover();
            } catch (_) {}
          };
          const sides = ['Top', 'Right', 'Bottom', 'Left'];
          const lay = (band, insets, widths) => style(band, {
            inset: insets.map((inset) => `${inset}px`).join(' '),
            'border-width': widths.map((width) => `${width}px`).join(' ')
          });
          const laySpacing = (el, rect, styles) => {
            const scale = el.offsetWidth ? rect.width / el.offsetWidth : 1;
            const read = (name) => sides.map((side) => Math.max(0, parseFloat(styles[name(side)]) || 0) * scale);
            const margin = read((side) => `margin${side}`);
            const border = read((side) => `border${side}Width`);
            const padding = read((side) => `padding${side}`);
            // Words in a line take no room above or below, whatever margin they have there.
            const isReplaced = /^(img|video|canvas|svg|i?frame|object|embed)$/i.test(el.tagName);
            if (styles.display === 'inline' && !isReplaced) margin[0] = margin[2] = 0;
            // The box begins 1px outside the element.
            lay(margins, margin.map((width) => 1 - width), margin);
            lay(paddings, border.map((width) => 1 + width), padding);
          };
          const frameBox = (el) => {
            const rect = viewRect(el);
            const styles = getComputedStyle(el);
            const { borderRadius } = styles;
            laySpacing(el, rect, styles);
            style(box, {
              transform: `translate(${rect.left - 1}px, ${rect.top - 1}px)`, width: `${rect.width + 2}px`,
              height: `${rect.height + 2}px`, 'border-radius': parseFloat(borderRadius) > 3 ? borderRadius : '3px'
            });
          };
          return { host, root, box, make, style, mount, frameBox };
        };

        """#

    /// Finding the element at a point and answering it, for the picker and for a point alone.
    private static let pickingJS = #"""
        const cancelled = { status: 'cancelled', continuePicking: false };
        const viewScale = () => window.visualViewport?.scale || 1;
        const viewLeft = () => window.visualViewport?.offsetLeft || 0;
        const viewTop = () => window.visualViewport?.offsetTop || 0;

        // The deepest element at a point, through open shadow roots and the frames that can be read. A small icon counts
        // as one thing, not its paths, and a frame with nothing at the point as the frame.
        const hit = (x, y, host) => {
          let scope = document;
          let found = null;
          while (scope) {
            const el = scope.elementsFromPoint(x, y).find((node) => node !== host && node.getRootNode() === scope);
            const isBare = el && (el === scope.documentElement || (el === scope.body && !el.hasChildNodes()));
            if (!el || (scope !== document && isBare)) break;
            found = el;
            scope = el.shadowRoot || documentIn(el);
            if (scope && !el.shadowRoot) {
              const space = frameSpace(el);
              [x, y] = [(x - space.left) / space.scaleX, (y - space.top) / space.scaleY];
            }
          }
          let icon = found;
          while (icon?.ownerSVGElement) icon = icon.ownerSVGElement;
          if (icon && icon !== found) {
            const { width, height } = icon.getBoundingClientRect();
            if (width <= 64 && height <= 64) return icon;
          }
          return found;
        };

        // Whether `root`, with its open shadow roots and the frames that can be read, shows a secret someone put there.
        const showsSecret = (root) => {
          if (root.defaultView?.__ohmVaultDocumentFilled === true) return true;
          for (const node of root.querySelectorAll('*')) {
            const isMarked = node.matches('[data-ohm-vault-filled], [data-ohm-sensitive]');
            const isField = /^(input|textarea|select)$/i.test(node.tagName) && node.type !== 'hidden';
            if ((isMarked || (isField && node.value)) && isSensitiveNode(node)) return true;
            if (node.shadowRoot && showsSecret(node.shadowRoot)) return true;
            const inner = documentIn(node);
            if (inner && showsSecret(inner)) return true;
          }
          return false;
        };

        // The part of the view that shows `el`, unless a password or another secret is on the page with it.
        const cropOf = (el, inspection) => {
          if (inspection.isPasswordOrVaultMasked || inspection.isSensitive) return null;
          if (showsSecret(document)) return null;
          const words = el.innerText || el.textContent || '';
          if (redactText(words) !== words || /(?:password|passwd|pwd|secret|token|api[_-]?key|access[_-]?key)\s*[:=]\s*\S+/i.test(words)) return null;
          const rect = viewRect(el);
          const scale = viewScale();
          const width = (window.visualViewport?.width || innerWidth) * scale;
          const height = (window.visualViewport?.height || innerHeight) * scale;
          let left = Math.max(0, (rect.left - 8 - viewLeft()) * scale);
          let top = Math.max(0, (rect.top - 8 - viewTop()) * scale);
          let right = Math.min(width, (rect.right + 8 - viewLeft()) * scale);
          let bottom = Math.min(height, (rect.bottom + 8 - viewTop()) * scale);
          // What a frame has scrolled away isn't there to picture, only the page around it.
          for (let frame = frameOf(el); frame; frame = frameOf(frame)) {
            const shown = viewRect(frame);
            left = Math.max(left, (shown.left - viewLeft()) * scale);
            top = Math.max(top, (shown.top - viewTop()) * scale);
            right = Math.min(right, (shown.right - viewLeft()) * scale);
            bottom = Math.min(bottom, (shown.bottom - viewTop()) * scale);
          }
          if (right - left < 4 || bottom - top < 4) return null;
          return { x: left, y: top, width: right - left, height: bottom - top };
        };

        const picked = (el, continuePicking, status = 'picked') => {
          const inspection = inspectElement(el);
          return { status, continuePicking, crop: cropOf(el, inspection), path: pathTo(el), inspection };
        };

        """#

    /// The picker. A clear shield takes the pointer, so what frames hold and disabled controls can be picked, the page sees no
    /// hover or click, and the wheel is handed to what lies under it.
    private static let pickerJS = #"""
        if (globalThis[KEY]) return globalThis[KEY].next();

        const still = matchMedia('(prefers-reduced-motion: reduce)').matches;
        const { host, root, box, make, style, mount, frameBox } = makeOverlay('ohm-dev-picker-host');
        const shield = make({ position: 'fixed', inset: '0', 'pointer-events': 'auto', cursor: 'crosshair' });
        const pill = make({
          position: 'fixed', left: '0', top: '0', display: 'flex', gap: '6px', 'box-sizing': 'border-box',
          'max-width': 'calc(100vw - 12px)', padding: '3px 7px', 'pointer-events': 'none', opacity: '0',
          font: '500 11px/14px -apple-system, "SF Pro Text", system-ui, sans-serif', 'white-space': 'nowrap',
          color: 'rgba(255, 255, 255, 0.95)', background: 'rgba(28, 27, 26, 0.82)',
          border: '0.5px solid rgba(255, 255, 255, 0.16)', 'border-radius': '6px',
          'box-shadow': '0 1px 4px rgba(0, 0, 0, 0.18)', '-webkit-backdrop-filter': 'blur(12px) saturate(1.6)',
          'backdrop-filter': 'blur(12px) saturate(1.6)'
        });
        const name = make({ overflow: 'hidden', 'text-overflow': 'ellipsis' });
        const size = make({ flex: 'none', opacity: '0.6', 'font-variant-numeric': 'tabular-nums' });
        pill.append(name, size);
        root.prepend(shield);
        root.append(pill);

        const listening = new AbortController();
        const answers = [];
        let waiting = null;
        let turn = Promise.resolve();
        let isOver = false;
        // The outline stays away between a Shift-click and the wait for the next one, while it is pictured.
        let isHeld = false;
        let abandoned = 0;
        let current = null;
        let lastHit = null;
        let trail = [];
        let point = null;
        let frame = 0;
        let glides = false;
        let isShown = false;
        // The elements picked with Shift so far, each under a thin outline with its number.
        let badges = [];
        let marks = 0;

        const label = (el) => {
          const tag = el.tagName.toLowerCase();
          if (isWithinSensitive(el)) return `<${tag}>`;
          const first = (el.getAttribute('class') || '').split(/\s+/).find((word) => word && word.length < 40);
          return redactText(`<${tag}${first ? '.' + first : ''}${el.id ? '#' + el.id : ''}>`);
        };

        const hide = () => {
          isShown = false;
          current = lastHit = null;
          trail = [];
          style(box, { opacity: '0' });
          style(pill, { opacity: '0' });
        };

        const place = () => {
          if (!current) return;
          if (!isHere(current)) return hide();
          const rect = viewRect(current);
          const motion = glides && isShown && !still
            ? 'transform 60ms ease-out, width 60ms ease-out, height 60ms ease-out' : 'none';
          glides = false;
          style(box, { transition: motion, opacity: '1', background: 'rgba(0, 122, 255, 0.06)' });
          frameBox(current);
          size.textContent = `${Math.round(rect.width)} × ${Math.round(rect.height)}`;
          const { offsetWidth: width, offsetHeight: height } = pill;
          const left = Math.max(6, Math.min(rect.left - 1, innerWidth - width - 6));
          let top = rect.top - height - 7;
          if (top < 6) top = rect.bottom + 7;
          if (top + height > innerHeight - 6) top = Math.max(6, Math.min(rect.top + 6, innerHeight - height - 6));
          style(pill, { transition: motion, opacity: '1', transform: `translate(${left}px, ${top}px)` });
          isShown = true;
        };

        const layBadges = () => {
          for (const [index, { el, ring, number }] of badges.entries()) {
            const rect = isHere(el) && !isHeld ? viewRect(el) : null;
            const isSeen = rect && rect.width + rect.height > 0;
            style(ring, { display: isSeen ? 'block' : 'none' });
            if (!isSeen) continue;
            style(ring, {
              transform: `translate(${rect.left}px, ${rect.top}px)`, width: `${rect.width}px`, height: `${rect.height}px`
            });
            number.textContent = String(index + 1);
          }
        };

        const badge = (el) => {
          const ring = make({
            position: 'fixed', left: '0', top: '0', display: 'none', 'box-sizing': 'border-box',
            'pointer-events': 'none', border: '1px solid rgba(0, 122, 255, 0.7)', 'border-radius': '3px'
          });
          const number = make({
            position: 'absolute', left: '-1px', top: '-1px', 'box-sizing': 'border-box', 'min-width': '15px',
            padding: '0 4px', font: '600 10px/14px -apple-system, "SF Pro Text", system-ui, sans-serif',
            'font-variant-numeric': 'tabular-nums', 'text-align': 'center', color: 'white',
            background: 'rgb(0, 122, 255)', 'border-radius': '3px 0 3px 0'
          });
          ring.append(number);
          root.insertBefore(ring, box);
          marks += 1;
          badges.push({ el, ring, number, mark: marks });
          return marks;
        };

        const select = (el) => {
          current = el;
          name.textContent = label(el);
          glides = true;
          place();
        };

        const aim = () => {
          if (!point) return;
          if (!host.isConnected) mount();
          const el = hit(point[0], point[1], host);
          if (!el || el === lastHit) return;
          lastHit = el;
          trail = [];
          select(el);
        };

        const update = () => {
          cancelAnimationFrame(frame);
          frame = 0;
          if (isOver || isHeld) return;
          aim();
          place();
          layBadges();
        };
        const schedule = () => { frame = frame || requestAnimationFrame(update); };

        // Waits until the page has drawn without the outline, so a picture taken next doesn't show it.
        const drawn = () => new Promise((resolve) => {
          requestAnimationFrame(() => requestAnimationFrame(resolve));
          setTimeout(resolve, 80);
        });
        const pause = (milliseconds) => new Promise((resolve) => setTimeout(resolve, milliseconds));

        // The picker is found again until its last answer is taken, or nobody asks for it.
        const release = () => { if (globalThis[KEY] === controller) delete globalThis[KEY]; };
        const answer = (result) => {
          abandoned = setTimeout(isOver ? release : cancel, 10000);
          if (!waiting) return answers.push(result);
          const resolve = waiting;
          waiting = null;
          if (!result.continuePicking) release();
          resolve(result);
        };

        const end = (result) => {
          if (isOver) return;
          isOver = true;
          clearTimeout(abandoned);
          cancelAnimationFrame(frame);
          listening.abort();
          host.remove();
          turn = turn.then(result === cancelled ? undefined : drawn).then(() => answer(result));
        };
        const cancel = () => end(cancelled);

        const flash = async () => {
          style(box, { transition: 'none', background: 'rgba(0, 122, 255, 0.28)' });
          await pause(90);
          if (isOver) return;
          isHeld = true;
          if (!still) {
            style(box, { transition: 'opacity 100ms ease-out' });
            style(pill, { transition: 'opacity 100ms ease-out' });
          }
          hide();
          layBadges();
          if (!still) await pause(100);
          await drawn();
        };

        const takeBack = (taken) => {
          taken.ring.remove();
          badges = badges.filter((other) => other !== taken);
          layBadges();
          if (isHeld) hide();
          turn = turn.then(() => answer({ status: 'takenBack', continuePicking: true, mark: taken.mark }));
        };

        // What is picked while the last element is pictured leaves the badges away, as `next` shows them again.
        const pick = (keeps, status) => {
          const wasHeld = isHeld;
          isHeld = false;
          aim();
          place();
          isHeld = wasHeld;
          if (!current) return;
          const taken = keeps && badges.find((other) => other.el === current);
          if (taken) return takeBack(taken);
          const result = picked(current, keeps, status);
          if (!keeps) return end(result);
          result.mark = badge(current);
          const flashed = flash();
          turn = turn.then(() => flashed).then(() => answer(result));
        };

        const parentOf = (el) => el.parentElement || el.getRootNode().host || frameOf(el);
        const keys = {
          Escape: () => cancel(),
          Enter: (event) => pick(event.shiftKey),
          ArrowUp: () => {
            const parent = current && parentOf(current);
            if (!parent || parent === document.documentElement) return;
            trail.push(current);
            select(parent);
          },
          ArrowDown: () => {
            const child = trail.pop() || current?.firstElementChild || current?.shadowRoot?.firstElementChild ||
              documentIn(current)?.body;
            if (child) select(child);
          }
        };
        keys['['] = keys.ArrowUp;
        keys[']'] = keys.ArrowDown;

        const scroll = (event) => {
          const unit = event.deltaMode === 1 ? 16 : event.deltaMode === 2 ? innerHeight : 1;
          const [left, top] = [event.deltaX * unit, event.deltaY * unit];
          let el = hit(event.clientX, event.clientY, host);
          el = documentIn(el)?.documentElement || el;
          while (el && el !== document.body && el !== document.documentElement) {
            const { overflowX, overflowY } = getComputedStyle(el);
            const [wasLeft, wasTop] = [el.scrollLeft, el.scrollTop];
            // A frame's own document scrolls unless it says otherwise.
            const scrolls = el === el.ownerDocument.documentElement ? /auto|scroll|visible/ : /auto|scroll/;
            if (scrolls.test(Math.abs(top) >= Math.abs(left) ? overflowY : overflowX)) {
              el.scrollBy({ left, top, behavior: 'instant' });
              if (el.scrollLeft !== wasLeft || el.scrollTop !== wasTop) return;
            }
            el = parentOf(el);
          }
          window.scrollBy({ left, top, behavior: 'instant' });
        };

        const listen = (types, handle) => {
          // The page can send any event itself, and such a one is the page's alone.
          const take = (event) => { if (event.isTrusted || TAKES_SCRIPTED) handle(event); };
          for (const type of types) {
            window.addEventListener(type, take, { capture: true, passive: false, signal: listening.signal });
          }
        };
        const track = (event) => {
          if (event.clientX === undefined) return;
          point = [event.clientX, event.clientY];
        };
        // Canceling `pointerdown` would let the press take the focus, so only what follows it is canceled.
        listen(['pointerdown', 'pointerover', 'pointerout', 'mouseover', 'mouseout'],
          (event) => event.stopImmediatePropagation());
        listen(['mousedown', 'mouseup', 'pointerup', 'mousemove', 'dblclick', 'auxclick', 'dragstart', 'selectstart'],
          (event) => {
            event.preventDefault();
            event.stopImmediatePropagation();
          });
        listen(['pointermove'], (event) => {
          event.stopImmediatePropagation();
          track(event);
          schedule();
        });
        listen(['click'], (event) => {
          event.preventDefault();
          event.stopImmediatePropagation();
          track(event);
          pick(event.shiftKey);
        });
        listen(['contextmenu'], (event) => {
          event.preventDefault();
          event.stopImmediatePropagation();
          cancel();
        });
        listen(['wheel'], (event) => {
          if (event.ctrlKey) return;
          event.preventDefault();
          event.stopImmediatePropagation();
          track(event);
          scroll(event);
          schedule();
        });
        listen(['keydown', 'keyup'], (event) => {
          const copies = event.metaKey && !event.ctrlKey && !event.altKey && !event.shiftKey &&
            event.key.toLowerCase() === 'c';
          if (copies) {
            event.preventDefault();
            event.stopImmediatePropagation();
            if (event.type === 'keydown' && !event.repeat) pick(false, 'copied');
            return;
          }
          if (event.metaKey || event.ctrlKey || event.altKey || !Object.hasOwn(keys, event.key)) return;
          event.preventDefault();
          event.stopImmediatePropagation();
          if (event.type !== 'keydown') return;
          update();
          keys[event.key](event);
        });
        listen(['scroll', 'resize'], schedule);
        listen(['blur'], (event) => {
          if (event.target === window) setTimeout(() => { if (!document.hasFocus()) cancel(); });
        });
        listen(['pagehide'], cancel);
        listen(['visibilitychange'], () => { if (document.visibilityState === 'hidden') cancel(); });

        const controller = {
          cancel,
          next: () => new Promise((resolve) => {
            clearTimeout(abandoned);
            if (answers.length) {
              const result = answers.shift();
              if (!result.continuePicking) release();
              return resolve(result);
            }
            waiting?.(cancelled);
            waiting = resolve;
            isHeld = false;
            schedule();
          })
        };
        Object.defineProperty(globalThis, KEY, { value: controller, configurable: true, enumerable: false });
        mount();
        return controller.next();
        """#

    /// Loopback / opted-in WebKit dev telemetry script.
    /// Captures console.*, window.onerror, unhandledrejection, fetch/XMLHttpRequest (with real HTTP method,
    /// status, duration, failure, isSameOrigin), and passive LCP/CLS Web Vitals.
    /// Exposes a clean `teardown()` via `Symbol.for('ohm.devTelemetryController')`.
    public static func devTelemetryScript(
        handlerName: String = loopbackHandlerName, maxBytes: Int = maxTelemetryBytes, requireLoopback: Bool = true
    ) -> String {
        let handlerLiteral = ProbeScript.encodeJSONString(handlerName)
        return """
            (() => {
              const CTRL_KEY = Symbol.for('ohm.devTelemetryController');
              if (globalThis[CTRL_KEY]) return false;
              if (\(requireLoopback ? "true" : "false")) {
                const h = (location.hostname || '').toLowerCase().replace(/^\\[|\\]$/g, '');
                const okProto = location.protocol === 'http:' || location.protocol === 'https:';
                const okHost = h === 'localhost' || h.endsWith('.localhost') || h === '::1' || /^127\\.\\d{1,3}\\.\\d{1,3}\\.\\d{1,3}$/.test(h);
                if (!okProto || !okHost) return false;
              }
              const MAX_BYTES = \(maxBytes);
              const HANDLER = \(handlerLiteral);

              const encoder = typeof TextEncoder !== 'undefined' ? new TextEncoder() : null;
              const clamp = (value) => {
                let s = typeof value === 'string' ? value : String(value ?? '');
                if (!s) return '';
                if (encoder && encoder.encode(s).length > MAX_BYTES) {
                  let lo = 0, hi = Math.min(s.length, MAX_BYTES);
                  while (lo < hi) {
                    const mid = (lo + hi + 1) >> 1;
                    if (encoder.encode(s.slice(0, mid)).length <= MAX_BYTES) lo = mid;
                    else hi = mid - 1;
                  }
                  s = s.slice(0, lo);
                } else if (s.length > MAX_BYTES) {
                  s = s.slice(0, MAX_BYTES);
                }
                return s;
              };

              const SENSITIVE_PARAMS = /([?&#;]\(secretParameters)=)[^&#;\\s"']*/gi;
              const scrub = (raw) => {
                if (raw === null || raw === undefined) return '';
                let s = String(raw);
                s = s.replace(/-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\\s\\S]*?(?:-----END [A-Z0-9 ]*PRIVATE KEY-----|$)/g, '[REDACTED]');
                s = s.replace(/\\b(?:gh[pousr]|github_pat)_[A-Za-z0-9_]{20,}/g, '[REDACTED]');
                s = s.replace(/\\bsk-(?:ant-|proj-)?(?=[A-Za-z0-9_-]*[0-9])[A-Za-z0-9_-]{20,}/g, '[REDACTED]');
                s = s.replace(/\\bAIza[0-9A-Za-z_-]{30,}/g, '[REDACTED]');
                s = s.replace(/\\bxox[abposr]-[A-Za-z0-9-]{10,}/g, '[REDACTED]');
                s = s.replace(/\\b(?:AKIA|ASIA)[0-9A-Z]{16}\\b/g, '[REDACTED]');
                s = s.replace(/\\b(Bearer|Basic)\\s+[A-Za-z0-9._~+\\/=-]{16,}/gi, '$1 [REDACTED]');
                s = s.replace(/\\b(Authorization|Cookie|Set-Cookie|X-API-Key)\\s*[:=]\\s*[^\\r\\n,;]+/gi, '$1: [REDACTED]');
                s = s.replace(SENSITIVE_PARAMS, '$1[REDACTED]');
                try {
                  const pwInputs = document.querySelectorAll('input[type="password"], [data-ohm-vault-filled]');
                  for (const node of pwInputs) {
                    const v = node.value;
                    if (typeof v === 'string' && v.length >= 4) {
                      const variants = new Set([v]);
                      try {
                        const enc = encodeURIComponent(v);
                        variants.add(enc);
                        variants.add(enc.replace(/%20/g, '+'));
                      } catch (_) {}
                      try { variants.add(encodeURI(v)); } catch (_) {}
                      try {
                        if (typeof URLSearchParams === 'function') {
                          variants.add(new URLSearchParams([['k', v]]).toString().slice(2));
                        }
                      } catch (_) {}
                      if (v.includes(' ')) variants.add(v.replace(/ /g, '+'));
                      for (const variant of variants) {
                        if (variant && variant.length >= 4 && s.includes(variant)) {
                          s = s.split(variant).join('[REDACTED]');
                        }
                      }
                    }
                  }
                } catch (_) {}
                s = s.replace(/(\\b[a-z][a-z0-9+.-]*:\\/\\/)[^\\s"<>\\/?#]+@/gi, '$1');
                return clamp(s);
              };

              const isHydration = (text) => {
                const l = String(text || '').toLowerCase();
                return l.includes('hydration failed') ||
                  l.includes('hydration completed but contains mismatches') ||
                  l.includes('hydration node mismatch') ||
                  l.includes('hydration_mismatch') ||
                  l.includes('hydration mismatch') ||
                  l.includes('text content does not match') ||
                  l.includes("didn't match") ||
                  l.includes('did not match') ||
                  l.includes('minified react error #418') ||
                  l.includes('minified react error #419') ||
                  l.includes('minified react error #422') ||
                  l.includes('minified react error #423') ||
                  l.includes('minified react error #425');
              };

              // Scrub before resolving so percent-encoding cannot hide literal vault secrets,
              // then resolve against document.baseURI and scrub again for inherited query params.
              const requestAddress = (raw) => {
                const pre = scrub(raw);
                try {
                  const base = (typeof document !== 'undefined' && document.baseURI) || location.href;
                  const url = new URL(pre, base);
                  url.username = '';
                  url.password = '';
                  return { url: scrub(url.href), isSameOrigin: url.origin === location.origin };
                } catch (_) {
                  return { url: pre, isSameOrigin: false };
                }
              };

              const formatArg = (arg) => {
                if (typeof arg === 'string') return arg;
                if (arg instanceof Error) return arg.message || String(arg);
                try { return JSON.stringify(arg); } catch (_) { return String(arg); }
              };

              const post = (payload) => {
                try {
                  globalThis.webkit?.messageHandlers?.[HANDLER]?.postMessage(payload);
                } catch (_) {}
              };

              const parseFirstFrame = (stack) => {
                if (typeof stack !== 'string') return { source: null, line: 0 };
                const lines = stack.split(/\\r?\\n/);
                for (const line of lines) {
                  const t = line.trim();
                  if (!t || t === 'Error') continue;
                  let m = /\\(?([^\\s()]+):(\\d+):(\\d+)\\)?$/.exec(t);
                  // WebKit writes the function's name and an @ before the address.
                  if (m) return { source: scrub(m[1].replace(/^[^\\/@]*@/, '')), line: parseInt(m[2], 10) || 0 };
                }
                return { source: null, line: 0 };
              };

              // Patch console methods (saved for exact teardown).
              const origConsole = {};
              const levels = ['error', 'warn', 'log', 'info', 'debug'];
              for (const lvl of levels) {
                origConsole[lvl] = console[lvl];
                const mapped = lvl === 'warn' ? 'warning' : lvl;
                console[lvl] = function ohmConsoleHook(...args) {
                  try {
                    const text = scrub(args.map(formatArg).join(' '));
                    const errArg = args.find((a) => a instanceof Error);
                    const stack = errArg && typeof errArg.stack === 'string' ? scrub(errArg.stack) : null;
                    const frame = errArg ? parseFirstFrame(errArg.stack) : { source: null, line: 0 };
                    post({
                      kind: 'console',
                      level: mapped,
                      text,
                      source: frame.source,
                      line: frame.line,
                      stack,
                      isHydrationError: isHydration(text)
                    });
                  } catch (_) {}
                  return origConsole[lvl].apply(this, args);
                };
              }

              // Named error listeners (cleanly removed on teardown).
              const onError = (event) => {
                const text = scrub(String(event.message || 'Error'));
                const stack = event.error && typeof event.error.stack === 'string' ? scrub(event.error.stack) : null;
                post({
                  kind: 'console',
                  level: 'error',
                  text,
                  source: event.filename ? scrub(event.filename) : null,
                  line: event.lineno || 0,
                  stack,
                  isHydrationError: isHydration(text)
                });
              };
              const onRejection = (event) => {
                const rawMsg = event.reason?.message ?? event.reason;
                const text = scrub('Uncaught (in promise) ' + String(rawMsg));
                const stack = event.reason && typeof event.reason.stack === 'string' ? scrub(event.reason.stack) : null;
                post({
                  kind: 'console',
                  level: 'error',
                  text,
                  source: null,
                  line: 0,
                  stack,
                  isHydrationError: isHydration(text)
                });
              };
              addEventListener('error', onError);
              addEventListener('unhandledrejection', onRejection);

              // Wrap fetch (never reads bodies or headers).
              const origFetch = typeof globalThis.fetch === 'function' ? globalThis.fetch : null;
              if (origFetch) {
                globalThis.fetch = function ohmFetchHook(input, init) {
                  const rawURL = typeof input === 'string' ? input : (input && typeof input.url === 'string' ? input.url : String(input));
                  const method = String((init && init.method) || (input && typeof input.method === 'string' ? input.method : 'GET')).toUpperCase();
                  const startWall = Date.now();
                  const startPerf = performance.now();
                  const address = requestAddress(rawURL);
                  return origFetch.apply(this, arguments).then((response) => {
                    post({
                      kind: 'network',
                      method,
                      ...address,
                      type: 'fetch',
                      status: response ? response.status : 0,
                      duration: Math.max(0, performance.now() - startPerf),
                      bytes: 0,
                      start: startWall,
                      failure: null
                    });
                    return response;
                  }, (err) => {
                    post({
                      kind: 'network',
                      method,
                      ...address,
                      type: 'fetch',
                      status: 0,
                      duration: Math.max(0, performance.now() - startPerf),
                      bytes: 0,
                      start: startWall,
                      failure: scrub(err?.message || String(err || 'Network error'))
                    });
                    throw err;
                  });
                };
              }

              // Wrap XMLHttpRequest via WeakMap (zero custom properties on XHR instances).
              const origXHROpen = typeof XMLHttpRequest !== 'undefined' ? XMLHttpRequest.prototype.open : null;
              const origXHRSend = typeof XMLHttpRequest !== 'undefined' ? XMLHttpRequest.prototype.send : null;
              const xhrMeta = new WeakMap();
              if (origXHROpen && origXHRSend) {
                XMLHttpRequest.prototype.open = function ohmXHROpen(method, url) {
                  try {
                    const rawURL = String(url ?? '');
                    xhrMeta.set(this, {
                      method: String(method || 'GET').toUpperCase(),
                      ...requestAddress(rawURL),
                      startWall: 0,
                      startPerf: 0
                    });
                  } catch (_) {}
                  return origXHROpen.apply(this, arguments);
                };
                XMLHttpRequest.prototype.send = function ohmXHRSend() {
                  const meta = xhrMeta.get(this);
                  if (meta) {
                    meta.startWall = Date.now();
                    meta.startPerf = performance.now();
                    let failedText = null;
                    const onErr = () => { failedText = 'Network error'; };
                    const onAbort = () => { failedText = 'Aborted'; };
                    const onTimeout = () => { failedText = 'Timeout'; };
                    const onLoadEnd = () => {
                      this.removeEventListener('error', onErr);
                      this.removeEventListener('abort', onAbort);
                      this.removeEventListener('timeout', onTimeout);
                      this.removeEventListener('loadend', onLoadEnd);
                      post({
                        kind: 'network',
                        method: meta.method,
                        url: meta.url,
                        type: 'xmlhttprequest',
                        status: this.status || 0,
                        duration: Math.max(0, performance.now() - meta.startPerf),
                        bytes: 0,
                        start: meta.startWall,
                        failure: failedText,
                        isSameOrigin: meta.isSameOrigin
                      });
                    };
                    this.addEventListener('error', onErr);
                    this.addEventListener('abort', onAbort);
                    this.addEventListener('timeout', onTimeout);
                    this.addEventListener('loadend', onLoadEnd);
                  }
                  return origXHRSend.apply(this, arguments);
                };
              }

              // Passive Web Vitals (LCP & CLS).
              const observers = [];
              let clsValue = 0;
              if (typeof PerformanceObserver === 'function') {
                try {
                  const lcpObs = new PerformanceObserver((list) => {
                    const entries = list.getEntries();
                    const last = entries[entries.length - 1];
                    if (last && typeof last.startTime === 'number') {
                      post({ kind: 'vital', vitalName: 'LCP', vitalValue: Math.round(last.startTime * 100) / 100 });
                    }
                  });
                  lcpObs.observe({ type: 'largest-contentful-paint', buffered: true });
                  observers.push(lcpObs);
                } catch (_) {}
                try {
                  const clsObs = new PerformanceObserver((list) => {
                    for (const entry of list.getEntries()) {
                      if (!entry.hadRecentInput && typeof entry.value === 'number') {
                        clsValue += entry.value;
                        post({ kind: 'vital', vitalName: 'CLS', vitalValue: Math.round(clsValue * 10000) / 10000 });
                      }
                    }
                  });
                  clsObs.observe({ type: 'layout-shift', buffered: true });
                  observers.push(clsObs);
                } catch (_) {}
              }

              const teardown = () => {
                for (const lvl of levels) {
                  if (origConsole[lvl]) console[lvl] = origConsole[lvl];
                }
                removeEventListener('error', onError);
                removeEventListener('unhandledrejection', onRejection);
                if (origFetch) globalThis.fetch = origFetch;
                if (origXHROpen) XMLHttpRequest.prototype.open = origXHROpen;
                if (origXHRSend) XMLHttpRequest.prototype.send = origXHRSend;
                for (const obs of observers) {
                  try { obs.disconnect(); } catch (_) {}
                }
                observers.length = 0;
                delete globalThis[CTRL_KEY];
                return true;
              };

              Object.defineProperty(globalThis, CTRL_KEY, {
                value: { teardown },
                configurable: true,
                enumerable: false,
                writable: false
              });
              return true;
            })()
            """
    }

    public static func devTelemetryTeardownScript() -> String {
        """
        (() => {
          const CTRL_KEY = Symbol.for('ohm.devTelemetryController');
          const ctrl = globalThis[CTRL_KEY];
          if (ctrl && typeof ctrl.teardown === 'function') return Boolean(ctrl.teardown());
          return false;
        })()
        """
    }
}
