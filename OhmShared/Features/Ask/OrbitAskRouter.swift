import Foundation
import NaturalLanguage

/// Zero-System-1 hybrid router for Orbit's `⌥⌥` bar.
/// - Layer 0 (<2 ms, offline, zero API key): deterministic scoring across current page, open split
///   comparison, local git repos/folders (matching active GitHub/GitLab URL remotes, folder names,
///   top-level file stems, Space affinity, and learned user-pick memory), past Ask threads, and open tabs.
/// - Layer 1 (optional zero-key Apple on-device tie-breaker): when Layer 0's top-2 margin is ambiguous
///   (`<60%` or `<15pt` gap), `NLEmbedding.sentenceEmbedding` gently breaks ties while strictly obeying
///   the proven anti-jump lock (`!userPicked`) and `150 ms` click-after-reorder guard.
struct OrbitRouteCandidate: Identifiable, Equatable, Sendable {
    enum Target: Equatable, Sendable {
        case currentPage(title: String, host: String)
        case splitComparison(leftTitle: String, rightTitle: String)
        case localFolder(path: String, name: String)
        case pastThread(threadID: UUID, title: String)
        case openTab(tabID: UUID, title: String, host: String)

        /// Heavy repo/folder tasks run in the background by default on plain `⏎`;
        /// quick page, Split comparison, and thread questions answer inline right away.
        var defaultsToBackground: Bool {
            if case .localFolder = self { return true }
            return false
        }
    }

    let id: String
    let target: Target
    let title: String
    let subtitle: String
    let symbol: String
    /// Raw local score before softmax normalization.
    var rawScore: Double
    /// Normalized confidence percentage (`0...100`).
    var confidencePct: Int
}

struct OrbitRouteInput: Sendable {
    struct TabSummary: Sendable {
        let id: UUID
        let title: String
        let urlString: String
        let host: String
        let isActive: Bool
    }

    struct ThreadSummary: Sendable {
        let id: UUID
        let title: String
        let lastPrompt: String
        let spaceID: UUID?
        let workspacePath: String?
        let updatedAt: Date
    }

    let query: String
    let spaceID: UUID?
    let spaceName: String
    let activePageTitle: String?
    let activePageURL: String?
    let splitPaneTitles: [String]
    let openTabs: [TabSummary]
    let pastThreads: [ThreadSummary]
}

struct OrbitRouteResult: Equatable, Sendable {
    let candidates: [OrbitRouteCandidate]
    let isConfident: Bool
    let usedOnDeviceTieBreaker: Bool

    static let empty = OrbitRouteResult(candidates: [], isConfident: false, usedOnDeviceTieBreaker: false)
}

@MainActor
final class OrbitAskRouter {
    static let shared = OrbitAskRouter()

    struct IndexedFolder: Sendable {
        let path: String
        let name: String
        let remoteSlugs: [String]
        let fileStems: [String]
    }

    private var cachedFolders: [IndexedFolder]?
    private var learnedMemory: [String: String] = [:] // "spaceOrAny|token" -> candidateID
    private var hasLoadedMemory = false

    private static let deicticPageWords: Set<String> = [
        "this", "page", "here", "article", "claim", "paper", "post", "tweet",
        "summarize", "summary", "explain", "verify", "check", "true", "fact", "tldr",
    ]
    private static let compareWords: Set<String> = [
        "compare", "diff", "difference", "differences", "versus", "vs",
        "cheaper", "better", "both", "between", "tradeoff", "tradeoffs", "winner",
    ]
    nonisolated private static let stopWords: Set<String> = [
        "the", "a", "an", "to", "for", "of", "in", "on", "at", "is", "are", "was",
        "with", "and", "or", "it", "my", "me", "i", "we", "you", "can", "please", "how", "what", "why",
    ]

    private init() {}

