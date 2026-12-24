import CryptoKit
import Foundation

// MARK: - Types

/// A frontmatter field Ohm does not model, kept with its raw YAML value so edits never drop it.
public struct MemoryNoteField: Sendable, Equatable, Hashable, Codable {
    public let key: String
    public let rawValue: String

    /// A field whose value is rendered as a YAML scalar.
    public static func scalar(_ key: String, _ value: String) -> MemoryNoteField {
        MemoryNoteField(key: key, rawValue: MemoryNoteFile.yamlScalar(value))
    }

    /// A field whose value is rendered as a YAML flow list.
    public static func list(_ key: String, _ values: [String]) -> MemoryNoteField {
        MemoryNoteField(key: key, rawValue: MemoryNoteFile.yamlList(values))
    }
}

// MARK: - Path

/// Where a v2 note lives and who may see it. Ownership comes only from the vault-relative path, never from
/// frontmatter, so editing a file cannot move it into another Space.
public struct MemoryNotePath: Sendable, Hashable {
    public enum Area: Sendable, Hashable {
        case global
        case space
        case site(domain: String)
        case project(slug: String)
        case routine(id: String)
        case episodic(month: String)
        case rules
        case pack(id: String)
    }

    /// Top-level directories that hold v2 notes; only an explicit refresh walks them.
    static let roots = ["global", "spaces", "sites", "projects", "routines", "episodic", "rules", "packs"]

    public let relativePath: String
    public let owner: MemoryOwner
    public let area: Area
    public let fileStem: String

    public init?(relativePath: String) {
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.allSatisfy(Self.isSafeSegment), let file = parts.last, file.hasSuffix(".md"), file.count > 3 else {
            return nil
        }
        var owner = MemoryOwner.shared
        var rest = parts[...]
        if rest.first == "spaces" {
            guard rest.count >= 3 else { return nil }
            owner = .space(rest[rest.startIndex + 1])
            rest = rest.dropFirst(2)
        }
        let dirs = Array(rest.dropLast())
        let head = dirs.first ?? ""
        let area: Area
        if dirs.isEmpty, owner != .shared {
            area = .space
        } else if dirs == ["global"], owner == .shared {
            area = .global
        } else if dirs.count == 2, head == "sites" {
            area = .site(domain: dirs[1])
        } else if dirs.count == 2, head == "projects" {
            area = .project(slug: dirs[1])
        } else if dirs.count == 3, head == "routines", dirs[2] == "notes" {
            area = .routine(id: dirs[1])
        } else if dirs.count == 2, head == "episodic", Self.isMonthSegment(dirs[1]) {
            area = .episodic(month: dirs[1])
        } else if dirs == ["rules"] {
            area = .rules
        } else if dirs.count == 3, head == "packs", dirs[2] == "notes" {
            area = .pack(id: dirs[1])
        } else {
            return nil
        }
        self.relativePath = parts.joined(separator: "/")
        self.owner = owner
        self.area = area
        self.fileStem = String(file.dropLast(3))
    }

    /// Builds the canonical path for a note, or `nil` when a component is not a safe path segment.
    public static func make(owner: MemoryOwner, area: Area, fileStem: String) -> MemoryNotePath? {
        let prefix = owner.spaceID.map { ["spaces", $0] } ?? []
        let middle: [String]
        switch area {
        case .global: middle = owner == .shared ? ["global"] : []
        case .space: middle = []
        case .site(let domain): middle = ["sites", domain]
        case .project(let slug): middle = ["projects", slug]
        case .routine(let id): middle = ["routines", id, "notes"]
        case .episodic(let month): middle = ["episodic", month]
        case .rules: middle = ["rules"]
        case .pack(let id): middle = ["packs", id, "notes"]
        }
        return MemoryNotePath(relativePath: (prefix + middle + ["\(fileStem).md"]).joined(separator: "/"))
    }

