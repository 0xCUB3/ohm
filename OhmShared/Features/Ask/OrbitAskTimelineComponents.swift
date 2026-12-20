import Foundation
import SwiftUI

// MARK: - Types

struct OrbitAskHandoffEndpoint: Equatable, Sendable {
    let providerID: String?
    let label: String
}

// MARK: - Context Handoff Row

/// Inline context handoff divider (`⇄ Context handoff [Icon] Model → [Icon] Model`).
struct OrbitAskHandoffRow: View {
    // MARK: - Static Variables

    private static let vendorPrefixRegex = try? NSRegularExpression(
        pattern: #"^(?:anthropic|openai|google)[\s/]+"#,
        options: [.caseInsensitive]
    )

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
                    .font(.orbitAsk(13, iOS: .footnote))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, alignment: .center)

                Text(isPending ? "Context handoff pending" : "Context handoff")
                    .font(.orbitAsk(13, iOS: .footnote))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                endpointChip(from)

                Image(systemName: "arrow.right")
                    .font(.orbitAsk(10.5, iOS: .caption2))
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
        let prevPID = normalizedID(prevTurn.providerID)
        let nextPID = normalizedID(nextTurn.providerID)
        let providerChanged = prevPID != nil && nextPID != nil && prevPID != nextPID

        let prevMID = normalizedID(prevTurn.modelID)
        let nextMID = normalizedID(nextTurn.modelID)
        let modelChanged = prevMID != nil && nextMID != nil && prevMID != nextMID
        guard providerChanged || modelChanged else { return nil }

        let resolvedPrevPID = prevTurn.providerID ?? fallbackProviderID
        let resolvedNextPID = nextTurn.providerID ?? fallbackProviderID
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
        let rawSelectedPID = thread.providerID ?? ask.defaultProviderID
        let selectedPID = normalizedID(rawSelectedPID)
        let lastPID = normalizedID(lastTurn.providerID)
        let providerChanged = selectedPID != nil && lastPID != nil && selectedPID != lastPID

        let selectedMID = normalizedID(thread.modelID ?? ask.defaultModelID)
        let lastMID = normalizedID(lastTurn.modelID)
        let modelChanged = selectedMID != nil && lastMID != nil && selectedMID != lastMID
        guard providerChanged || modelChanged else { return nil }

        let resolvedPrevPID = lastTurn.providerID ?? rawSelectedPID
        let resolvedNextPID = rawSelectedPID ?? lastTurn.providerID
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

    /// Strips only redundant vendor prefixes (`OpenAI `, `Google `, `Anthropic `)
    /// while preserving full family and version names (e.g. `GPT-5.2`, `Gemini 3 Pro`, `Claude Opus 5.5`).
    static func conciseModelLabel(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let regex = vendorPrefixRegex else { return trimmed }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        let stripped = regex.stringByReplacingMatches(in: trimmed, options: [], range: range, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? trimmed : stripped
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
                .font(.orbitAsk(13, weight: .medium, iOS: .footnote))
                .foregroundStyle(Color.primary.opacity(0.88))
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}

// MARK: - Steer Eyebrow

/// Quiet right-aligned indicator shown above user bubbles that steered an active turn.
struct OrbitAskSteerEyebrow: View {
    var color: Color = .secondary

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.turn.down.right")
                .font(.orbitAsk(10, weight: .medium, iOS: .caption2))
            Text("Steer")
                .font(.orbitAsk(11, weight: .medium, iOS: .caption2))
        }
        .foregroundStyle(color)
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
        "browser_focus": ToolMeta(category: .browser, done: "Focused tab", active: "Focusing tab"),
        "focus": ToolMeta(category: .browser, done: "Focused tab", active: "Focusing tab"),
        "browser_tabs": ToolMeta(category: .browser, done: "Listed tabs", active: "Listing tabs"),
        "tabs": ToolMeta(category: .browser, done: "Listed tabs", active: "Listing tabs"),
        "browser_close": ToolMeta(category: .browser, done: "Closed tab", active: "Closing tab"),
        "close": ToolMeta(category: .browser, done: "Closed tab", active: "Closing tab"),
        "browser_navigate": ToolMeta(category: .browser, done: "Navigated", active: "Navigating"),
        "navigate": ToolMeta(category: .browser, done: "Navigated", active: "Navigating"),
        "browser_console": ToolMeta(category: .browser, done: "Checked console", active: "Checking console"),
        "console": ToolMeta(category: .browser, done: "Checked console", active: "Checking console"),
        "browser_network": ToolMeta(category: .browser, done: "Checked network", active: "Checking network"),
        "network": ToolMeta(category: .browser, done: "Checked network", active: "Checking network"),
        "browser_spaces": ToolMeta(category: .browser, done: "Checked spaces", active: "Checking spaces"),
        "spaces": ToolMeta(category: .browser, done: "Checked spaces", active: "Checking spaces"),
        "browser_fetch": ToolMeta(category: .browser, done: "Fetched page", active: "Fetching page"),
        "fetch": ToolMeta(category: .browser, done: "Fetched page", active: "Fetching page"),
        "webfetch": ToolMeta(category: .browser, done: "Fetched page", active: "Fetching page"),
        "web_fetch": ToolMeta(category: .browser, done: "Fetched page", active: "Fetching page"),
        "browser_open": ToolMeta(category: .browser, done: "Opened tab", active: "Opening tab"),
        "open": ToolMeta(category: .browser, done: "Opened tab", active: "Opening tab"),
        "browser_search": ToolMeta(category: .search, done: "Searched web", active: "Searching web"),
        "search": ToolMeta(category: .search, done: "Searched web", active: "Searching web"),
        "websearch": ToolMeta(category: .search, done: "Searched web", active: "Searching web"),
        "web_search": ToolMeta(category: .search, done: "Searched web", active: "Searching web"),
        "browser_snapshot": ToolMeta(category: .browser, done: "Inspected page", active: "Inspecting page"),
        "snapshot": ToolMeta(category: .browser, done: "Inspected page", active: "Inspecting page"),
        "browser_read": ToolMeta(category: .browser, done: "Read page", active: "Reading page"),
        "browser_act": ToolMeta(category: .browser, done: "Interacted with page", active: "Interacting with page"),
        "act": ToolMeta(category: .browser, done: "Interacted with page", active: "Interacting with page"),
        "browser_batch": ToolMeta(category: .browser, done: "Interacted with page", active: "Interacting with page"),
        "batch": ToolMeta(category: .browser, done: "Interacted with page", active: "Interacting with page"),
        "browser_repl": ToolMeta(category: .browser, done: "Ran page script", active: "Running page script"),
        "repl": ToolMeta(category: .browser, done: "Ran page script", active: "Running page script"),
        "browser_evaluate": ToolMeta(category: .browser, done: "Ran page script", active: "Running page script"),
        "evaluate": ToolMeta(category: .browser, done: "Ran page script", active: "Running page script"),
        "browser_screenshot": ToolMeta(category: .browser, done: "Captured screenshot", active: "Capturing screenshot"),
        "screenshot": ToolMeta(category: .browser, done: "Captured screenshot", active: "Capturing screenshot"),
        "read": ToolMeta(category: .read, done: "Read file", active: "Reading"),
        "read_file": ToolMeta(category: .read, done: "Read file", active: "Reading"),
        "workspace_read": ToolMeta(category: .read, done: "Read file", active: "Reading"),
        "write": ToolMeta(category: .edit, done: "Edited file", active: "Editing"),
        "edit": ToolMeta(category: .edit, done: "Edited file", active: "Editing"),
        "multiedit": ToolMeta(category: .edit, done: "Edited file", active: "Editing"),
        "edit_file": ToolMeta(category: .edit, done: "Edited file", active: "Editing"),
        "write_file": ToolMeta(category: .edit, done: "Edited file", active: "Editing"),
        "workspace_write": ToolMeta(category: .edit, done: "Edited file", active: "Editing"),
        "workspace_edit": ToolMeta(category: .edit, done: "Edited file", active: "Editing"),
        "workspace_create": ToolMeta(category: .edit, done: "Created project", active: "Creating project"),
        "workspace_list": ToolMeta(category: .read, done: "Listed files", active: "Listing files"),
        "workspace_locate": ToolMeta(category: .read, done: "Located project", active: "Locating project"),
        "locate": ToolMeta(category: .read, done: "Listed files", active: "Listing files"),
        "workspace_run": ToolMeta(category: .command, done: "Ran command", active: "Running"),
        "skills_list": ToolMeta(category: .read, done: "Listed skills", active: "Listing skills"),
        "skills_show": ToolMeta(category: .read, done: "Read skill", active: "Reading skill"),
        "vault_list": ToolMeta(category: .memory, done: "Checked saved logins", active: "Checking saved logins"),
        "vault_search": ToolMeta(category: .memory, done: "Searched vault", active: "Searching vault"),
        "vault_fill": ToolMeta(category: .memory, done: "Filled login", active: "Filling login"),
        "vault_totp": ToolMeta(category: .memory, done: "Used verification code", active: "Using verification code"),
        "vault_passkey": ToolMeta(category: .memory, done: "Used passkey", active: "Using passkey"),
        "memory_recall": ToolMeta(category: .memory, done: "Checked memory", active: "Checking memory"),
        "memory_search": ToolMeta(category: .memory, done: "Searched memory", active: "Searching memory"),
        "memory_read": ToolMeta(category: .memory, done: "Read memory", active: "Reading memory"),
        "memory_remember": ToolMeta(category: .memory, done: "Saved memory", active: "Saving memory"),
        "memory_forget": ToolMeta(category: .memory, done: "Forgot memory", active: "Forgetting memory"),
        "grep": ToolMeta(category: .search, done: "Searched code", active: "Searching code"),
        "glob": ToolMeta(category: .search, done: "Searched files", active: "Searching files"),
        "curl": ToolMeta(category: .command, done: "Ran command", active: "Running"),
        "bash": ToolMeta(category: .command, done: "Ran command", active: "Running"),
        "shell": ToolMeta(category: .command, done: "Ran command", active: "Running"),
        "run": ToolMeta(category: .command, done: "Ran command", active: "Running"),
        "exec": ToolMeta(category: .command, done: "Ran command", active: "Running"),
        "terminal": ToolMeta(category: .command, done: "Ran command", active: "Running"),
        "todowrite": ToolMeta(category: .reasoning, done: "Updated plan", active: "Updating plan"),
        "todo_write": ToolMeta(category: .reasoning, done: "Updated plan", active: "Updating plan"),
    ]

    // MARK: - Types

    enum Category: Int, CaseIterable, Sendable {
        case command = 0
        case edit = 1
        case read = 2
        case search = 3
        case browser = 4
        case memory = 5
        case other = 6
        case reasoning = 7

        var symbol: String {
            switch self {
            case .command: "terminal"
            case .edit: "square.and.pencil"
            case .read: "eye"
            case .search: "magnifyingglass"
            case .browser: "globe"
            case .memory: "brain.head.profile"
            case .other: "wrench.and.screwdriver"
            case .reasoning: "checklist"
            }
        }

        func clause(count: Int) -> String {
            switch self {
            case .command:
                count == 1
                    ? String(localized: "ran 1 command")
                    : String(localized: "ran \(count) commands")
            case .edit:
                count == 1
                    ? String(localized: "edited 1 file")
                    : String(localized: "edited \(count) files")
            case .read:
                count == 1
                    ? String(localized: "read 1 file")
                    : String(localized: "read \(count) files")
            case .search:
                count == 1
                    ? String(localized: "searched the web")
                    : String(localized: "ran \(count) web searches")
            case .browser:
                count == 1
                    ? String(localized: "used browser once")
                    : String(localized: "used browser \(count) times")
            case .memory:
                count == 1
                    ? String(localized: "checked memory")
                    : String(localized: "checked memory \(count) times")
            case .other:
                count == 1
                    ? String(localized: "performed 1 other action")
                    : String(localized: "performed \(count) other actions")
            case .reasoning:
                count == 1
                    ? String(localized: "updated plan")
                    : String(localized: "updated plan \(count) times")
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
    var failedCount: Int = 0

    // MARK: - Actions - Classification

    static func normalizedToolName(_ toolName: String) -> String {
        let trimmed = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for prefix in ["mcp__ohm__", "ohm/", "ohm__"] where trimmed.hasPrefix(prefix) {
            return String(trimmed.dropFirst(prefix.count))
        }
        return trimmed
    }

    static func category(for toolName: String, kind: BrowserAskStepKind? = nil) -> Category {
        resolveMeta(for: toolName, kind: kind).category
    }

    static func actionLabel(for toolName: String, kind: BrowserAskStepKind? = nil) -> String {
        resolveMeta(for: toolName, kind: kind).done
    }

    static func activeActionLabel(for toolName: String, kind: BrowserAskStepKind? = nil) -> String {
        resolveMeta(for: toolName, kind: kind).active
    }

    static func symbol(for toolName: String, kind: BrowserAskStepKind? = nil) -> String {
        let name = normalizedToolName(toolName)
        if name == "workspace_list" || name == "locate" || name == "workspace_locate" {
            return "magnifyingglass"
        }
        return resolveMeta(for: toolName, kind: kind).category.symbol
    }

    static func liveStepSummary(for step: BrowserAskStep) -> String {
        let label = activeActionLabel(for: step.toolName, kind: step.kind)
        guard let detail = scrubbedDetail(for: step) else { return "\(label)…" }
        let singleLine = detail.split(whereSeparator: \.isNewline).first.map(String.init) ?? detail
        let trimmed = singleLine.count > 64 ? String(singleLine.prefix(63)) + "…" : singleLine
        return "\(label) \(trimmed)"
    }

    static func scrubbedDetail(for step: BrowserAskStep) -> String? {
        guard let raw = step.detail?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let lowerDetail = raw.lowercased()
        let lowerTool = step.toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normTool = normalizedToolName(step.toolName)
        if lowerDetail == lowerTool || lowerDetail == "ohm/\(lowerTool)" || lowerDetail == normTool
            || lowerDetail == "ohm/\(normTool)" || lowerDetail == "mcp__ohm__\(normTool)"
            || lowerDetail == "ohm__\(normTool)"
        {
            return nil
        }
        // Hide internal agent runtime and scratch paths.
        if [
            "/.system_generated/", "/antigravity-acp/", "/antigravity-cli/brain/",
            "/ohm-codex-", "/ohm/ask/providers/", "/.gemini/antigravity/", "/providers/antigravity/",
        ]
        .contains(where: { lowerDetail.contains($0) }) {
            return nil
        }
        return raw
    }

    /// Summarizes tool steps while keeping failed/interrupted steps strictly separate
    /// from completed work counts.
    static func describe(steps: [BrowserAskStep]) -> OrbitAskWorkSummary? {
        guard !steps.isEmpty else { return nil }
        var counts: [Category: Int] = [:]
        var failedCount = 0

        for step in steps {
            if step.isError {
                failedCount += 1
            } else {
                counts[category(for: step.toolName, kind: step.kind), default: 0] += 1
            }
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

        if leading.isEmpty && otherCount == 0 {
            let text =
                failedCount == 1
                ? String(localized: "1 failed action")
                : String(localized: "\(failedCount) failed actions")
            return OrbitAskWorkSummary(text: text, symbol: "exclamationmark.triangle", failedCount: failedCount)
        }

        var clauses: [String] = []
        if leading.isEmpty {
            clauses.append(
                otherCount == 1
                    ? String(localized: "performed 1 action")
                    : String(localized: "performed \(otherCount) actions")
            )
        } else {
            clauses.append(contentsOf: leading.map { $0.clause(count: counts[$0] ?? 0) })
            if otherCount > 0 {
                clauses.append(Category.other.clause(count: otherCount))
            }
        }

        if failedCount > 0 {
            clauses.append(
                failedCount == 1
                    ? String(localized: "1 failed")
                    : String(localized: "\(failedCount) failed")
            )
        }

        let joined: String
        switch clauses.count {
        case 1: joined = clauses[0]
        case 2: joined = String(localized: "\(clauses[0]) and \(clauses[1])")
        default:
            let head = clauses.dropLast().joined(separator: ", ")
            joined = String(localized: "\(head), and \(clauses[clauses.count - 1])")
        }

        let summarySymbol =
            (leading.count > 1 || otherCount > 0 || failedCount > 0)
            ? "wrench.and.screwdriver"
            : (leading.first.map { $0 == .search ? "globe" : $0.symbol } ?? "wrench.and.screwdriver")
        let capitalized = joined.prefix(1).uppercased() + joined.dropFirst()
        return OrbitAskWorkSummary(text: capitalized, symbol: summarySymbol, failedCount: failedCount)
    }

    static func thoughtBlocks(from reasoning: String) -> [String] {
        reasoning.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func liveThoughtLine(from reasoning: String) -> String {
        guard let latest = thoughtBlocks(from: reasoning).last else { return "" }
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

    private static func resolveMeta(for toolName: String, kind: BrowserAskStepKind? = nil) -> ToolMeta {
        let name = normalizedToolName(toolName)
        if let exact = exactTools[name] {
            return exact
        }
        if let kind {
            switch kind {
            case .browser: return ToolMeta(category: .browser, done: "Used browser", active: "Using browser")
            case .webSearch: return ToolMeta(category: .search, done: "Searched web", active: "Searching web")
            case .codeSearch: return ToolMeta(category: .search, done: "Searched code", active: "Searching code")
            case .fetch: return ToolMeta(category: .browser, done: "Fetched page", active: "Fetching page")
            case .memory: return ToolMeta(category: .memory, done: "Checked memory", active: "Checking memory")
            case .read: return ToolMeta(category: .read, done: "Read file", active: "Reading")
            case .edit: return ToolMeta(category: .edit, done: "Edited file", active: "Editing")
            case .command: return ToolMeta(category: .command, done: "Ran command", active: "Running")
            case .mcp, .other: break
            }
        }
        if name.hasPrefix("browser_") {
            return ToolMeta(category: .browser, done: "Used browser", active: "Using browser")
        }
        if name.hasPrefix("vault_") || name.hasPrefix("memory_") {
            return ToolMeta(category: .memory, done: "Checked memory", active: "Checking memory")
        }
        if name.hasPrefix("skills_") || name.hasPrefix("workspace_") {
            return ToolMeta(category: .read, done: "Read file", active: "Reading")
        }
        let humanized = name.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        let label = humanized.first.map { $0.uppercased() + humanized.dropFirst() } ?? toolName
        return ToolMeta(category: .other, done: label, active: label)
    }
}

// MARK: - Shared Work Timeline

/// Ultra-simple shared Ask work timeline rendered identically on macOS and iOS.
/// Collapsed finished turns show one borderless header row (`Worked for 5m 50s ›`
/// or `Continued for 39s ›`, muted timestamp on the right, and a single `0.5pt` hairline).
/// Expanding interleaves thought blocks chronologically with compact collapsible tool-burst rows.
struct OrbitAskWorkTimelineView<DetailAccessory: View>: View {
    // MARK: - Static Variables

    #if os(iOS)
        private static var rowHitInset: CGFloat { -8 }
    #else
        private static var rowHitInset: CGFloat { 0 }
    #endif

    // MARK: - Types

    private struct ToolBurst: Identifiable {
        let id: String
        let steps: [BrowserAskStep]
        let summary: OrbitAskWorkSummary
    }

    private enum TimelineEntry: Identifiable {
        case thought(id: String, text: String)
        case burst(ToolBurst)

        var id: String {
            switch self {
            case .thought(let id, _): id
            case .burst(let burst): burst.id
            }
        }
    }

    // MARK: - Variables

    let turn: BrowserAskTurn
    var isSteered: Bool = false
    var reduceMotion: Bool = false
    @ViewBuilder let detailAccessory: (String) -> DetailAccessory

    @State private var isExpanded = false
    @State private var expandedBurstIDs: Set<String> = []

    private var hasDetails: Bool { turn.hasWorkLog }

    var body: some View {
        if turn.state.isRunning {
            liveTimeline
        } else if hasDetails {
            finishedTimeline
        }
    }

    // MARK: - Actions - Labels

    static func durationLabel(from start: Date, to end: Date) -> String {
        let total = max(1, Int(end.timeIntervalSince(start).rounded()))
        if total < 60 { return "\(total)s" }
        let mins = total / 60
        let secs = total % 60
        return secs == 0 ? "\(mins)m" : "\(mins)m \(secs)s"
    }

    static func headerLabel(for turn: BrowserAskTurn, isSteered: Bool, now: Date = .now) -> String {
        if turn.state.isRunning {
            let elapsed = durationLabel(from: turn.startedAt, to: now)
            return isSteered
                ? String(localized: "Continuing for \(elapsed)")
                : String(localized: "Working for \(elapsed)")
        }
        if turn.state.endedEarly {
            if let end = turn.finishedAt {
                let duration = durationLabel(from: turn.startedAt, to: end)
                return String(localized: "You stopped after \(duration)")
            }
            return String(localized: "You stopped")
        }
        if let end = turn.finishedAt {
            let duration = durationLabel(from: turn.startedAt, to: end)
            return isSteered
                ? String(localized: "Continued for \(duration)")
                : String(localized: "Worked for \(duration)")
        }
        let count = turn.steps.count
        if count == 0 { return String(localized: "Thought") }
        return count == 1 ? String(localized: "1 step") : String(localized: "\(count) steps")
    }

    // MARK: - Actions - Chronological Merge

    private static func chronologicalEntries(for turn: BrowserAskTurn) -> [TimelineEntry] {
        let reasoning = turn.reasoning
        let steps = turn.steps
        let totalLength = reasoning.count

        guard !steps.isEmpty else {
            return thoughtEntries(from: reasoning, prefix: "thought-0")
        }

        // Legacy turns persisted before `reasoningOffset` have all offsets at nil.
        if steps.allSatisfy({ $0.reasoningOffset == nil }) {
            var entries = thoughtEntries(from: reasoning, prefix: "legacy-thought")
            if let summary = OrbitAskWorkSummary.describe(steps: steps) {
                entries.append(.burst(ToolBurst(id: "finished-all", steps: steps, summary: summary)))
            }
            return entries
        }

        var entries: [TimelineEntry] = []
        var cursor = 0
        var pendingSteps: [BrowserAskStep] = []
        var burstIndex = 0

        func flushBurst() {
            guard !pendingSteps.isEmpty, let summary = OrbitAskWorkSummary.describe(steps: pendingSteps) else {
                pendingSteps.removeAll()
                return
            }
            entries.append(.burst(ToolBurst(id: "burst-\(burstIndex)", steps: pendingSteps, summary: summary)))
            burstIndex += 1
            pendingSteps.removeAll()
        }

        for step in steps {
            let stepOffset = min(max(cursor, step.reasoningOffset ?? cursor), totalLength)
            if stepOffset > cursor {
                flushBurst()
                let chunk = slice(of: reasoning, from: cursor, to: stepOffset)
                entries.append(contentsOf: thoughtEntries(from: chunk, prefix: "thought-\(cursor)"))
                cursor = stepOffset
            }
            pendingSteps.append(step)
        }
        flushBurst()

        if cursor < totalLength {
            let trailing = slice(of: reasoning, from: cursor, to: totalLength)
            entries.append(contentsOf: thoughtEntries(from: trailing, prefix: "thought-\(cursor)"))
        }

        return entries
    }

    private static func thoughtEntries(from text: String, prefix: String) -> [TimelineEntry] {
        OrbitAskWorkSummary.thoughtBlocks(from: text).enumerated().map { idx, block in
            .thought(id: "\(prefix)-\(idx)", text: block)
        }
    }

    private static func slice(of text: String, from startOffset: Int, to endOffset: Int) -> String {
        let total = text.count
        let clampedStart = min(max(0, startOffset), total)
        let clampedEnd = min(max(clampedStart, endOffset), total)
        guard clampedStart < clampedEnd else { return "" }
        let startIndex = text.index(text.startIndex, offsetBy: clampedStart)
        let endIndex = text.index(text.startIndex, offsetBy: clampedEnd)
        return String(text[startIndex..<endIndex])
    }

    // MARK: - Actions - Rendering

    private var liveTimeline: some View {
        let thought = OrbitAskWorkSummary.liveThoughtLine(from: turn.reasoning)
        let completedSteps = turn.steps.filter(\.isFinished)
        let activeStep = turn.steps.last(where: { !$0.isFinished })
        let completedSummary = OrbitAskWorkSummary.describe(steps: completedSteps)
        let showsThinking = turn.reply.isEmpty && turn.approval == nil && activeStep == nil

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(verbatim: Self.headerLabel(for: turn, isSteered: isSteered, now: context.date))
                        .font(.orbitAsk(12, iOS: .caption))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
            }
            .padding(.vertical, 2)

            if let completedSummary {
                toolBurstSection(
                    ToolBurst(id: "live-completed", steps: completedSteps, summary: completedSummary)
                )
            }

            if !thought.isEmpty {
                thoughtRow(thought, lineLimit: 4)
            }

            if let activeStep {
                stepRow(activeStep)
            } else if showsThinking {
                OrbitAskThinkingPulseRow(reduceMotion: reduceMotion)
            }

            Divider()
                .padding(.top, 2)
        }
    }

    private var finishedTimeline: some View {
        let entries = Self.chronologicalEntries(for: turn)

        return VStack(alignment: .leading, spacing: 0) {
            Button {
                guard hasDetails else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Text(verbatim: Self.headerLabel(for: turn, isSteered: isSteered))
                        .font(.orbitAsk(12, iOS: .caption))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.orbitAsk(9, weight: .semibold, iOS: .caption2))
                        .foregroundStyle(.tertiary)
                    Spacer(minLength: 8)
                    Text(
                        verbatim: (turn.finishedAt ?? turn.startedAt).formatted(date: .omitted, time: .shortened)
                    )
                    .font(.orbitAsk(11.5, iOS: .caption2))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                }
                .padding(.vertical, 6)
                .contentShape(Rectangle().inset(by: Self.rowHitInset))
            }
            .buttonStyle(.plain)
            .accessibilityValue(Text(isExpanded ? "Expanded" : "Collapsed"))

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(entries) { entry in
                        switch entry {
                        case .thought(_, let block):
                            thoughtRow(block)
                        case .burst(let burst):
                            toolBurstSection(burst)
                        }
                    }
                }
                .padding(.bottom, 8)
            }

            Divider()
        }
    }

    private func thoughtRow(_ text: String, lineLimit: Int? = nil) -> some View {
        Text(BrowserAskRichParagraph.inlineMarkdown(text))
            .font(.orbitAsk(12.5, iOS: .caption))
            .foregroundStyle(.secondary)
            .lineLimit(lineLimit)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 10)
            .padding(.vertical, 1)
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(.quaternary)
                    .frame(width: 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func toolBurstSection(_ burst: ToolBurst) -> some View {
        let isBurstExpanded = expandedBurstIDs.contains(burst.id)
        return VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                    if isBurstExpanded {
                        expandedBurstIDs.remove(burst.id)
                    } else {
                        expandedBurstIDs.insert(burst.id)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(
                        systemName: burst.summary.failedCount > 0
                            ? "exclamationmark.triangle" : "wrench.and.screwdriver"
                    )
                    .font(.orbitAsk(11.5, iOS: .caption))
                    .foregroundStyle(burst.summary.failedCount > 0 ? OhmStatusTone.danger.color : Color.secondary)
                    .frame(width: 20, alignment: .center)
                    Text(verbatim: burst.summary.text)
                        .font(.orbitAsk(12.5, iOS: .caption))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Image(systemName: isBurstExpanded ? "chevron.down" : "chevron.right")
                        .font(.orbitAsk(9, weight: .semibold, iOS: .caption2))
                        .foregroundStyle(.tertiary)
                    Spacer(minLength: 8)
                }
                .frame(minHeight: 22)
                .contentShape(Rectangle().inset(by: Self.rowHitInset))
            }
            .buttonStyle(.plain)
            .accessibilityValue(Text(isBurstExpanded ? "Expanded" : "Collapsed"))

            if isBurstExpanded {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(burst.steps) { step in
                        stepRow(step)
                    }
                }
                .padding(.leading, 18)
            }
        }
    }

    private func stepRow(_ step: BrowserAskStep) -> some View {
        let detail = OrbitAskWorkSummary.scrubbedDetail(for: step)
        let isActive = !step.isFinished && !step.isError
        let label =
            isActive
            ? OrbitAskWorkSummary.activeActionLabel(for: step.toolName, kind: step.kind)
            : OrbitAskWorkSummary.actionLabel(for: step.toolName, kind: step.kind)

        return HStack(spacing: 6) {
            Image(systemName: OrbitAskWorkSummary.symbol(for: step.toolName, kind: step.kind))
                .font(.orbitAsk(11.5, iOS: .caption))
                .foregroundStyle(.secondary)
                .frame(width: 20, alignment: .center)

            if isActive {
                OrbitActivityShimmer(reduceMotion: reduceMotion) {
                    HStack(spacing: 5) {
                        Text(verbatim: label)
                            .font(.orbitAsk(12.5, iOS: .caption))
                            .lineLimit(1)
                        if let detail {
                            Text(verbatim: detail)
                                .font(
                                    .orbitAsk(
                                        12.5,
                                        design: detail.hasPrefix("/") ? .monospaced : .default,
                                        iOS: .caption
                                    )
                                )
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
            } else {
                Text(verbatim: label)
                    .font(.orbitAsk(12, weight: .medium, iOS: .caption))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let detail {
                    Text(verbatim: detail)
                        .font(
                            .orbitAsk(
                                12,
                                design: detail.hasPrefix("/") ? .monospaced : .default,
                                iOS: .caption
                            )
                        )
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    detailAccessory(detail)
                }
            }

            Spacer(minLength: 4)
            if step.isError {
                Image(systemName: "xmark")
                    .font(.orbitAsk(9, weight: .semibold, iOS: .caption2))
                    .foregroundStyle(OhmStatusTone.danger.color)
                    .frame(width: 14, height: 14)
            } else if step.isFinished {
                Image(systemName: "checkmark")
                    .font(.orbitAsk(9, weight: .semibold, iOS: .caption2))
                    .foregroundStyle(.tertiary)
                    .frame(width: 14, height: 14)
            }
        }
        .frame(minHeight: 22)
    }
}

extension OrbitAskWorkTimelineView where DetailAccessory == EmptyView {
    init(turn: BrowserAskTurn, isSteered: Bool = false, reduceMotion: Bool = false) {
        self.init(
            turn: turn,
            isSteered: isSteered,
            reduceMotion: reduceMotion,
            detailAccessory: { _ in EmptyView() }
        )
    }
}

// MARK: - Activity Shimmer & Thinking Pulse

/// Left-to-right foreground highlight shimmer for active thinking and tool rows.
struct OrbitActivityShimmer<Content: View>: View {
    // MARK: - Variables

    let reduceMotion: Bool
    @ViewBuilder let content: () -> Content
    @State private var phase: CGFloat = -0.45

    var body: some View {
        if !reduceMotion {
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
                        .accessibilityHidden(true)
                }
                .onAppear {
                    phase = -0.45
                    withAnimation(.linear(duration: 2.0).repeatForever(autoreverses: false)) {
                        phase = 1.15
                    }
                }
        } else {
            content()
                .foregroundStyle(Color.primary.opacity(0.82))
        }
    }
}

struct OrbitAskThinkingPulseRow: View {
    // MARK: - Variables

    let reduceMotion: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "brain")
                .font(.orbitAsk(13.5, iOS: .footnote))
                .foregroundStyle(.secondary)
                .frame(width: 20, alignment: .center)
            OrbitActivityShimmer(reduceMotion: reduceMotion) {
                Text("Thinking")
                    .font(.orbitAsk(13, iOS: .footnote))
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 22)
    }
}

