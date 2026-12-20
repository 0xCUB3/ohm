import Darwin
import Foundation

// MARK: - Types

/// A dry-run preview of an Aside import: every destination, duplicate, redaction, and rule needing review.
public struct AsideImportPlan: Sendable, Codable, Equatable {
    public enum Action: String, Sendable, Codable {
        case create
        case update
        case unchanged
    }

    public struct Item: Sendable, Codable, Equatable, Identifiable {
        public var id: String { blockID }
        public let sourcePath: String
        public let destinationPath: String
        public let blockID: String
        public let kind: MemoryBlockMetadata.Kind
        public let scope: MemoryBlockMetadata.Scope
        public let title: String
        public let body: String
        public let sourceRevision: String
        public let updatedAt: Date
        public let aliases: [String]
        public let action: Action
        /// Redactions by secret kind (for example `github_token: 2`).
        public let redactions: [String: Int]
        public let refusalsStripped: Int
        /// Rules import as unapproved proposals and wait for review.
        public let requiresReview: Bool
        /// Destination file digest captured during preview so `apply` refuses to clobber concurrent edits.
        public let expectedDestinationDigest: String?

        /// What the note is and where it applies, such as `Site playbook · www.overleaf.com`.
        public var detail: String {
            switch scope {
            case .site(let origin, let host): "Site playbook · \(host ?? origin ?? "")"
            case .project(let slug, _): "Project conventions · \(slug)"
            case .routine(let id): "Routine notes · \(id)"
            case .global, .space, .pack:
                switch kind {
                case .rule: "Rule · waits for your review"
                case .preference: "About you"
                case .episode: "Episode · \(sourcePath.split(separator: "/").last?.dropLast(3) ?? "")"
                default: "General notes"
                }
            }
        }
    }

    public struct Skip: Sendable, Codable, Equatable {
        public let sourcePath: String
        public let reason: String
    }

    public let sourceDirectory: String
    public let destinationOwner: MemoryOwner
    public let items: [Item]
    public let skipped: [Skip]
    /// `USER.md`/`MEMORY.md` lines dropped because a site or project page already holds them.
    public let duplicateLinesDropped: Int

    /// Project pages, which import as conventions scoped to their project.
    public var projectCount: Int { items.count { $0.scope.isProject } }
    public var playbookCount: Int { items.count { $0.kind == .playbook } }

    public var redactionsByCategory: [String: Int] {
        items.reduce(into: [:]) { totals, item in
            for (kind, count) in item.redactions { totals[kind, default: 0] += count }
        }
    }
}

public struct AsideImportResult: Sendable, Equatable {
    public let created: Int
    public let updated: Int
    public let unchanged: Int
    public let pendingReview: [String]
}

// MARK: - Importer

/// One-click import of an Aside memory directory into Ohm's v2 layout. The source stays read-only. Only allowlisted
/// Markdown is read (`USER.md`, `MEMORY.md`, `sites/`, `projects/`, `agent/`, `routines/<id>/MEMORY.md`,
/// `episodic/`); dream transcripts, `.history.jsonl`, indexes, symlinks, and executables are skipped. Text is
/// secret-scrubbed and stripped of refusal boilerplate before staging, provenance is kept as `source: imported`, and
/// notes are keyed by source path and revision so re-importing creates no duplicates.
public struct AsideMemoryImporter: Sendable {
    static let maxSourceBytes = 1 << 20

