import Foundation
import SwiftUI

// MARK: - Types

struct OrbitAskHandoffEndpoint: Equatable, Sendable {
    let providerID: String?
    let label: String
}

// MARK: - Context Handoff Row

/// T3 Code-matching inline context handoff divider (`⇄ Context handoff [Icon] Model → [Icon] Model`).
struct OrbitAskHandoffRow: View {
    // MARK: - Variables

    let from: OrbitAskHandoffEndpoint
    let to: OrbitAskHandoffEndpoint
    var isPending: Bool = false
    var hairlineColor: Color = Color.primary.opacity(0.10)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(hairlineColor)
                .frame(height: 0.5)

            HStack(spacing: 6) {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, alignment: .center)

                Text(isPending ? "Context handoff pending" : "Context handoff")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                endpointChip(from)

                Image(systemName: "arrow.right")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)

                endpointChip(to)

                Spacer(minLength: 0)
            }
            .frame(minHeight: 24)
            .padding(.vertical, 4)
            .opacity(isPending ? 0.85 : 1)
            .help(Text(verbatim: "\(from.label) → \(to.label)"))
        }
    }

    // MARK: - Actions - Transitions

    @MainActor
    static func transition(
        from prevTurn: BrowserAskTurn,
        to nextTurn: BrowserAskTurn,
        fallbackProviderID: String?,
        ask: AskSessionStore
    ) -> (from: OrbitAskHandoffEndpoint, to: OrbitAskHandoffEndpoint)? {
        let prevPID = prevTurn.providerID
        let nextPID = nextTurn.providerID
        let providerChanged =
            prevPID != nil && nextPID != nil
            && OrbitProviderIcon.canonicalID(for: prevPID) != OrbitProviderIcon.canonicalID(for: nextPID)

        let prevMID = normalizedID(prevTurn.modelID)
        let nextMID = normalizedID(nextTurn.modelID)
        let modelChanged = prevMID != nil && nextMID != nil && prevMID != nextMID
        guard providerChanged || modelChanged else { return nil }

        let resolvedPrevPID = prevPID ?? fallbackProviderID
        let resolvedNextPID = nextPID ?? fallbackProviderID
        return (
            from: endpoint(providerID: resolvedPrevPID, modelID: prevMID, modelTitle: prevTurn.modelTitle, ask: ask),
            to: endpoint(providerID: resolvedNextPID, modelID: nextMID, modelTitle: nextTurn.modelTitle, ask: ask)
        )
    }

    @MainActor
    static func pendingTransition(
        for thread: BrowserAskThread,
        ask: AskSessionStore
    ) -> (from: OrbitAskHandoffEndpoint, to: OrbitAskHandoffEndpoint)? {
        guard !thread.turns.isEmpty, !thread.isRunning, let lastTurn = thread.turns.last else { return nil }
        let selectedPID = thread.providerID ?? ask.defaultProviderID
        let lastPID = lastTurn.providerID
        let providerChanged =
            selectedPID != nil && lastPID != nil
            && OrbitProviderIcon.canonicalID(for: selectedPID) != OrbitProviderIcon.canonicalID(for: lastPID)

        let selectedMID = normalizedID(thread.modelID ?? ask.defaultModelID)
        let lastMID = normalizedID(lastTurn.modelID)
        let modelChanged = selectedMID != nil && lastMID != nil && selectedMID != lastMID
        guard providerChanged || modelChanged else { return nil }

        let resolvedPrevPID = lastPID ?? selectedPID
        let resolvedNextPID = selectedPID ?? lastPID
        let selectedProvider = ask.provider(resolvedNextPID)
        let selectedModelTitle =
            selectedProvider?.models.first(where: { normalizedID($0.id) == selectedMID })?.title
            ?? selectedProvider?.defaultModel?.title
        return (
            from: endpoint(providerID: resolvedPrevPID, modelID: lastMID, modelTitle: lastTurn.modelTitle, ask: ask),
            to: endpoint(providerID: resolvedNextPID, modelID: selectedMID, modelTitle: selectedModelTitle, ask: ask)
        )
    }

    @MainActor
    static func endpoint(
        providerID: String?,
        modelID: String? = nil,
        modelTitle: String?,
        ask: AskSessionStore
    ) -> OrbitAskHandoffEndpoint {
        let provider = ask.provider(providerID)
        let trimmedTitle = modelTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let matchedTitle =
            modelID.flatMap { id in provider?.models.first(where: { normalizedID($0.id) == id })?.title }
            ?? trimmedTitle.flatMap { raw in
                provider?.models.first(where: { normalizedID($0.id) == normalizedID(raw) })?.title
                    ?? (raw.isEmpty ? nil : raw)
            }
            ?? modelID
        let fallback = provider?.title ?? providerID ?? String(localized: "Model")
        return OrbitAskHandoffEndpoint(
            providerID: providerID,
            label: conciseModelLabel(matchedTitle ?? fallback)
        )
    }

    static func conciseModelLabel(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return raw }
        var text = trimmed
        let isGemini = text.lowercased().hasPrefix("gemini ")
        for prefix in ["anthropic ", "openai ", "google ", "claude ", "gemini ", "gpt-", "gpt "] {
            if text.lowercased().hasPrefix(prefix) {
                let candidate = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                if !candidate.isEmpty {
                    text = candidate
                    break
                }
            }
        }
        if isGemini, let regex = try? NSRegularExpression(pattern: #"^[0-9]+(?:\.[0-9]+)?\s+(?=[A-Za-z])"#) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            let stripped = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
                .trimmingCharacters(in: .whitespaces)
            if !stripped.isEmpty {
                text = stripped
            }
        }
        return text
    }

    private static func normalizedID(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed.lowercased()
    }

    // MARK: - Actions - Rendering

    private func endpointChip(_ endpoint: OrbitAskHandoffEndpoint) -> some View {
        HStack(spacing: 5) {
            OrbitProviderIcon(providerID: endpoint.providerID, size: 14)
            Text(verbatim: endpoint.label)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(providerTint(endpoint.providerID))
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private func providerTint(_ providerID: String?) -> Color {
        switch OrbitProviderIcon.canonicalID(for: providerID) {
        case "claude":
            Color(red: 0xD9 / 255.0, green: 0x77 / 255.0, blue: 0x57 / 255.0)
        case "antigravity":
            Color(red: 0x5B / 255.0, green: 0x87 / 255.0, blue: 0xBF / 255.0)
        default:
            Color.primary.opacity(0.85)
        }
    }
}

// MARK: - Tool Work Summary

/// Human-readable tool labels, SF Symbols, summary grouping, and detail scrubbing
/// shared across macOS and iOS Ask timelines.
struct OrbitAskWorkSummary: Equatable, Sendable {
    // MARK: - Static Variables

    private static let thoughtHeadingRegex = try? NSRegularExpression(
        pattern: #"^\s*\*\*([^*\r\n]+)\*\*[ \t]*(?:\r?\n|$)"#
    )

    private static let exactTools: [String: ToolMeta] = [
        "focus": ToolMeta(category: .browser, done: "Focused tab", active: "Focusing tab"),
        "tabs": ToolMeta(category: .browser, done: "Listed tabs", active: "Listing tabs"),
        "close": ToolMeta(category: .browser, done: "Closed tab", active: "Closing tab"),
        "navigate": ToolMeta(category: .browser, done: "Navigated", active: "Navigating"),
        "console": ToolMeta(category: .browser, done: "Checked console", active: "Checking console"),
        "network": ToolMeta(category: .browser, done: "Checked network", active: "Checking network"),
        "spaces": ToolMeta(category: .browser, done: "Checked spaces", active: "Checking spaces"),
        "fetch": ToolMeta(category: .browser, done: "Fetched page", active: "Fetching page"),
        "open": ToolMeta(category: .browser, done: "Opened tab", active: "Opening tab"),
        "search": ToolMeta(category: .search, done: "Searched web", active: "Searching web"),
        "snapshot": ToolMeta(category: .browser, done: "Inspected page", active: "Inspecting page"),
        "browser_read": ToolMeta(category: .browser, done: "Read page", active: "Reading page"),
        "act": ToolMeta(category: .browser, done: "Interacted with page", active: "Interacting with page"),
        "batch": ToolMeta(category: .browser, done: "Interacted with page", active: "Interacting with page"),
        "repl": ToolMeta(category: .browser, done: "Ran page script", active: "Running page script"),
        "evaluate": ToolMeta(category: .browser, done: "Ran page script", active: "Running page script"),
        "screenshot": ToolMeta(category: .browser, done: "Captured screenshot", active: "Capturing screenshot"),
        "read": ToolMeta(category: .read, done: "Read file", active: "Reading"),
        "workspace_read": ToolMeta(category: .read, done: "Read file", active: "Reading"),
        "write": ToolMeta(category: .edit, done: "Edited file", active: "Editing"),
        "edit": ToolMeta(category: .edit, done: "Edited file", active: "Editing"),
        "workspace_write": ToolMeta(category: .edit, done: "Edited file", active: "Editing"),
        "workspace_edit": ToolMeta(category: .edit, done: "Edited file", active: "Editing"),
        "workspace_list": ToolMeta(category: .other, done: "Listed files", active: "Listing files"),
        "locate": ToolMeta(category: .other, done: "Listed files", active: "Listing files"),
        "curl": ToolMeta(category: .command, done: "Ran command", active: "Running"),
        "bash": ToolMeta(category: .command, done: "Ran command", active: "Running"),
        "shell": ToolMeta(category: .command, done: "Ran command", active: "Running"),
        "run": ToolMeta(category: .command, done: "Ran command", active: "Running"),
        "exec": ToolMeta(category: .command, done: "Ran command", active: "Running"),
        "terminal": ToolMeta(category: .command, done: "Ran command", active: "Running"),
    ]

    // MARK: - Types

    enum Category: Int, CaseIterable, Sendable {
        case command = 0
        case edit = 1
        case read = 2
        case search = 3
        case browser = 4
        case other = 5

        var symbol: String {
            switch self {
            case .command: "terminal"
            case .edit: "square.and.pencil"
            case .read: "eye"
            case .search: "magnifyingglass"
            case .browser: "globe"
            case .other: "wrench"
            }
        }

        func clause(count: Int) -> String {
            switch self {
            case .command: count == 1 ? "ran 1 command" : "ran \(count) commands"
            case .edit: count == 1 ? "edited 1 file" : "edited \(count) files"
            case .read: count == 1 ? "read 1 file" : "read \(count) files"
            case .search: count == 1 ? "searched the web" : "ran \(count) web searches"
            case .browser: count == 1 ? "ran 1 browser action" : "ran \(count) browser actions"
            case .other: count == 1 ? "performed 1 other action" : "performed \(count) other actions"
            }
        }
    }

    private struct ToolMeta: Sendable {
        let category: Category
        let done: String
        let active: String
    }

    // MARK: - Variables

    let text: String
    let symbol: String

    // MARK: - Actions - Classification

    static func normalizedToolName(_ toolName: String) -> String {
        let trimmed = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.hasPrefix("ohm/") ? String(trimmed.dropFirst(4)) : trimmed
    }

    static func category(for toolName: String) -> Category {
        resolveMeta(for: toolName).category
    }

    static func actionLabel(for toolName: String) -> String {
        resolveMeta(for: toolName).done
    }

    static func activeActionLabel(for toolName: String) -> String {
        resolveMeta(for: toolName).active
    }

    static func symbol(for toolName: String) -> String {
        let name = normalizedToolName(toolName)
        if name == "workspace_list" || name == "locate" {
            return "magnifyingglass"
        }
        return resolveMeta(for: toolName).category.symbol
    }

    static func scrubbedDetail(for step: BrowserAskStep) -> String? {
        guard let raw = step.detail?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let lowerDetail = raw.lowercased()
        let lowerTool = step.toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normTool = normalizedToolName(step.toolName)
        if lowerDetail == lowerTool || lowerDetail == "ohm/\(lowerTool)" || lowerDetail == normTool
            || lowerDetail == "ohm/\(normTool)"
        {
            return nil
        }
        // Hide internal agent scratch/output paths (e.g. Antigravity `.system_generated` dumps).
        if ["/.system_generated/", "/antigravity-acp/brain/", "/antigravity-cli/brain/", "/ohm-codex-"]
            .contains(where: { lowerDetail.contains($0) })
        {
            return nil
        }
        return raw
    }

    static func describe(steps: [BrowserAskStep]) -> OrbitAskWorkSummary? {
        guard !steps.isEmpty else { return nil }
        var counts: [Category: Int] = [:]
        for step in steps {
            counts[category(for: step.toolName), default: 0] += 1
        }

        let explicitOther = counts[.other] ?? 0
        let sortedPrimary = Category.allCases
            .filter { $0 != .other && (counts[$0] ?? 0) > 0 }
            .sorted { lhs, rhs in
                let lc = counts[lhs] ?? 0
                let rc = counts[rhs] ?? 0
                return lc != rc ? lc > rc : lhs.rawValue < rhs.rawValue
            }

        let leading = Array(sortedPrimary.prefix(2))
        let overflowCount = sortedPrimary.dropFirst(2).reduce(0) { $0 + (counts[$1] ?? 0) }
        let otherCount = explicitOther + overflowCount

        guard !leading.isEmpty else {
            let text = otherCount == 1 ? "Performed 1 action" : "Performed \(otherCount) actions"
            return OrbitAskWorkSummary(text: text, symbol: "wrench")
        }

        var clauses = leading.map { $0.clause(count: counts[$0] ?? 0) }
        if otherCount > 0 {
            clauses.append(Category.other.clause(count: otherCount))
        }

        let joined: String
        switch clauses.count {
        case 1: joined = clauses[0]
        case 2: joined = "\(clauses[0]) and \(clauses[1])"
        default: joined = clauses.dropLast().joined(separator: ", ") + ", and " + clauses[clauses.count - 1]
        }
        let summarySymbol =
            (leading.count > 1 || otherCount > 0)
            ? "hammer"
            : (leading[0] == .search ? "globe" : leading[0].symbol)
        return OrbitAskWorkSummary(text: joined.prefix(1).uppercased() + joined.dropFirst(), symbol: summarySymbol)
    }

    static func liveThoughtLine(from reasoning: String) -> String {
        let blocks = reasoning.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        // Show the most recent thought block/heading rather than staying stuck on the first sentence.
        guard let latest = blocks.last else { return "" }
        let line: String
        if let regex = thoughtHeadingRegex,
            let match = regex.firstMatch(
                in: latest, options: [], range: NSRange(latest.startIndex..<latest.endIndex, in: latest)),
            let range = Range(match.range(at: 1), in: latest)
        {
            line = String(latest[range])
        } else {
            line = latest
        }
        return line.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func resolveMeta(for toolName: String) -> ToolMeta {
        let name = normalizedToolName(toolName)
        if let exact = exactTools[name] {
            return exact
        }
        if name.hasPrefix("browser_") {
            let base = String(name.dropFirst(8))
            if base != "read", let entry = exactTools[base], entry.category == .browser || entry.category == .search {
                return entry
            }
        }
        let tokens = Set(name.split { $0 == "_" || $0 == "-" || $0 == "/" || $0 == " " }.map(String.init))
        if !tokens.isDisjoint(with: ["curl", "bash", "shell", "run", "exec", "terminal"]) {
            return ToolMeta(category: .command, done: "Ran command", active: "Running")
        }
        if !tokens.isDisjoint(with: ["write", "edit"]) {
            return ToolMeta(category: .edit, done: "Edited file", active: "Editing")
        }
        if (tokens.contains("workspace") && tokens.contains("list")) || tokens.contains("locate") {
            return ToolMeta(category: .other, done: "Listed files", active: "Listing files")
        }
        if tokens.contains("browser") && tokens.contains("read") {
            return ToolMeta(category: .browser, done: "Read page", active: "Reading page")
        }
        if (tokens.contains("workspace") && tokens.contains("read"))
            || (tokens.contains("read") && !tokens.contains("browser"))
            || (name.hasPrefix("file ") && name.contains("/"))
        {
            return ToolMeta(category: .read, done: "Read file", active: "Reading")
        }
        if !tokens.isDisjoint(with: ["search", "web"]) {
            return ToolMeta(category: .search, done: "Searched web", active: "Searching web")
        }
        if tokens.contains("fetch") {
            return ToolMeta(category: .browser, done: "Fetched page", active: "Fetching page")
        }
        if tokens.contains("open") { return ToolMeta(category: .browser, done: "Opened tab", active: "Opening tab") }
        if tokens.contains("snapshot") {
            return ToolMeta(category: .browser, done: "Inspected page", active: "Inspecting page")
        }
        if tokens.contains("screenshot") {
            return ToolMeta(category: .browser, done: "Captured screenshot", active: "Capturing screenshot")
        }
        if tokens.contains("focus") { return ToolMeta(category: .browser, done: "Focused tab", active: "Focusing tab") }
        if tokens.contains("navigate") { return ToolMeta(category: .browser, done: "Navigated", active: "Navigating") }
        if !tokens.isDisjoint(with: ["act", "batch"]) {
            return ToolMeta(category: .browser, done: "Interacted with page", active: "Interacting with page")
        }
        if !tokens.isDisjoint(with: ["repl", "evaluate"]) {
            return ToolMeta(category: .browser, done: "Ran page script", active: "Running page script")
        }
        if tokens.contains("memory") {
            return ToolMeta(category: .other, done: "Checked memory", active: "Checking memory")
        }
        let humanized = name.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        let label = humanized.first.map { $0.uppercased() + humanized.dropFirst() } ?? toolName
        let category: Category = tokens.contains("browser") ? .browser : .other
        return ToolMeta(category: category, done: label, active: label)
    }
}

// MARK: - Activity Shimmer & Thinking Pulse

/// Left-to-right foreground highlight shimmer matching T3 Code's active thinking & tool rows.
struct OrbitActivityShimmer<Content: View>: View {
    // MARK: - Variables

    var active: Bool = true
    let reduceMotion: Bool
    @ViewBuilder let content: () -> Content
    @State private var phase: CGFloat = -0.45

    var body: some View {
        if active && !reduceMotion {
            content()
                .foregroundStyle(.secondary)
                .overlay {
                    content()
                        .foregroundStyle(.primary)
                        .mask {
                            GeometryReader { geo in
                                let band = max(48, geo.size.width * 0.38)
                                LinearGradient(
                                    colors: [.clear, .white, .clear],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                                .frame(width: band)
                                .offset(x: phase * (geo.size.width + band) - band * 0.5)
                            }
                        }
                }
                .onAppear {
                    phase = -0.45
                    withAnimation(.linear(duration: 2.0).repeatForever(autoreverses: false)) {
                        phase = 1.15
                    }
                }
        } else {
            content()
                .foregroundStyle(active ? Color.primary.opacity(0.82) : Color.secondary)
        }
    }
}

struct OrbitAskThinkingPulseRow: View {
    // MARK: - Variables

    let reduceMotion: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "brain")
                .font(.system(size: 13.5))
                .foregroundStyle(.secondary)
                .frame(width: 24, alignment: .center)
            OrbitActivityShimmer(active: true, reduceMotion: reduceMotion) {
                Text("Thinking")
                    .font(.system(size: 13))
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 22)
    }
}