    /// Legacy v1 surfaces (unscoped search, `listFiles`) never see v2 notes, so Space-owned text cannot leak there.
    static func isV2Layout(_ normalizedSegments: [String]) -> Bool {
        guard let first = normalizedSegments.first else { return false }
        if ["global", "spaces", "projects", "rules", "packs", "archive"].contains(first) { return true }
        return ["sites", "episodic"].contains(first) && normalizedSegments.count >= 3
    }

    static func isSafeSegment(_ segment: String) -> Bool {
        guard !segment.isEmpty, segment.count <= 128, segment.first != ".", segment.first != "-" else { return false }
        return segment.unicodeScalars.allSatisfy {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0))
        }
    }

    private static func isMonthSegment(_ segment: String) -> Bool {
        let bytes = Array(segment.utf8)
        guard bytes.count == 7, bytes[4] == 0x2D else { return false }
        for (index, byte) in bytes.enumerated() where index != 4 {
            if byte < 0x30 || byte > 0x39 { return false }
        }
        return true
    }

    /// Lowercased path-safe slug, or `nil` when nothing usable remains.
    static func slug(_ raw: String) -> String? {
        var result = ""
        result.reserveCapacity(min(raw.utf8.count, 96))
        var lastWasDash = false
        for scalar in raw.lowercased().unicodeScalars {
            let safe =
                scalar.isASCII && CharacterSet.alphanumerics.contains(scalar) || scalar == "." || scalar == "_"
            if safe {
                result.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !lastWasDash {
                result.append("-")
                lastWasDash = true
            }
        }
        let trimmed = String(result.trimmingCharacters(in: CharacterSet(charactersIn: ".-_")).prefix(96))
        return isSafeSegment(trimmed) ? trimmed : nil
    }

    public var defaultScope: MemoryBlockMetadata.Scope {
        switch area {
        case .global: .global
        case .space: .space(id: owner.spaceID ?? "")
        case .site(let domain): .site(origin: nil, host: domain)
        case .project(let slug): .project(slug: slug, path: nil)
        case .routine(let id): .routine(id: id)
        case .pack(let id): .pack(id: id)
        case .episodic, .rules: owner.spaceID.map { .space(id: $0) } ?? .global
        }
    }

    public var defaultKind: MemoryBlockMetadata.Kind {
        switch area {
        case .global: .preference
        case .space, .routine, .pack: .note
        case .site: .playbook
        case .project: .convention
        case .episodic: .episode
        case .rules: .rule
        }
    }
}

// MARK: - Note file

/// A v2 single-block Markdown note: YAML frontmatter plus a Markdown body.
public struct MemoryNoteFile: Sendable, Equatable {
    private struct Frontmatter {
        var fields: [MemoryNoteField] = []
        /// Byte offset just after the closing line.
        var bodyStart = 0
    }

    static let knownKeys: Set<String> = [
        "id", "kind", "scope", "confidence", "source", "source_ref", "pin", "ttl", "ttl_days", "tags",
        "updated_at", "hit_count", "muted",
    ]

    public let path: MemoryNotePath
    public let data: Data
    public let metadata: MemoryBlockMetadata
    public let body: String
    public let extraFields: [MemoryNoteField]
    /// Why the note can't be published (for example a `scope.space` that contradicts its folder), if any.
    public let invalidReason: String?

    // MARK: - Parsing