    public static var defaultSourceDirectory: URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent(".aside/u/0/memory", isDirectory: true)
    }

    public let sourceDirectory: URL

    public init(sourceDirectory: URL = AsideMemoryImporter.defaultSourceDirectory) {
        self.sourceDirectory = sourceDirectory.standardizedFileURL
    }

    // MARK: - Preview

    /// Builds the import plan without writing anything. Returns `nil` with zero I/O in a Private Space.
    public func preview(into vault: MemoryVault, context: MemoryAccessContext) async throws -> AsideImportPlan? {
        guard let owner = context.writeOwner else { return nil }
        var skipped: [AsideImportPlan.Skip] = []
        var drafts: [Draft] = []
        for source in try sourcePaths(skipped: &skipped) {
            switch readSource(source) {
            case .failure(let reason):
                skipped.append(.init(sourcePath: source, reason: reason.message))
            case .success(let data):
                if let draft = Draft(sourcePath: source, data: data, importedAt: Date()) {
                    drafts.append(draft)
                } else {
                    skipped.append(.init(sourcePath: source, reason: "Not part of the memory taxonomy."))
                }
            }
        }

        // Summaries are derived from pages: drop summary lines a site, project, or rule page already holds.
        let canonical = Set(
            drafts.filter { !$0.isSummary }.flatMap { $0.body.split(separator: "\n").compactMap(Self.normalizedLine) })
        var dropped = 0
        for index in drafts.indices where drafts[index].isSummary {
            let lines = drafts[index].body.split(separator: "\n", omittingEmptySubsequences: false)
            let kept = lines.filter { line in
                guard let normalized = Self.normalizedLine(line), canonical.contains(normalized) else { return true }
                dropped += 1
                return false
            }
            drafts[index].body = kept.joined(separator: "\n")
        }

        struct Candidate {
            let draft: Draft
            let body: String
            let redactions: [String: Int]
            let refusalsStripped: Int
            let basePath: MemoryNotePath?
        }

        var candidates: [Candidate] = []
        var pathCounts: [String: Int] = [:]
        var idCounts: [String: Int] = [:]
        for draft in drafts {
            let (scrubbed, counts) = MemoryRiskScanner.scrubSecretsCounting(draft.body)
            let (stripped, refusals) = MemoryRiskScanner.stripRefusals(scrubbed)
            let body = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else {
                skipped.append(
                    .init(sourcePath: draft.sourcePath, reason: "Only refusal boilerplate or duplicate summary lines."))
                continue
            }
            let basePath = MemoryNotePath.make(owner: owner, area: draft.area, fileStem: draft.blockID)
            if let basePath {
                pathCounts[basePath.relativePath.lowercased(), default: 0] += 1
            }
            idCounts[draft.blockID, default: 0] += 1
            candidates.append(
                Candidate(
                    draft: draft,
                    body: body,
                    redactions: Dictionary(counts.map { ($0.kind, $0.count) }, uniquingKeysWith: +),
                    refusalsStripped: refusals,
                    basePath: basePath
                ))
        }

        var items: [AsideImportPlan.Item] = []
        var claimedPaths: Set<String> = []
        var claimedIDs: Set<String> = []
        for candidate in candidates {
            let draft = candidate.draft
            let sourceRef = "aside:\(draft.sourcePath)"
            let disambiguator = String(MemoryVault.sha256Hex(Data(draft.sourcePath.utf8)).prefix(6))
            let disambiguatedID = "\(draft.blockID)-\(disambiguator)"
            let disambiguatedPath = MemoryNotePath.make(owner: owner, area: draft.area, fileStem: disambiguatedID)
            let inCollisionGroup =
                candidate.basePath.map { pathCounts[$0.relativePath.lowercased(), default: 0] > 1 } ?? false
                || idCounts[draft.blockID, default: 0] > 1

            let previouslyDisambiguated: Bool
            if let disambiguatedPath, let existing = try await vault.loadNoteFile(disambiguatedPath.relativePath) {
                previouslyDisambiguated = existing.metadata.sourceRef == sourceRef
            } else {
                previouslyDisambiguated = false
            }
            let baseOwnedByOtherSource: Bool
            if let basePath = candidate.basePath, let existing = try await vault.loadNoteFile(basePath.relativePath),
                let existingRef = existing.metadata.sourceRef, existingRef.hasPrefix("aside:")
            {
                baseOwnedByOtherSource = existingRef != sourceRef
            } else {
                baseOwnedByOtherSource = false
            }

            let needsSuffix = inCollisionGroup || previouslyDisambiguated || baseOwnedByOtherSource
            var blockID = needsSuffix ? disambiguatedID : draft.blockID
            var path = needsSuffix ? disambiguatedPath : candidate.basePath
            if let current = path, claimedPaths.contains(current.relativePath) || claimedIDs.contains(blockID) {
                blockID = disambiguatedID
                path = disambiguatedPath
            }
            guard let path, MemoryBlockParser.isValidBlockID(blockID), !claimedPaths.contains(path.relativePath),
                !claimedIDs.contains(blockID)
            else {
                skipped.append(.init(sourcePath: draft.sourcePath, reason: "No valid destination path."))
                continue
            }
            claimedPaths.insert(path.relativePath)
            claimedIDs.insert(blockID)
            let existing = try await vault.loadNoteFile(path.relativePath)
            let expectedDestinationDigest = existing.map { MemoryVault.sha256Hex($0.data) }
            let action: AsideImportPlan.Action =
                existing == nil
                ? .create
                : MemoryNoteFile.scalar(existing?.extraField("source_revision")) == draft.revision
                    ? .unchanged : .update
            items.append(
                .init(
                    sourcePath: draft.sourcePath, destinationPath: path.relativePath, blockID: blockID,
                    kind: draft.kind,
                    scope: draft.scope, title: draft.title, body: candidate.body, sourceRevision: draft.revision,
                    updatedAt: draft.updatedAt,
                    aliases: draft.aliases, action: action,
                    redactions: candidate.redactions,
                    refusalsStripped: candidate.refusalsStripped, requiresReview: draft.kind == .rule,
                    expectedDestinationDigest: expectedDestinationDigest
                ))
        }
        return AsideImportPlan(
            sourceDirectory: sourceDirectory.path, destinationOwner: owner, items: items,
            skipped: skipped.sorted { $0.sourcePath < $1.sourcePath }, duplicateLinesDropped: dropped
        )
    }

    // MARK: - Apply

    /// Writes a previewed plan. Pages and summaries are approved (the person chose to import them); rules are
    /// stored as unapproved proposals. Items already imported at the same source revision are left alone.
    public func apply(_ plan: AsideImportPlan, to vault: MemoryVault, context: MemoryAccessContext) async throws
        -> AsideImportResult
    {
        guard !context.isPrivateSpace, context.writeOwner == plan.destinationOwner else {
            return AsideImportResult(created: 0, updated: 0, unchanged: 0, pendingReview: [])
        }
        var created = 0
        var updated = 0
        var unchanged = 0
        var pending: [String] = []
        for item in plan.items {
            let current = try await vault.loadNoteFile(item.destinationPath)
            if MemoryNoteFile.scalar(current?.extraField("source_revision")) == item.sourceRevision {
                unchanged += 1
                continue
            }
            var extra: [MemoryNoteField] = [.scalar("source_revision", item.sourceRevision)]
            if !item.aliases.isEmpty { extra.append(.list("aliases", item.aliases)) }
            _ = try await vault.writeNote(
                item.body, kind: item.kind, scope: item.scope, context: context, id: item.blockID, tags: ["aside"],
                ttlDays: nil, pin: false, source: .imported, sourceRef: "aside:\(item.sourcePath)", confidence: 0.8,
                extraFields: extra, approve: !item.requiresReview, replaceExisting: true, updatedAt: item.updatedAt,
                expectedDigest: item.expectedDestinationDigest.map(ExpectedFileDigest.matching) ?? .absent
            )
            if current == nil { created += 1 } else { updated += 1 }
            if item.requiresReview { pending.append(item.blockID) }
        }
        return AsideImportResult(created: created, updated: updated, unchanged: unchanged, pendingReview: pending)
    }

    // MARK: - Source reading

    private struct SourceError: Error {
        let message: String
    }

    /// Allowlisted source paths, relative to the source directory. Never recurses past the known layout.
    private func sourcePaths(skipped: inout [AsideImportPlan.Skip]) throws -> [String] {
        var paths: [String] = []
        for name in try entries(of: "") {
            let isDirectory = Self.isDirectory(sourceDirectory.appendingPathComponent(name))
            if name.hasPrefix(".") {
                skipped.append(.init(sourcePath: name, reason: "Maintenance log, index, or dream state."))
            } else if ["USER.md", "MEMORY.md"].contains(name), !isDirectory {
                paths.append(name)
            } else if ["sites", "projects", "agent", "episodic"].contains(name), isDirectory {
                for file in try entries(of: name) {
                    if file.hasSuffix(".md"), !file.hasPrefix(".") {
                        paths.append("\(name)/\(file)")
                    } else {
                        skipped.append(.init(sourcePath: "\(name)/\(file)", reason: "Not Markdown."))
                    }
                }
            } else if name == "routines", isDirectory {
                for routine in try entries(of: name) where !routine.hasPrefix(".") {
                    for file in try entries(of: "routines/\(routine)") {
                        if file == "MEMORY.md" {
                            paths.append("routines/\(routine)/MEMORY.md")
                        } else {
                            skipped.append(
                                .init(
                                    sourcePath: "routines/\(routine)/\(file)",
                                    reason: "Routine definitions and credentials stay out of memory."))
                        }
                    }
                }
            } else {
                skipped.append(.init(sourcePath: name, reason: "Not part of the memory taxonomy."))
            }
        }
        return paths.sorted()
    }

    private func entries(of relativeDirectory: String) throws -> [String] {
        let url =
            relativeDirectory.isEmpty
            ? sourceDirectory : sourceDirectory.appendingPathComponent(relativeDirectory, isDirectory: true)
        var st = stat()
        guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }

    private func readSource(_ relativePath: String) -> Result<Data, SourceError> {
        let path = sourceDirectory.appendingPathComponent(relativePath).path
        var st = stat()
        guard lstat(path, &st) == 0 else { return .failure(.init(message: "Unreadable.")) }
        guard (st.st_mode & S_IFMT) != S_IFLNK else { return .failure(.init(message: "Symbolic link.")) }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return .failure(.init(message: "Not a regular file.")) }
        guard st.st_mode & 0o111 == 0 else { return .failure(.init(message: "Executable file.")) }
        guard st.st_size <= Self.maxSourceBytes else { return .failure(.init(message: "Larger than 1 MiB.")) }
        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0, let data = try? FileHandle(fileDescriptor: fd, closeOnDealloc: true).readToEnd() ?? Data() else {
            return .failure(.init(message: "Unreadable."))
        }
        guard String(data: data, encoding: .utf8) != nil else { return .failure(.init(message: "Not UTF-8 text.")) }
        return .success(data)
    }

    /// Lowercased bullet text without markers or trailing punctuation, or `nil` for headings and short lines.
    static func normalizedLine<S: StringProtocol>(_ line: S) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") else { return nil }
        let text = trimmed.dropFirst(2).lowercased().trimmingCharacters(
            in: CharacterSet.whitespaces.union(.punctuationCharacters))
        return text.count >= 12 ? text : nil
    }
}

