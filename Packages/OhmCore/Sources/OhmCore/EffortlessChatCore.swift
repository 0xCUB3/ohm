import Foundation

// MARK: - Automatic Zero-Friction Context Grounding

public struct AutoGroundedContext: Equatable, Sendable {
    /// True when the active page's DOM/text should be included automatically without user toggles.
    public let includeActivePage: Bool
    /// Additional non-private tabs automatically matched from the user's natural phrasing (capped at 4).
    public let autoAttachedTabIDs: [UUID]
    /// Human-readable short summary of what was grounded (e.g. "Stripe Docs + PR #42").
    public let summaryLabel: String?

    public init(includeActivePage: Bool, autoAttachedTabIDs: [UUID], summaryLabel: String? = nil) {
        self.includeActivePage = includeActivePage
        self.autoAttachedTabIDs = autoAttachedTabIDs
        self.summaryLabel = summaryLabel
    }
}

public enum AutoContextGrounder {
    public static let maxAutoAttachedTabs = 4

    private static let stopTokens: Set<String> = [
        "the", "and", "for", "with", "this", "that", "from", "into", "about", "what", "when", "where",
        "which", "their", "there", "these", "those", "have", "does", "make", "open", "page", "tabs",
        "site", "compare", "check", "summarize", "explain", "show", "find", "tell", "give", "help",
        "please", "could", "would", "should", "using", "between", "against", "across", "current"
    ]

    private static let explicitPageSignals: [String] = [
        "this page", "this site", "this article", "this doc", "this pr", "this pull request",
        "this thread", "this repo", "this tab", "this video", "this paper", "this post",
        "on screen", "on this", "here", "summarize", "tldr", "tl;dr", "translate",
        "key links", "what does it say", "what's on", "whats on", "read this", "watch this"
    ]

    private static let allTabsSignals: [String] = [
        "all open tabs", "all my tabs", "my open tabs", "these tabs", "open tabs", "every open tab",
        "across my tabs", "compare my tabs", "summarize my tabs"
    ]

    private static let splitSignals: [String] = [
        "both tabs", "both pages", "both panes", "side by side", "split view", "other pane", "left pane", "right pane", "compare both"
    ]

    private static let pureGeneralPrefixes: [String] = [
        "write a ", "write me ", "generate a ", "implement ", "draft an email", "compose ",
        "explain how ", "what is a ", "what's the difference between ", "difference between ",
        "convert ", "calculate ", "solve ", "refactor ", "brainstorm ", "compare sqlite", "compare postgres"
    ]