// MARK: - Queued Follow-Ups Strip

/// Quiet borderless rows of queued follow-up prompts waiting behind the active turn.
struct OrbitAskQueuedFollowUpsStrip: View {
    // MARK: - Variables

    let items: [QueuedAskFollowUp]
    let onRemove: (UUID) -> Void

    // MARK: - Body

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(items) { item in
                    QueuedFollowUpRow(prompt: item.prompt) {
                        onRemove(item.id)
                    }
                }
            }
        }
    }
}

private struct QueuedFollowUpRow: View {
    // MARK: - Variables

    let prompt: String
    let onRemove: () -> Void

    #if os(macOS)
        @State private var isHovered = false
    #endif

    private var showsRemoveButton: Bool {
        #if os(iOS)
            true
        #else
            isHovered
        #endif
    }

    // MARK: - Body

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.turn.down.right")
                .font(.orbitAsk(10, weight: .medium, iOS: .caption2))
                .foregroundStyle(.tertiary)
            Text(verbatim: prompt)
                .font(.orbitAsk(12, iOS: .caption))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    #if os(iOS)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    #else
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 22, height: 22)
                        .contentShape(Circle())
                    #endif
            }
            .buttonStyle(.plain)
            #if os(iOS)
                .padding(.vertical, -8)
                .padding(.trailing, -8)
            #endif
            .opacity(showsRemoveButton ? 1 : 0)
            .allowsHitTesting(showsRemoveButton)
            .accessibilityLabel("Remove queued message")
            #if os(macOS)
                .help("Remove queued message")
            #endif
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        #if os(macOS)
            .onHover { isHovered = $0 }
        #endif
    }
}

extension Font {
    fileprivate static func orbitAsk(
        _ size: CGFloat,
        weight: Weight = .regular,
        design: Design = .default,
        iOS textStyle: TextStyle
    ) -> Font {
        #if os(iOS)
            let base = Font.system(textStyle, design: design)
            return weight == .regular ? base : base.weight(weight)
        #else
            return .system(size: size, weight: weight, design: design)
        #endif
    }
}
