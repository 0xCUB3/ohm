import SwiftUI

/// Quiet host switcher rendered ONLY when at least one linked Mac is online via Device Link.
struct OrbitAskHostMenu: View {
    // MARK: - Variables

    let ask: AskSessionStore
    let selectedHostID: UUID?
    var isDisabled: Bool = false
    let onSelect: (UUID?) -> Void

    private var selectedHost: BrowserAskHost? {
        ask.hosts.first { $0.id == selectedHostID } ?? ask.hosts.first
    }

    // MARK: - Body

    var body: some View {
        Menu {
            ForEach(ask.hosts) { candidate in
                Button {
                    onSelect(candidate.id)
                } label: {
                    Label(
                        candidate.isLocal
                            ? candidate.name : "\(candidate.name)\(candidate.isReachable ? "" : " (Offline)")",
                        systemImage: candidate.id == selectedHost?.id ? "checkmark" : candidate.symbol
                    )
                }
                .disabled(!candidate.isReachable && candidate.id != selectedHost?.id)
            }
            .labelStyle(.titleAndIcon)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: selectedHost?.symbol ?? "desktopcomputer").font(.system(size: 10.5))
                Text(verbatim: selectedHost?.name ?? "This Mac").font(.system(size: 11.5)).lineLimit(1)
            }
            .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(isDisabled)
    }
}

// MARK: - Hybrid New Tab Omnibox Routing

enum OrbitNewTabOmniboxRouter {
    // MARK: - Static Variables

    private static let maxSearchOnlyLength = 80
    private static let askLeadWords: Set<String> = [
        "what", "whats", "what's", "why", "how", "who", "when", "where", "which",
        "can", "could", "would", "should", "is", "are", "do", "does", "did",
        "explain", "summarize", "compare", "write", "draft", "make", "create",
        "build", "chart", "plot", "graph", "help", "find", "show", "tell",
        "give", "list", "analyze", "debug", "fix", "check", "translate", "rewrite",
    ]

    // MARK: - Actions

    static func isCommandQuery(_ query: String) -> Bool {
        query.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(">")
    }

    static func looksLikeAddress(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return false }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://")
            || lower == "localhost" || lower.hasPrefix("localhost:") || lower.hasPrefix("localhost/")
            || lower.hasPrefix("127.0.0.1")
        {
            return true
        }
        guard trimmed.contains("."), !trimmed.hasPrefix("."), !trimmed.hasSuffix("."), !trimmed.contains("..") else {
            return false
        }
        let hostAndPort = trimmed.split(separator: "/", maxSplits: 1).first.map(String.init) ?? trimmed
        let host = hostAndPort.split(separator: ":", maxSplits: 1).first.map(String.init) ?? hostAndPort
        let tld = host.split(separator: ".").last.map(String.init) ?? ""
        return tld.count >= 2 && tld.allSatisfy(\.isLetter)
    }

    /// Single source of truth for whether remote OpenSearch suggestions may be queried.
    /// Ambiguous or default-mode drafts never leave the device: remote suggestions require
    /// explicit Search mode (`override == false`), a non-private Space, no Ask context,
    /// single-line input, and core permission.
    static func shouldFetchRemoteSuggestions(
        prompt: String,
        hasAskContext: Bool,
        override: Bool?,
        isPrivateSpace: Bool,
        coreAllowsSuggestions: Bool = true
    ) -> Bool {
        guard override == false, !isPrivateSpace, !hasAskContext, coreAllowsSuggestions else { return false }
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isCommandQuery(trimmed), !trimmed.contains(where: \.isNewline),
            trimmed.count <= maxSearchOnlyLength, !looksLikeAddress(trimmed)
        else { return false }
        return true
    }

    /// Computes whether Return routes to Ask by default purely from the prompt, attached
    /// context, and explicit mode override so async suggestions never shift the Return target.
    static func prefersAskByDefault(prompt: String, hasAskContext: Bool, override: Bool?) -> Bool {
        if isCommandQuery(prompt) { return false }
        if hasAskContext { return true }
        if let override { return override }
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.contains(where: \.isNewline) { return true }
        if looksLikeAddress(trimmed) { return false }
        if trimmed.count > maxSearchOnlyLength { return true }
        if trimmed.contains("?") { return true }
        let words = trimmed.split(whereSeparator: \.isWhitespace)
        if words.count >= 4 { return true }
        if words.count >= 2, let first = words.first {
            let lead = String(first).lowercased().trimmingCharacters(in: .punctuationCharacters)
            if askLeadWords.contains(lead) { return true }
        }
        return false
    }
}