    /// Infers the right page and multi-tab context from natural phrasing with zero manual toggles.
    /// Structurally excludes all Private Space tabs and blank tabs.
    public static func ground(
        prompt: String,
        activeTab: BrowserTab?,
        activeSpaceIsPrivate: Bool,
        companionSplitTab: BrowserTab?,
        openNonPrivateTabs: [BrowserTab],
        explicitAttachedTabIDs: Set<UUID>,
        userForcedGeneralMode: Bool = false
    ) -> AutoGroundedContext {
        guard !activeSpaceIsPrivate else {
            return AutoGroundedContext(includeActivePage: false, autoAttachedTabIDs: [], summaryLabel: nil)
        }

        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let activeHasWebPage = activeTab.map {
            let u = $0.urlString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return u.hasPrefix("http://") || u.hasPrefix("https://")
        } ?? false

        var matchedTabs: [BrowserTab] = []
        var seenIDs = explicitAttachedTabIDs
        if let activeID = activeTab?.id { seenIDs.insert(activeID) }

        func appendTab(_ tab: BrowserTab) {
            guard matchedTabs.count < maxAutoAttachedTabs,
                  !seenIDs.contains(tab.id),
                  tab.archivedAt == nil,
                  tab.urlString.lowercased().hasPrefix("http") else { return }
            seenIDs.insert(tab.id)
            matchedTabs.append(tab)
        }

        // 1. Companion split pane if prompt mentions comparing / both panes.
        if let companion = companionSplitTab,
           splitSignals.contains(where: { lower.contains($0) }) || lower.contains("compare") {
            appendTab(companion)
        }

        // 2. "all my open tabs" / "summarize my tabs" -> attach recent non-private tabs in this Space.
        if allTabsSignals.contains(where: { lower.contains($0) }) {
            let sorted = openNonPrivateTabs.sorted { $0.lastActiveAt > $1.lastActiveAt }
            for tab in sorted {
                appendTab(tab)
            }
        } else {
            // 3. Natural reference to a specific open tab by host, title keyword, or whyOpened provenance.
            let promptTokens = tokenize(lower)
            if !promptTokens.isEmpty {
                var scored: [(score: Int, tab: BrowserTab)] = []
                for tab in openNonPrivateTabs where !seenIDs.contains(tab.id) && tab.archivedAt == nil {
                    let hostStem = tab.hostDisplay
                        .lowercased()
                        .replacingOccurrences(of: "www.", with: "")
                        .split(separator: ".")
                        .first
                        .map(String.init) ?? ""
                    var score = 0
                    if hostStem.count >= 3 && promptTokens.contains(hostStem) {
                        score += 5
                    }
                    let titleTokens = tokenize(tab.title.lowercased())
                    let sharedTitle = promptTokens.intersection(titleTokens)
                    score += sharedTitle.count * 2
                    if let why = tab.whyOpened?.lowercased(), !why.isEmpty {
                        let sharedWhy = promptTokens.intersection(tokenize(why))
                        score += sharedWhy.count * 2
                    }
                    if score >= 4 {
                        scored.append((score, tab))
                    }
                }
                for item in scored.sorted(by: { $0.score > $1.score }) {
                    appendTab(item.tab)
                }
            }
        }

        // Decide whether to include the active page automatically.
        let includeActive: Bool
        if userForcedGeneralMode || !activeHasWebPage {
            includeActive = false
        } else if explicitPageSignals.contains(where: { lower.contains($0) }) || !matchedTabs.isEmpty {
            includeActive = true
        } else if pureGeneralPrefixes.contains(where: { lower.hasPrefix($0) }) {
            // Pure general coding/writing/concept question with no reference to the active page's host/title.
            let activeHostStem = activeTab?.hostDisplay
                .lowercased()
                .replacingOccurrences(of: "www.", with: "")
                .split(separator: ".")
                .first
                .map(String.init) ?? ""
            let mentionsActive = (activeHostStem.count >= 3 && lower.contains(activeHostStem))
                || !tokenize(lower).intersection(tokenize((activeTab?.title ?? "").lowercased())).isEmpty
            includeActive = mentionsActive
        } else {
            // Default on an active web page: stay grounded on the page unless clearly pure general.
            includeActive = true
        }

        let summary: String?
        if matchedTabs.isEmpty {
            summary = nil
        } else {
            let names = matchedTabs.prefix(2).map { $0.title.isEmpty ? $0.hostDisplay : $0.title }
            let extra = matchedTabs.count > 2 ? " +\(matchedTabs.count - 2)" : ""
            summary = names.joined(separator: " + ") + extra
        }

        return AutoGroundedContext(
            includeActivePage: includeActive,
            autoAttachedTabIDs: matchedTabs.map(\.id),
            summaryLabel: summary
        )
    }

    private static func tokenize(_ text: String) -> Set<String> {
        let parts = text.split { !$0.isLetter && !$0.isNumber }
        var out: Set<String> = []
        for part in parts {
            let s = String(part)
            if s.count >= 3 && !stopTokens.contains(s) {
                out.insert(s)
            }
        }
        return out
    }
}

// MARK: - Zero-Latency Direct Browser Chat Intent Router

public enum DirectBrowserIntent: Equatable, Sendable {
    case toggleReader(enable: Bool?)
    case toggleShields
    case toggleMute
    case toggleSplit
    case archiveStaleTabs
    case hibernateIdleTabs
    case undoLastAgentAction
    case openRoutines
    case linkDevice
    case switchSpace(nameQuery: String)
    case sendActiveTabToDevice(deviceQuery: String)
    case createRoutine(RoutineDraftSuggestion)
}

