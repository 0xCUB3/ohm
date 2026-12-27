import CryptoKit
import Foundation

// MARK: - Types

/// A frontmatter field Ohm does not model, kept with its raw YAML value so edits never drop it.
public struct MemoryNoteField: Sendable, Equatable, Hashable, Codable {
    public let key: String
    public let rawValue: String

    public static func scalar(_ key: String, _ value: String) -> MemoryNoteField {
        .init(key: key, rawValue: MemoryNoteFile.yamlScalar(value))
    }
    public static func list(_ key: String, _ values: [String]) -> MemoryNoteField {
        .init(key: key, rawValue: MemoryNoteFile.yamlList(values))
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
    private static let v2Roots: Set<String> = ["global", "spaces", "projects", "rules", "packs", "archive"]
    private static let v2NestedRoots: Set<String> = ["sites", "episodic"]
    private static let trimChars = CharacterSet(charactersIn: ".-_")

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
        let area: Area
        switch (owner == .shared, dirs.count, dirs.first ?? "") {
        case (false, 0, _): area = .space
        case (true, 1, "global"): area = .global
        case (_, 1, "rules"): area = .rules
        case (_, 2, "sites"): area = .site(domain: dirs[1])
        case (_, 2, "projects"): area = .project(slug: dirs[1])
        case (_, 2, "episodic") where Self.isMonthSegment(dirs[1]): area = .episodic(month: dirs[1])
        case (_, 3, "routines") where dirs[2] == "notes": area = .routine(id: dirs[1])
        case (_, 3, "packs") where dirs[2] == "notes": area = .pack(id: dirs[1])
        default: return nil
        }
        self.relativePath = parts.joined(separator: "/")
        self.owner = owner
        self.area = area
        self.fileStem = String(file.dropLast(3))
    }

    /// Builds the canonical path for a note, or `nil` when a component is not a safe path segment.
    public static func make(owner: MemoryOwner, area: Area, fileStem: String) -> MemoryNotePath? {
        let prefix = owner.spaceID.map { ["spaces", $0] } ?? []
        let middle: [String] =
            switch area {
            case .global: owner == .shared ? ["global"] : []
            case .space: []
            case .site(let domain): ["sites", domain]
            case .project(let slug): ["projects", slug]
            case .routine(let id): ["routines", id, "notes"]
            case .episodic(let month): ["episodic", month]
            case .rules: ["rules"]
            case .pack(let id): ["packs", id, "notes"]
            }
        return MemoryNotePath(relativePath: (prefix + middle + ["\(fileStem).md"]).joined(separator: "/"))
    }