    /// Fast heuristic determining whether an `⌥⌥` / palette query is an actionable task/question
    /// worth routing (rather than a raw URL or short navigation keyword).
    nonisolated static func looksLikeRoutableRequest(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4 else { return false }
        if trimmed.hasPrefix(">") || trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            return false
        }
        let words = trimmed.split(whereSeparator: \.isWhitespace)
        if trimmed.hasSuffix("?") { return true }
        if words.count >= 3 { return true }
        if words.count == 2, let first = words.first?.lowercased(),
           ["fix", "add", "update", "summarize", "explain", "verify", "check", "compare", "write", "refactor", "find", "debug", "build", "test", "review"].contains(first)
        {
            return true
        }
        return false
    }

    /// Synchronous Layer 0 deterministic ranking (<2 ms, zero network, zero API key).
    func routeDeterministic(_ input: OrbitRouteInput, customFolders: [IndexedFolder]? = nil) -> OrbitRouteResult {
        loadMemoryIfNeeded()
        let folders = customFolders ?? loadLocalFoldersIfNeeded()
        let tokens = Self.tokenize(input.query)
        let rawWords = Set(input.query.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        guard !tokens.isEmpty || !rawWords.isEmpty else { return .empty }

        var candidates: [OrbitRouteCandidate] = []
        let activeHost = input.activePageURL.flatMap { URL(string: $0)?.host?.lowercased() } ?? ""
        let activeRepoSlug = Self.extractRepoSlug(from: input.activePageURL)

        // 1. Current Page candidate
        if let pageTitle = input.activePageTitle, !pageTitle.isEmpty {
            var score = 1.15
            let deicticHits = rawWords.intersection(Self.deicticPageWords).count
            score += Double(deicticHits) * 1.45
            let pageTokens = Self.tokenize(pageTitle + " " + activeHost)
            let overlap = tokens.intersection(pageTokens).count
            score += Double(overlap) * 1.15
            score += memoryBoost(for: "page:active", tokens: tokens, spaceID: input.spaceID)

            candidates.append(OrbitRouteCandidate(
                id: "page:active",
                target: .currentPage(title: pageTitle, host: activeHost),
                title: pageTitle,
                subtitle: activeHost.isEmpty ? "Current page" : "Current page · \(activeHost)",
                symbol: "doc.text",
                rawScore: score,
                confidencePct: 0
            ))
        }

        // 2. Compare Open Split Panes candidate (only when 2+ split panes are visible)
        if input.splitPaneTitles.count >= 2 {
            let left = input.splitPaneTitles[0]
            let right = input.splitPaneTitles[1]
            var score = 0.65
            let cmpHits = rawWords.intersection(Self.compareWords).count
            score += Double(cmpHits) * 2.1
            if rawWords.contains("these") && (rawWords.contains("two") || cmpHits > 0) {
                score += 1.6
            }
            let splitTokens = Self.tokenize(left + " " + right)
            score += Double(tokens.intersection(splitTokens).count) * 0.65
            score += memoryBoost(for: "split:compare", tokens: tokens, spaceID: input.spaceID)

            if cmpHits > 0 || tokens.intersection(splitTokens).count >= 2 {
                candidates.append(OrbitRouteCandidate(
                    id: "split:compare",
                    target: .splitComparison(leftTitle: left, rightTitle: right),
                    title: "Compare \(left) & \(right)",
                    subtitle: "Open Split panes",
                    symbol: "rectangle.split.2x1",
                    rawScore: score,
                    confidencePct: 0
                ))
            }
        }

        // 3. Local Project Folders (git remote match + folder name + file stems + Space affinity + learned memory)
        let spaceTokens = Self.tokenize(input.spaceName)
        for folder in folders {
            let id = "folder:\(folder.path)"
            let nameTokens = Self.tokenize(folder.name)
            let stemTokens = Set(folder.fileStems.flatMap(Self.tokenize))

            let nameOverlap = tokens.intersection(nameTokens).count
            let stemOverlap = tokens.intersection(stemTokens).count
            let exactNameHit = input.query.lowercased().contains(folder.name.lowercased()) && folder.name.count >= 3
            let remoteMatch = activeRepoSlug != nil && folder.remoteSlugs.contains(where: { $0 == activeRepoSlug })
            let spaceMatch = !spaceTokens.isEmpty && !spaceTokens.intersection(nameTokens).isEmpty
            let mem = memoryBoost(for: id, tokens: tokens, spaceID: input.spaceID)

            guard exactNameHit || nameOverlap > 0 || stemOverlap > 0 || remoteMatch || mem > 0 else { continue }

            var score = 0.55
            if exactNameHit { score += 2.8 }
            score += Double(nameOverlap) * 1.75
            score += Double(min(stemOverlap, 3)) * 0.95
            if remoteMatch { score += 2.2 }
            if spaceMatch { score += 0.55 }
            score += mem

            let abbrev = Self.abbreviateHome(folder.path)
            candidates.append(OrbitRouteCandidate(
                id: id,
                target: .localFolder(path: folder.path, name: folder.name),
                title: folder.name,
                subtitle: remoteMatch ? "\(abbrev) · matches open repo" : abbrev,
                symbol: "folder",
                rawScore: score,
                confidencePct: 0
            ))
        }

        // 4. Past Ask Threads (resuming existing conversations in this Space)
        let now = Date()
        for thread in input.pastThreads.prefix(16) {
            let id = "thread:\(thread.id.uuidString)"
            let threadTokens = Self.tokenize(thread.title + " " + thread.lastPrompt)
            let overlap = tokens.intersection(threadTokens).count
            let mem = memoryBoost(for: id, tokens: tokens, spaceID: input.spaceID)
            guard overlap >= 2 || mem > 0 else { continue }

            var score = 0.35 + Double(overlap) * 0.90 + mem
            if let sID = input.spaceID, thread.spaceID == sID { score += 0.25 }
            let ageHours = max(0, now.timeIntervalSince(thread.updatedAt) / 3600)
            score += max(0, 0.30 - ageHours * 0.015)

            candidates.append(OrbitRouteCandidate(
                id: id,
                target: .pastThread(threadID: thread.id, title: thread.title),
                title: thread.title,
                subtitle: "Resume thread",
                symbol: "bubble.left",
                rawScore: score,
                confidencePct: 0
            ))
        }

        // 5. Other Open Tabs in the Space
        for tab in input.openTabs where !tab.isActive {
            let id = "tab:\(tab.id.uuidString)"
            let tabTokens = Self.tokenize(tab.title + " " + tab.host)
            let overlap = tokens.intersection(tabTokens).count
            let mem = memoryBoost(for: id, tokens: tokens, spaceID: input.spaceID)
            guard overlap > 0 || mem > 0 else { continue }

            let score = 0.55 + Double(overlap) * 1.35 + mem
            candidates.append(OrbitRouteCandidate(
                id: id,
                target: .openTab(tabID: tab.id, title: tab.title, host: tab.host),
                title: tab.title,
                subtitle: tab.host.isEmpty ? "Open tab" : "Open tab · \(tab.host)",
                symbol: "macwindow",
                rawScore: score,
                confidencePct: 0
            ))
        }

        return Self.finalize(candidates, usedTieBreaker: false)
    }

    /// Optional zero-API-key Apple on-device semantic tie-breaker using `NLEmbedding`.
    /// Runs ONLY when Layer 0 is ambiguous (`!base.isConfident`), never blocking keystrokes.
    func tieBreakOnDevice(query: String, base: OrbitRouteResult) -> OrbitRouteResult {
        guard !base.isConfident, base.candidates.count >= 2 else { return base }
        guard let embedding = NLEmbedding.sentenceEmbedding(for: .english) else { return base }

        var updated = base.candidates
        for idx in updated.indices {
            let descriptor = "\(updated[idx].title) \(updated[idx].subtitle)"
            let dist = embedding.distance(between: query, and: descriptor)
            if dist.isFinite && dist < 1.6 {
                // Convert cosine distance (`0...2`, lower = closer) into a gentle tie-breaker nudge (`0...1.2`).
                let boost = max(0, (1.25 - dist)) * 0.95
                updated[idx].rawScore += boost
            }
        }
        return Self.finalize(updated, usedTieBreaker: true)
    }

    /// Records a manual pick so future queries with similar tokens jump straight to #1.
    func recordUserPick(query: String, candidateID: String, spaceID: UUID?) {
        loadMemoryIfNeeded()
        let tokens = Self.tokenize(query)
        guard !tokens.isEmpty else { return }
        let prefix = spaceID?.uuidString ?? "any"
        for tok in tokens.prefix(6) {
            learnedMemory["\(prefix)|\(tok)"] = candidateID
        }
        saveMemory()
    }

    // MARK: - Scoring & Confidence Policy (mirrors `orbit-router-policy.proof.ts`)

    nonisolated static func finalize(_ rawCandidates: [OrbitRouteCandidate], usedTieBreaker: Bool) -> OrbitRouteResult {
        let sorted = rawCandidates.sorted { $0.rawScore > $1.rawScore }
        let top = Array(sorted.prefix(4))
        guard !top.isEmpty else { return .empty }

        // Softmax temperature calibrated so clear winners exceed 60% and ambiguous ties stay below.
        let maxScore = top[0].rawScore
        let weights = top.map { exp(($0.rawScore - maxScore) * 1.15) }
        let sum = max(0.0001, weights.reduce(0, +))

        var normalized = top
        for i in normalized.indices {
            normalized[i].confidencePct = max(1, min(99, Int((weights[i] / sum * 100.0).rounded())))
        }

        let topPct = normalized[0].confidencePct
        let secondPct = normalized.count > 1 ? normalized[1].confidencePct : 0
        // Matches proven confidence law: topPct >= 60 AND topPct >= secondPct + 15
        let isConfident = (topPct >= 60) && (topPct >= secondPct + 15)
        return OrbitRouteResult(
            candidates: normalized,
            isConfident: isConfident,
            usedOnDeviceTieBreaker: usedTieBreaker
        )
    }

    // MARK: - Local Folder Scanner (Lazy, Zero State-0 Cost)

    private func loadLocalFoldersIfNeeded() -> [IndexedFolder] {
        if let cachedFolders { return cachedFolders }
        #if os(macOS)
        let fm = FileManager.default
        let home: URL = {
            if let envHome = ProcessInfo.processInfo.environment["HOME"], !envHome.isEmpty {
                return URL(fileURLWithPath: envHome, isDirectory: true)
            }
            return fm.homeDirectoryForCurrentUser
        }()
        let roots = ["projects", "Developer", "code", "Code", "src"]
            .map { home.appendingPathComponent($0) }
            .filter { url in
                var isDir: ObjCBool = false
                return fm.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
            }

        var found: [IndexedFolder] = []
        var seenPaths: Set<String> = []
        let skipNames: Set<String> = [".git", "node_modules", ".build", "DerivedData", "target", "dist", "build", ".venv"]

        func scanDir(_ dir: URL, depth: Int) {
            guard found.count < 80 else { return }
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { return }

            for item in items {
                guard found.count < 80 else { break }
                let name = item.lastPathComponent
                guard !skipNames.contains(name) else { continue }
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: item.path, isDirectory: &isDir), isDir.boolValue else { continue }

                let resolved = item.resolvingSymlinksInPath()
                let gitDir = resolved.appendingPathComponent(".git")
                let isRepo = fm.fileExists(atPath: gitDir.path)
                if (isRepo || depth == 0) && seenPaths.insert(item.path).inserted {
                    let remoteSlugs = isRepo ? Self.readGitRemoteSlugs(gitDir: gitDir) : []
                    let stems = Self.readTopLevelStems(in: resolved)
                    found.append(IndexedFolder(path: resolved.path, name: name, remoteSlugs: remoteSlugs, fileStems: stems))
                }
                if depth < 1 {
                    scanDir(resolved, depth: depth + 1)
                }
            }
        }

        for root in roots {
            scanDir(root, depth: 0)
        }
        cachedFolders = found
        return found
        #else
        cachedFolders = []
        return []
        #endif
    }

    private static func readGitRemoteSlugs(gitDir: URL) -> [String] {
        let cfgURL = gitDir.appendingPathComponent("config")
        guard let text = try? String(contentsOf: cfgURL, encoding: .utf8) else { return [] }
        var slugs: [String] = []
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("url =") || trimmed.hasPrefix("url=") else { continue }
            if let slug = extractRepoSlug(from: trimmed) {
                slugs.append(slug)
            }
        }
        return slugs
    }

    private static func readTopLevelStems(in dir: URL) -> [String] {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return items.prefix(16).map { $0.deletingPathExtension().lastPathComponent }
    }

    nonisolated static func extractRepoSlug(from raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        let cleaned = raw
            .replacingOccurrences(of: ".git", with: "")
            .lowercased()
        let hosts = ["github.com/", "github.com:", "gitlab.com/", "gitlab.com:"]
        for marker in hosts {
            if let range = cleaned.range(of: marker) {
                let tail = cleaned[range.upperBound...]
                let parts = tail.split(separator: "/").prefix(2)
                if parts.count == 2 {
                    return "\(parts[0])/\(parts[1])"
                }
            }
        }
        return nil
    }

    nonisolated static func tokenize(_ text: String) -> Set<String> {
        let splitCamel = text.replacingOccurrences(
            of: "([a-z])([A-Z])",
            with: "$1 $2",
            options: .regularExpression
        )
        let parts = splitCamel.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { $0.count >= 2 && !stopWords.contains($0) }
        return Set(parts)
    }

    private func memoryBoost(for candidateID: String, tokens: Set<String>, spaceID: UUID?) -> Double {
        let prefix = spaceID?.uuidString ?? "any"
        var hits = 0
        for tok in tokens {
            if learnedMemory["\(prefix)|\(tok)"] == candidateID || learnedMemory["any|\(tok)"] == candidateID {
                hits += 1
            }
        }
        return Double(min(hits, 3)) * 1.1
    }

    private static func abbreviateHome(_ path: String) -> String {
        #if os(macOS)
        let realHome = FileManager.default.homeDirectoryForCurrentUser.path
        let envHome = ProcessInfo.processInfo.environment["HOME"]
        if let envHome, !envHome.isEmpty, path.hasPrefix(envHome) {
            return "~" + path.dropFirst(envHome.count)
        }
        if path.hasPrefix(realHome) {
            return "~" + path.dropFirst(realHome.count)
        }
        #endif
        return path
    }

    private var memoryFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Ohm", isDirectory: true)
            .appendingPathComponent("orbit-router-memory.json")
    }

    private func loadMemoryIfNeeded() {
        guard !hasLoadedMemory else { return }
        hasLoadedMemory = true
        guard let data = try? Data(contentsOf: memoryFileURL),
              let dict = try? JSONDecoder().decode([String: String].self, from: data)
        else { return }
        learnedMemory = dict
    }

    private func saveMemory() {
        let url = memoryFileURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(learnedMemory) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