    /// Whether `id` can name a note: letters and digits, with `_` and `-` after the first.
    static func isValidBlockID(_ id: String) -> Bool {
        id.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9_-]*/.matchingSemantics(.unicodeScalar)) != nil
    }

    public init(path: MemoryNotePath, data: Data, fallbackDate: Date = Date(timeIntervalSince1970: 0)) {
        self.path = path
        self.data = data
        let frontmatter = Self.parseFrontmatter(data)
        let fields = Dictionary(
            frontmatter.fields.map { ($0.key, $0.rawValue) }, uniquingKeysWith: { first, _ in first })
        extraFields = frontmatter.fields
            .filter { !Self.knownKeys.contains($0.key) }
            .map { MemoryNoteField(key: $0.key, rawValue: $0.rawValue.trimmingCharacters(in: .whitespaces)) }

        body = String(decoding: data.dropFirst(frontmatter.bodyStart), as: UTF8.self)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var invalid: String?
        let (parsedScope, spaceAssertion) = Self.parseScope(fields["scope"])
        let scope = parsedScope ?? path.defaultScope
        if let spaceAssertion, spaceAssertion != path.owner.spaceID {
            invalid = "scope names Space \(spaceAssertion) but the note lives in \(path.owner)"
        }
        if case .space(let id) = scope, id != path.owner.spaceID {
            invalid = "scope names Space \(id) but the note lives in \(path.owner)"
        }
        let rawID = Self.scalar(fields["id"]) ?? path.fileStem
        let id =
            Self.isValidBlockID(rawID)
            ? rawID
            : (MemoryNotePath.slug(rawID).flatMap {
                Self.isValidBlockID($0) ? $0 : nil
            } ?? "note-\(MemoryVault.sha256Hex(Data(path.relativePath.utf8)).prefix(12))")
        let ttl = Self.scalar(fields["ttl"] ?? fields["ttl_days"]).flatMap {
            Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "dD")))
        }
        let source = Self.scalar(fields["source"]).flatMap { raw in
            MemoryBlockMetadata.Source(rawValue: raw)
                ?? (["agentconfirmed", "agent_confirmed"].contains(raw.lowercased()) ? .agentConfirmed : nil)
        }
        metadata = MemoryBlockMetadata(
            id: id,
            kind: Self.scalar(fields["kind"]).flatMap(MemoryBlockMetadata.Kind.init(rawValue:)) ?? path.defaultKind,
            scope: scope,
            confidence: min(1, max(0, Self.scalar(fields["confidence"]).flatMap(Double.init) ?? 1)),
            source: source ?? .user,
            sourceRef: Self.scalar(fields["source_ref"]),
            pin: Self.bool(fields["pin"]),
            ttlDays: ttl.map { max(0, $0) },
            tags: Self.list(fields["tags"]),
            updatedAt: Self.scalar(fields["updated_at"]).flatMap(Self.parseDate) ?? fallbackDate,
            hitCount: max(0, Self.scalar(fields["hit_count"]).flatMap(Int.init) ?? 0),
            muted: Self.bool(fields["muted"])
        )
        invalidReason = invalid
    }

    /// Raw YAML value of an extra (unmodeled) field, if present.
    public func extraField(_ key: String) -> String? {
        extraFields.first { $0.key == key }?.rawValue
    }

    /// Host names listed in an `aliases:` field (entries that look like hostnames); these are explicit match rules.
    public var aliasHosts: [String] {
        Self.list(extraField("aliases")).compactMap { alias in
            let host = alias.lowercased()
            guard host.contains("."), !host.contains(" "),
                host.range(
                    of: #"^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$"#,
                    options: .regularExpression) != nil
            else { return nil }
            return host
        }
    }

    // MARK: - Derived views

    /// Approval digest bound to owner, scope, kind, ID, and body. `source`, pin, mute, and counters are excluded,
    /// so editing them neither grants nor revokes authority, while any content or scope change does.
    public var approvalDigest: String {
        Self.approvalDigest(owner: path.owner, scope: metadata.scope, kind: metadata.kind, id: metadata.id, body: body)
    }

    public static func approvalDigest(
        owner: MemoryOwner,
        scope: MemoryBlockMetadata.Scope,
        kind: MemoryBlockMetadata.Kind,
        id: String,
        body: String
    ) -> String {
        let normalized = body.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(
            in: .whitespacesAndNewlines)
        let payload = [
            "ohm-memory-approval-v1", owner.rawValue, scopeJSON(scope), kind.rawValue, id,
            MemoryVault.sha256Hex(Data(normalized.utf8)),
        ].joined(separator: "\n")
        return MemoryVault.sha256Hex(Data(payload.utf8))
    }

    static func scopeJSON(_ scope: MemoryBlockMetadata.Scope) -> String {
        (try? MemoryJSONLFile.makeEncoder().encode(scope)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// First heading, else the first line, without Markdown markers.
    public var title: String {
        var fallback: Substring?
        for rawLine in body.split(separator: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("# ") {
                return String(trimmed.drop { "#-*+> ".contains($0) }.prefix(80))
            }
            if fallback == nil, !trimmed.isEmpty, !trimmed.hasPrefix("#") {
                fallback = trimmed[...]
            }
        }
        let line = fallback ?? metadata.id[...]
        return String(line.drop { "#-*+> ".contains($0) }.prefix(80))
    }

    /// Text delivered to the model: the `## Current` section when present, else the whole body, cut on a line
    /// boundary, with closing tags neutralized so a note can't end the memory block early.
    public func excerpt(maxCharacters: Int = 1_200) -> String {
        var text = body
        if let current = body.range(of: "(?m)^## Current[ \\t]*$", options: .regularExpression) {
            let after = body[current.upperBound...]
            let end = after.range(of: "(?m)^## ", options: .regularExpression)?.lowerBound ?? after.endIndex
            let section = after[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            if !section.isEmpty { text = section }
        }
        text = Self.neutralizeClosingTags(text)
        guard text.count > maxCharacters else { return text }
        let cut = text.prefix(maxCharacters)
        let boundary = cut.lastIndex(of: "\n").map { cut[..<$0] } ?? cut
        return boundary.trimmingCharacters(in: .whitespacesAndNewlines) + "\n…"
    }

    static func neutralizeClosingTags(_ text: String) -> String {
        guard text.contains("</") else { return text }
        return text.replacingOccurrences(
            of: #"</(?=(?:ohm-)?memory)"#,
            with: #"<\\/"#,
            options: [.regularExpression, .caseInsensitive]
        )
    }

    /// Renders a new note. Space-owned notes record their Space in `scope` for readability; the folder stays the authority.
    public static func render(
        metadata: MemoryBlockMetadata,
        owner: MemoryOwner,
        body: String,
        extraFields: [MemoryNoteField] = []
    ) -> Data {
        var lines = [
            "---",
            "id: \(metadata.id)",
            "kind: \(metadata.kind.rawValue)",
            "scope: \(scopeYAML(metadata.scope, owner: owner))",
            "confidence: \(formatNumber(metadata.confidence))",
            "source: \(metadata.source.rawValue)",
        ]
        if let sourceRef = metadata.sourceRef { lines.append("source_ref: \(yamlScalar(sourceRef))") }
        lines.append("pin: \(metadata.pin)")
        if let ttl = metadata.ttlDays { lines.append("ttl: \(ttl)d") }
        lines.append("tags: \(yamlList(metadata.tags))")
        lines.append("updated_at: \(formatDate(metadata.updatedAt))")
        lines.append("hit_count: \(metadata.hitCount)")
        if metadata.muted { lines.append("muted: true") }
        for field in extraFields where !knownKeys.contains(field.key) {
            lines.append("\(field.key): \(field.rawValue)")
        }
        lines.append("---")
        lines.append(body.trimmingCharacters(in: .whitespacesAndNewlines))
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    // MARK: - YAML subset

    static func scopeYAML(_ scope: MemoryBlockMetadata.Scope, owner: MemoryOwner) -> String {
        var pairs: [(String, String)] = owner.spaceID.map { [("space", $0)] } ?? []
        switch scope {
        case .global, .space:
            if pairs.isEmpty { return "global" }
        case .site(let origin, let host):
            if let origin { pairs.append(("origin", origin)) }
            if let host { pairs.append(("host", host)) }
        case .project(let slug, let path):
            pairs.append(("project", slug))
            if let path { pairs.append(("path", path)) }
        case .routine(let id): pairs.append(("routine", id))
        case .pack(let id): pairs.append(("pack", id))
        }
        return "{" + pairs.map { "\($0.0): \(yamlScalar($0.1))" }.joined(separator: ", ") + "}"
    }

    /// Returns the scope (if the value names one) and any `space:` owner assertion.
    static func parseScope(_ raw: String?) -> (MemoryBlockMetadata.Scope?, String?) {
        guard let raw else { return (nil, nil) }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if ["global", "shared"].contains(scalar(trimmed)?.lowercased()) { return (.global, nil) }
        guard trimmed.hasPrefix("{"), trimmed.hasSuffix("}") else { return (nil, nil) }
        var map: [String: String] = [:]
        for item in splitFlow(String(trimmed.dropFirst().dropLast())) {
            guard let colon = item.firstIndex(of: ":") else { continue }
            let key = item[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            map[key] = scalar(String(item[item.index(after: colon)...]))
        }
        let space = map["space"]
        if map["origin"] != nil || map["host"] != nil {
            return (
                .site(
                    origin: MemoryAccessContext.normalizedOrigin(map["origin"]),
                    host: MemoryAccessContext.normalizedHost(map["host"])
                ), space
            )
        }
        if let project = map["project"] { return (.project(slug: project, path: map["path"]), space) }
        if let routine = map["routine"] { return (.routine(id: routine), space) }
        if let pack = map["pack"] { return (.pack(id: pack), space) }
        if map["global"] != nil || map["shared"] != nil { return (.global, space) }
        if let space { return (.space(id: space), space) }
        return (nil, space)
    }

    static func scalar(_ raw: String?) -> String? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        if text.count >= 2, text.first == "\"", text.last == "\"" {
            text = String(text.dropFirst().dropLast())
            var result = ""
            var escaped = false
            for character in text {
                if escaped {
                    result.append(character == "n" ? "\n" : character == "t" ? "\t" : character)
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else {
                    result.append(character)
                }
            }
            return result
        }
        if text.count >= 2, text.first == "'", text.last == "'" {
            return String(text.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        }
        if let comment = text.range(of: " #") {
            text = text[..<comment.lowerBound].trimmingCharacters(in: .whitespaces)
        }
        return ["~", "null", ""].contains(text) ? nil : text
    }

    static func bool(_ raw: String?) -> Bool {
        ["true", "yes", "on"].contains(scalar(raw)?.lowercased() ?? "")
    }

    static func list(_ raw: String?) -> [String] {
        guard let raw else { return [] }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("["), trimmed.hasSuffix("]") {
            return splitFlow(String(trimmed.dropFirst().dropLast())).compactMap(scalar)
        }
        let blockItems = raw.split(separator: "\n").compactMap { line -> String? in
            let item = line.trimmingCharacters(in: .whitespaces)
            return item.hasPrefix("- ") ? scalar(String(item.dropFirst(2))) : nil
        }
        if !blockItems.isEmpty { return blockItems }
        return scalar(trimmed).map { [$0] } ?? []
    }

    private static func isPlainYAMLScalar(_ value: String) -> Bool {
        let bytes = value.utf8
        guard let first = bytes.first, isASCIIAlnum(first) else { return false }
        for byte in bytes.dropFirst() {
            if !isASCIIAlnum(byte) && byte != 0x2E && byte != 0x5F && byte != 0x2F && byte != 0x40
                && byte != 0x2B && byte != 0x2D
            {
                return false
            }
        }
        return true
    }

    private static func isASCIIAlnum(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
    }

    static func yamlScalar(_ value: String) -> String {
        if isPlainYAMLScalar(value),
            !["true", "false", "yes", "no", "on", "off", "null", "~"].contains(value.lowercased())
        {
            return value
        }
        let escaped =
            value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\t", with: "\\t")
        return "\"\(escaped)\""
    }

    static func yamlList(_ values: [String]) -> String {
        "[" + values.map(yamlScalar).joined(separator: ", ") + "]"
    }

    /// Splits a flow collection body on top-level commas, respecting quotes and nesting.
    private static func splitFlow(_ text: String) -> [String] {
        var items: [String] = []
        var current = ""
        var quote: Character?
        var depth = 0
        for character in text {
            if let open = quote {
                current.append(character)
                if character == open { quote = nil }
                continue
            }
            switch character {
            case "\"", "'":
                quote = character
                current.append(character)
            case "[", "{":
                depth += 1
                current.append(character)
            case "]", "}":
                depth -= 1
                current.append(character)
            case "," where depth == 0:
                items.append(current)
                current = ""
            default: current.append(character)
            }
        }
        if !current.trimmingCharacters(in: .whitespaces).isEmpty { items.append(current) }
        return items.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    static func formatDate(_ date: Date) -> String {
        date.formatted(.iso8601)
    }

    static func parseDate(_ raw: String) -> Date? {
        if let date = try? Date(raw, strategy: .iso8601) { return date }
        if let date = try? Date(raw, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) {
            return date
        }
        return try? Date(raw, strategy: Date.ISO8601FormatStyle().year().month().day())
    }

    private static func formatNumber(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }

    private static func frontmatterKeyEnd(in slice: Slice<UnsafeRawBufferPointer>) -> Int? {
        guard let first = slice.first,
            (first >= 0x41 && first <= 0x5A) || (first >= 0x61 && first <= 0x7A) || first == 0x5F
        else { return nil }
        let start = slice.startIndex
        for index in (start + 1)..<slice.endIndex {
            let byte = slice[index]
            if byte == 0x3A { return index }
            if !isASCIIAlnum(byte) && byte != 0x5F && byte != 0x2D { return nil }
        }
        return nil
    }

    /// Reads top-level `key: value` lines between a leading `---` and the next `---`/`...` line. Indented and list
    /// lines continue the previous key; comments and blank lines are kept in place but belong to no key.
    private static func parseFrontmatter(_ data: Data) -> Frontmatter {
        var frontmatter = Frontmatter()
        data.withUnsafeBytes { bytes in
            guard !bytes.isEmpty else { return }
            var lineStart = 0
            var lineIndex = 0
            while lineStart <= bytes.count {
                var lineEnd = lineStart
                while lineEnd < bytes.count && bytes[lineEnd] != 0x0A {
                    lineEnd += 1
                }
                let contentEnd = (lineEnd > lineStart && bytes[lineEnd - 1] == 0x0D) ? lineEnd - 1 : lineEnd
                let slice = bytes[lineStart..<contentEnd]
                let content = String(decoding: slice, as: UTF8.self)
                if lineIndex == 0 {
                    guard content == "---" else { return }
                } else if content == "---" || content == "..." {
                    frontmatter.bodyStart = min(lineEnd + 1, bytes.count)
                    return
                } else if content.first == " " || content.first == "\t" || content.hasPrefix("- ") {
                    if let last = frontmatter.fields.popLast() {
                        frontmatter.fields.append(.init(key: last.key, rawValue: last.rawValue + "\n" + content))
                    }
                } else if let colon = frontmatterKeyEnd(in: slice) {
                    let key = String(decoding: slice[..<colon], as: UTF8.self)
                    let value = String(decoding: slice[(colon + 1)...], as: UTF8.self)
                    frontmatter.fields.append(.init(key: key, rawValue: value))
                }
                if lineEnd == bytes.count { break }
                lineStart = lineEnd + 1
                lineIndex += 1
            }
            frontmatter = Frontmatter()
        }
        return frontmatter
    }
}