    /// Legacy v1 surfaces (unscoped search, `listFiles`) never see v2 notes, so Space-owned text cannot leak there.
    static func isV2Layout(_ normalizedSegments: [String]) -> Bool {
        guard let first = normalizedSegments.first else { return false }
        return v2Roots.contains(first) || (v2NestedRoots.contains(first) && normalizedSegments.count >= 3)
    }
    static func isSafeSegment(_ segment: String) -> Bool {
        let bytes = segment.utf8
        guard let first = bytes.first, bytes.count <= 128, first != 0x2E, first != 0x2D else { return false }
        return bytes.allSatisfy { MemoryNoteFile.isASCIIAlnum($0) || $0 == 0x2E || $0 == 0x5F || $0 == 0x2D }
    }
    private static func isMonthSegment(_ segment: String) -> Bool {
        let bytes = segment.utf8
        return bytes.count == 7
            && bytes.enumerated().allSatisfy {
                $0.offset == 4 ? $0.element == 0x2D : (0x30...0x39).contains($0.element)
            }
    }
    /// Lowercased path-safe slug, or `nil` when nothing usable remains.
    static func slug(_ raw: String) -> String? {
        var result = ""
        result.reserveCapacity(min(raw.utf8.count, 96))
        var lastWasDash = false
        for byte in raw.lowercased().utf8 {
            if MemoryNoteFile.isASCIIAlnum(byte) || byte == 0x2E || byte == 0x5F {
                result.unicodeScalars.append(Unicode.Scalar(byte))
                lastWasDash = false
            } else if !lastWasDash {
                result.append("-")
                lastWasDash = true
            }
        }
        let trimmed = String(result.trimmingCharacters(in: trimChars).prefix(96))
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
        "updated_at", "hit_count", "muted", "category", "subject", "predicate", "semantic_key",
        "source_kind", "source_chat_id", "source_quote", "replaces_id", "superseded_by_id", "locked",
        "pinned", "status", "first_seen_at", "last_confirmed_at", "expires_at",
    ]
    private static let yamlKeywords: Set<String> = ["true", "false", "yes", "no", "on", "off", "null", "~"]
    private static let boolTrueValues: Set<String> = ["true", "yes", "on"]
    private static let nullValues: Set<String> = ["~", "null", ""]
    private static let fractionalISO8601 = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let dateOnlyISO8601 = Date.ISO8601FormatStyle().year().month().day()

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
        var fields: [String: String] = [:]
        fields.reserveCapacity(frontmatter.fields.count)
        var extras: [MemoryNoteField] = []
        for field in frontmatter.fields {
            if fields[field.key] == nil { fields[field.key] = field.rawValue }
            if !Self.knownKeys.contains(field.key) {
                extras.append(
                    MemoryNoteField(key: field.key, rawValue: field.rawValue.trimmingCharacters(in: .whitespaces)))
            }
        }
        extraFields = extras
        body = String(decoding: data.dropFirst(frontmatter.bodyStart), as: UTF8.self)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let (parsedScope, spaceAssertion) = Self.parseScope(fields["scope"])
        let scope = parsedScope ?? path.defaultScope
        var invalid: String?
        let scopeSpaceID: String? = if case .space(let id) = scope { id } else { nil }
        for candidate in [spaceAssertion, scopeSpaceID]
        where candidate != nil && candidate.map({ MemoryOwner.space($0) }) != path.owner {
            invalid = "scope names Space \(candidate!) but the note lives in \(path.owner)"
        }
        let rawID = Self.scalar(fields["id"]) ?? path.fileStem
        let id =
            Self.isValidBlockID(rawID)
            ? rawID
            : (MemoryNotePath.slug(rawID).flatMap { Self.isValidBlockID($0) ? $0 : nil }
                ?? "note-\(MemoryVault.sha256Hex(Data(path.relativePath.utf8)).prefix(12))")
        let ttl = Self.scalar(fields["ttl"] ?? fields["ttl_days"]).flatMap {
            Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "dD")))
        }
        let source = Self.scalar(fields["source"]).flatMap { raw in
            MemoryBlockMetadata.Source(rawValue: raw)
                ?? (["agentconfirmed", "agent_confirmed"].contains(raw.lowercased()) ? .agentConfirmed : nil)
        }
        let status = Self.scalar(fields["status"]).flatMap(MemoryFactStatus.init(rawValue:))
        let expiry = Self.scalar(fields["expires_at"]).flatMap(Self.parseDate)
        if fields["status"] != nil && status == nil || fields["expires_at"] != nil && expiry == nil {
            invalid = "invalid status or expiration"
        }
        metadata = MemoryBlockMetadata(
            id: id,
            kind: Self.scalar(fields["kind"]).flatMap(MemoryBlockMetadata.Kind.init(rawValue:)) ?? path.defaultKind,
            scope: scope,
            confidence: min(1, max(0, Self.scalar(fields["confidence"]).flatMap(Double.init) ?? 1)),
            source: source ?? .user, sourceRef: Self.scalar(fields["source_ref"]),
            pin: Self.bool(fields["pinned"] ?? fields["pin"]),
            ttlDays: ttl.map { max(0, $0) }, tags: Self.list(fields["tags"]),
            updatedAt: Self.scalar(fields["updated_at"]).flatMap(Self.parseDate) ?? fallbackDate,
            hitCount: max(0, Self.scalar(fields["hit_count"]).flatMap(Int.init) ?? 0),
            muted: Self.bool(fields["muted"]),
            category: Self.scalar(fields["category"]).flatMap(MemoryCategory.init(rawValue:)),
            subject: Self.scalar(fields["subject"]), predicate: Self.scalar(fields["predicate"]),
            semanticKey: Self.scalar(fields["semantic_key"]),
            sourceKind: Self.scalar(fields["source_kind"]).flatMap(MemorySourceKind.init(rawValue:)),
            sourceChatID: Self.scalar(fields["source_chat_id"]).flatMap(UUID.init(uuidString:)),
            sourceQuote: Self.scalar(fields["source_quote"]), replacesID: Self.scalar(fields["replaces_id"]),
            supersededByID: Self.scalar(fields["superseded_by_id"]), locked: Self.bool(fields["locked"]),
            status: status ?? .current, firstSeenAt: Self.scalar(fields["first_seen_at"]).flatMap(Self.parseDate),
            lastConfirmedAt: Self.scalar(fields["last_confirmed_at"]).flatMap(Self.parseDate), expiresAt: expiry)
        invalidReason = invalid
    }

    /// Raw YAML value of an extra (unmodeled) field, if present.
    public func extraField(_ key: String) -> String? { extraFields.first { $0.key == key }?.rawValue }
    /// Host names listed in an `aliases:` field (entries that look like hostnames); these are explicit match rules.
    public var aliasHosts: [String] {
        Self.list(extraField("aliases")).map { $0.lowercased() }.filter {
            $0.wholeMatch(of: /^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$/) != nil
        }
    }

    // MARK: - Derived views

    /// Approval digest bound to owner, scope, kind, ID, and body (`source`, pin, mute, and counters excluded).
    public var approvalDigest: String {
        Self.approvalDigest(owner: path.owner, scope: metadata.scope, kind: metadata.kind, id: metadata.id, body: body)
    }
    public static func approvalDigest(
        owner: MemoryOwner, scope: MemoryBlockMetadata.Scope, kind: MemoryBlockMetadata.Kind,
        id: String, body: String
    ) -> String {
        let normalized = body.replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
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
            if trimmed.hasPrefix("# ") { return String(trimmed.drop { "#-*+> ".contains($0) }.prefix(80)) }
            if fallback == nil, !trimmed.isEmpty, !trimmed.hasPrefix("#") { fallback = trimmed[...] }
        }
        return String((fallback ?? metadata.id[...]).drop { "#-*+> ".contains($0) }.prefix(80))
    }
    /// Text delivered to the model: `## Current` when present, else the body, cut on a line boundary with closing
    /// tags neutralized so a note can't end the memory block early.
    public func excerpt(maxCharacters: Int = 1_200) -> String {
        var text = body
        if let current = body.firstMatch(of: /^## Current[ \t]*$/.anchorsMatchLineEndings()) {
            let after = body[current.range.upperBound...]
            let end = after.firstMatch(of: #/^## /#.anchorsMatchLineEndings())?.range.lowerBound ?? after.endIndex
            let section = after[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            if !section.isEmpty { text = section }
        }
        text = Self.neutralizeClosingTags(text)
        guard text.count > maxCharacters else { return text }
        let cut = text.prefix(maxCharacters)
        return (cut.lastIndex(of: "\n").map { cut[..<$0] } ?? cut)
            .trimmingCharacters(in: .whitespacesAndNewlines) + "\n…"
    }
    static func neutralizeClosingTags(_ text: String) -> String {
        text.contains("</") ? text.replacing(#/</(?=(?:ohm-)?memory)/#.ignoresCase(), with: #"<\/"#) : text
    }

    func superseded(by id: String) -> Self {
        var old = metadata
        old.status = .superseded
        old.supersededByID = id
        return revised(old)
    }

    func revised(_ metadata: MemoryBlockMetadata, at destination: MemoryNotePath? = nil, body: String? = nil) -> Self {
        let target = destination ?? path
        return Self(
            path: target,
            data: Self.render(
                metadata: metadata, owner: target.owner, body: body ?? self.body, extraFields: extraFields))
    }

    /// Renders a new note. Space-owned notes record their Space in `scope` for readability; the folder stays authority.
    public static func render(
        metadata: MemoryBlockMetadata, owner: MemoryOwner, body: String, extraFields: [MemoryNoteField] = []
    ) -> Data {
        var lines: [String] = []
        lines.reserveCapacity(14 + extraFields.count)
        lines += [
            "---", "id: \(metadata.id)", "kind: \(metadata.kind.rawValue)",
            "scope: \(scopeYAML(metadata.scope, owner: owner))",
            "confidence: \(formatNumber(metadata.confidence))", "source: \(metadata.source.rawValue)",
        ]
        if let sourceRef = metadata.sourceRef { lines.append("source_ref: \(yamlScalar(sourceRef))") }
        lines.append("pin: \(metadata.pin)")
        if let ttl = metadata.ttlDays { lines.append("ttl: \(ttl)d") }
        lines += [
            "tags: \(yamlList(metadata.tags))", "updated_at: \(formatDate(metadata.updatedAt))",
            "category: \(metadata.category.rawValue)", "source_kind: \(metadata.sourceKind.rawValue)",
            "status: \(metadata.status.rawValue)",
        ]
        if metadata.locked { lines.append("locked: true") }
        let fields: [(String, String?)] = [
            ("subject", metadata.subject), ("predicate", metadata.predicate), ("semantic_key", metadata.semanticKey),
            ("source_chat_id", metadata.sourceChatID?.uuidString), ("source_quote", metadata.sourceQuote),
            ("replaces_id", metadata.replacesID), ("superseded_by_id", metadata.supersededByID),
            ("first_seen_at", metadata.firstSeenAt.map(formatDate)),
            ("last_confirmed_at", metadata.lastConfirmedAt.map(formatDate)),
            ("expires_at", metadata.expiresAt.map(formatDate)),
        ]
        for (key, value) in fields {
            if let value { lines.append("\(key): \(yamlScalar(value))") }
        }
        if metadata.muted { lines.append("muted: true") }
        for field in extraFields where !knownKeys.contains(field.key) {
            lines.append("\(field.key): \(field.rawValue)")
        }
        lines += ["---", body.trimmingCharacters(in: .whitespacesAndNewlines)]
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
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) else { return (nil, nil) }
        if let lower = scalar(trimmed)?.lowercased(), lower == "global" || lower == "shared" { return (.global, nil) }
        guard trimmed.hasPrefix("{"), trimmed.hasSuffix("}") else { return (nil, nil) }
        var map: [String: String] = [:]
        for item in splitFlow(trimmed.dropFirst().dropLast()) {
            guard let colon = item.firstIndex(of: ":") else { continue }
            map[item[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] = scalar(
                String(item[item.index(after: colon)...]))
        }
        let space = map["space"]
        if map["origin"] != nil || map["host"] != nil {
            return (
                .site(
                    origin: MemoryAccessContext.normalizedOrigin(map["origin"]),
                    host: MemoryAccessContext.normalizedHost(map["host"])
                ),
                space
            )
        }
        if let project = map["project"] { return (.project(slug: project, path: map["path"]), space) }
        if let routine = map["routine"] { return (.routine(id: routine), space) }
        if let pack = map["pack"] { return (.pack(id: pack), space) }
        if map["global"] != nil || map["shared"] != nil { return (.global, space) }
        return (space.map { .space(id: $0) }, space)
    }

    static func scalar(_ raw: String?) -> String? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        if text.count >= 2, text.first == "\"", text.last == "\"" {
            var result = ""
            var escaped = false
            for character in text.dropFirst().dropLast() {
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
        if let c = text.range(of: " #") { text = text[..<c.lowerBound].trimmingCharacters(in: .whitespaces) }
        return nullValues.contains(text) ? nil : text
    }
    static func bool(_ raw: String?) -> Bool { boolTrueValues.contains(scalar(raw)?.lowercased() ?? "") }
    static func list(_ raw: String?) -> [String] {
        guard let raw else { return [] }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("["), trimmed.hasSuffix("]") {
            return splitFlow(trimmed.dropFirst().dropLast()).compactMap(scalar)
        }
        let blockItems = raw.split(separator: "\n").compactMap { line -> String? in
            let item = line.trimmingCharacters(in: .whitespaces)
            return item.hasPrefix("- ") ? scalar(String(item.dropFirst(2))) : nil
        }
        return blockItems.isEmpty ? (scalar(trimmed).map { [$0] } ?? []) : blockItems
    }
    private static func isPlainYAMLScalar(_ value: String) -> Bool {
        let bytes = value.utf8
        guard let first = bytes.first, isASCIIAlnum(first) else { return false }
        return bytes.dropFirst().allSatisfy {
            isASCIIAlnum($0) || $0 == 0x2E || $0 == 0x5F || $0 == 0x2F || $0 == 0x40 || $0 == 0x2B || $0 == 0x2D
        }
    }
    static func isASCIIAlnum(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
    }
    static func yamlScalar(_ value: String) -> String {
        if isPlainYAMLScalar(value), !yamlKeywords.contains(value.lowercased()) { return value }
        let escaped = value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\t", with: "\\t")
        return "\"\(escaped)\""
    }
    static func yamlList(_ values: [String]) -> String { "[" + values.map(yamlScalar).joined(separator: ", ") + "]" }

    /// Splits a flow collection body on top-level commas, respecting quotes and nesting.
    private static func splitFlow(_ text: some StringProtocol) -> [String] {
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
            case "\"", "'": quote = character
            case "[", "{": depth += 1
            case "]", "}": depth -= 1
            case "," where depth == 0:
                items.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                continue
            default: break
            }
            current.append(character)
        }
        let tail = current.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { items.append(tail) }
        return items
    }

    static func formatDate(_ date: Date) -> String { date.formatted(.iso8601) }
    static func parseDate(_ raw: String) -> Date? {
        (try? Date(raw, strategy: .iso8601))
            ?? (try? Date(raw, strategy: fractionalISO8601))
            ?? (try? Date(raw, strategy: dateOnlyISO8601))
    }
    private static func formatNumber(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }
    private static func isFence(_ slice: Slice<UnsafeRawBufferPointer>, byte: UInt8) -> Bool {
        slice.count == 3 && slice[slice.startIndex] == byte && slice[slice.startIndex + 1] == byte
            && slice[slice.startIndex + 2] == byte
    }

    /// Reads top-level `key: value` lines between a leading `---` and the next `---`/`...` line.
    private static func parseFrontmatter(_ data: Data) -> Frontmatter {
        var frontmatter = Frontmatter()
        data.withUnsafeBytes { bytes in
            guard !bytes.isEmpty else { return }
            var lineStart = 0
            var lineIndex = 0
            while lineStart <= bytes.count {
                var lineEnd = lineStart
                while lineEnd < bytes.count && bytes[lineEnd] != 0x0A { lineEnd += 1 }
                let contentEnd = (lineEnd > lineStart && bytes[lineEnd - 1] == 0x0D) ? lineEnd - 1 : lineEnd
                let slice = bytes[lineStart..<contentEnd]
                if lineIndex == 0 {
                    guard isFence(slice, byte: 0x2D) else { return }
                } else if isFence(slice, byte: 0x2D) || isFence(slice, byte: 0x2E) {
                    frontmatter.bodyStart = min(lineEnd + 1, bytes.count)
                    return
                } else if let first = slice.first,
                    first == 0x20 || first == 0x09
                        || (first == 0x2D && slice.count >= 2 && slice[slice.startIndex + 1] == 0x20)
                {
                    if let last = frontmatter.fields.popLast() {
                        let line = String(decoding: slice, as: UTF8.self)
                        frontmatter.fields.append(.init(key: last.key, rawValue: last.rawValue + "\n" + line))
                    }
                } else if let first = slice.first,
                    (0x41...0x5A).contains(first) || (0x61...0x7A).contains(first) || first == 0x5F,
                    let colon = slice.dropFirst().firstIndex(where: {
                        $0 == 0x3A || (!isASCIIAlnum($0) && $0 != 0x5F && $0 != 0x2D)
                    }),
                    slice[colon] == 0x3A
                {
                    frontmatter.fields.append(
                        .init(
                            key: String(decoding: slice[..<colon], as: UTF8.self),
                            rawValue: String(decoding: slice[(colon + 1)...], as: UTF8.self)))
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