// MARK: - Draft

/// One Aside source file mapped to its Ohm kind, scope, and stable block ID.
private struct Draft {
    let sourcePath: String
    let blockID: String
    let kind: MemoryBlockMetadata.Kind
    let scope: MemoryBlockMetadata.Scope
    let area: MemoryNotePath.Area
    let title: String
    let aliases: [String]
    let revision: String
    let updatedAt: Date
    let isSummary: Bool
    var body: String

    init?(sourcePath: String, data: Data, importedAt: Date) {
        // Parse the page's frontmatter with the v2 reader; its path only supplies defaults that are overridden here.
        let page = MemoryNoteFile(
            path: MemoryNotePath(relativePath: "global/aside-import.md")!, data: data, fallbackDate: importedAt)
        let parts = sourcePath.split(separator: "/").map(String.init)
        let stem = String(parts.last?.dropLast(3) ?? "")
        let slug = MemoryNotePath.slug(stem) ?? "page"
        let idSlug = Self.blockSlug(slug)
        let declaredTitle = MemoryNoteFile.scalar(page.extraField("title"))
        aliases = MemoryNoteFile.list(page.extraField("aliases"))
        revision = String(MemoryVault.sha256Hex(data).prefix(16))
        body = page.body
        self.sourcePath = sourcePath
        isSummary = parts.count == 1
        var date = page.metadata.updatedAt
        switch (parts.count, parts.first ?? "") {
        case (1, _):
            let isUser = stem == "USER"
            blockID = isUser ? "aside-user" : "aside-memory"
            kind = isUser ? .preference : .note
            scope = .global
            area = .global
        case (2, "sites"):
            let host = page.aliasHosts.first ?? (stem.contains(".") ? stem.lowercased() : nil)
            let domain = host.flatMap(MemoryNotePath.slug) ?? slug
            blockID = "aside-site-\(idSlug)"
            kind = .playbook
            scope = .site(origin: nil, host: host ?? domain)
            area = .site(domain: domain)
        case (2, "projects"):
            blockID = "aside-project-\(idSlug)"
            kind = .convention
            scope = .project(slug: slug, path: nil)
            area = .project(slug: slug)
        case (2, "agent"):
            blockID = "aside-rule-\(idSlug)"
            kind = .rule
            scope = .global
            area = .rules
        case (3, "routines") where MemoryNotePath.isSafeSegment(parts[1]) && stem == "MEMORY":
            blockID = "aside-routine-\(MemoryNotePath.slug(parts[1]).map(Self.blockSlug) ?? "routine")"
            kind = .note
            scope = .routine(id: parts[1])
            area = .routine(id: parts[1])
        case (2, "episodic"):
            guard let day = try? Date("\(stem)T12:00:00Z", strategy: .iso8601) else { return nil }
            date = day
            blockID = "aside-episode-\(idSlug)"
            kind = .episode
            scope = .global
            area = .episodic(month: String(stem.prefix(7)))
        default:
            return nil
        }
        guard MemoryBlockParser.isValidBlockID(blockID) else { return nil }
        updatedAt = date
        title = declaredTitle ?? page.title
    }

    /// `slug` as block IDs allow it, without dots: `www.overleaf.com` keys as `www-overleaf-com`, while the scope
    /// and destination keep the real host.
    private static func blockSlug(_ slug: String) -> String {
        slug.replacingOccurrences(of: "[.-]+", with: "-", options: .regularExpression)
    }
}