/// Recognizes unambiguous, single-step Ohm browser commands typed naturally into chat so they
/// execute instantaneously (0 ms, works offline) while complex or multi-step prompts flow untouched
/// to the full agent harness (which also has browser-control MCP tools).
public enum BrowserChatActionRouter {
    public static func match(_ raw: String, linkedDeviceNames: [String] = [], spaceNames: [String] = []) -> DirectBrowserIntent? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 140 else { return nil }
        // Don't hijack multi-sentence / multi-step compound prompts ("open X and then ...").
        let lower = trimmed.lowercased()
        let cleaned = lower.trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))

        // 1. Direct natural-language routine creation ("/routine ..." or "Every morning at 8am ...").
        if let suggestion = RoutinePromptParser.detect(in: trimmed) {
            return .createRoutine(suggestion)
        }

        // Skip compound instructions joined by " and " / " then " so the full agent handles multi-step chains.
        if cleaned.contains(" and ") || cleaned.contains(" then ") {
            return nil
        }

        // 2. Reader mode
        if cleaned == "reader mode" || cleaned == "reader" || cleaned == "open reader" || cleaned == "turn on reader mode" || cleaned == "switch to reader mode" || cleaned == "enable reader mode" {
            return .toggleReader(enable: true)
        }
        if cleaned == "exit reader" || cleaned == "exit reader mode" || cleaned == "close reader" || cleaned == "turn off reader mode" {
            return .toggleReader(enable: false)
        }

        // 3. Shields / Mute / Split / Cleanup / Undo / Routines / Device linking
        if cleaned == "toggle shields" || cleaned == "disable shields" || cleaned == "enable shields" || cleaned == "turn off shields" || cleaned == "turn on shields" {
            return .toggleShields
        }
        if cleaned == "mute" || cleaned == "mute tab" || cleaned == "mute this tab" || cleaned == "unmute" || cleaned == "unmute tab" || cleaned == "unmute this tab" {
            return .toggleMute
        }
        if cleaned == "split view" || cleaned == "open split view" || cleaned == "toggle split view" || cleaned == "close split view" {
            return .toggleSplit
        }
        if cleaned == "archive stale tabs" || cleaned == "clean up old tabs" || cleaned == "clean up stale tabs" || cleaned == "tidy my tabs" || cleaned == "archive old tabs" {
            return .archiveStaleTabs
        }
        if cleaned == "hibernate idle tabs" || cleaned == "free memory" || cleaned == "reclaim memory" {
            return .hibernateIdleTabs
        }
        if cleaned == "undo" || cleaned == "undo that" || cleaned == "undo last action" || cleaned == "revert that" {
            return .undoLastAgentAction
        }
        if cleaned == "routines" || cleaned == "show routines" || cleaned == "open routines" || cleaned == "my routines" {
            return .openRoutines
        }
        if cleaned == "link device" || cleaned == "link a device" || cleaned == "pair iphone" || cleaned == "pair a device" || cleaned == "link my iphone" || cleaned == "link my mac" {
            return .linkDevice
        }

        // 4. "send this tab to <device>" / "open this on <device>"
        for prefix in ["send this tab to ", "send tab to ", "send this to ", "open this on ", "handoff to "] {
            if cleaned.hasPrefix(prefix) {
                let target = String(cleaned.dropFirst(prefix.count))
                    .replacingOccurrences(of: "my ", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !target.isEmpty,
                   linkedDeviceNames.isEmpty || linkedDeviceNames.contains(where: { $0.lowercased().contains(target) || target.contains($0.lowercased()) }) {
                    return .sendActiveTabToDevice(deviceQuery: target)
                }
            }
        }

        // 5. "switch to <space> space" / "go to <space> space"
        for prefix in ["switch to ", "go to ", "open "] {
            if cleaned.hasPrefix(prefix) && cleaned.hasSuffix(" space") {
                let middle = String(cleaned.dropFirst(prefix.count).dropLast(" space".count))
                    .replacingOccurrences(of: "my ", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !middle.isEmpty && middle != "private",
                   spaceNames.isEmpty || spaceNames.contains(where: { $0.lowercased() == middle || $0.lowercased().contains(middle) }) {
                    return .switchSpace(nameQuery: middle)
                }
            }
        }

        return nil
    }
}
