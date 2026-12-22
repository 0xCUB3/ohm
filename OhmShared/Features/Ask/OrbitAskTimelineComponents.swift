import Foundation
import SwiftUI

// MARK: - Types

struct OrbitAskHandoffEndpoint: Equatable, Sendable {
    let providerID: String?
    let label: String
    var deviceSymbol: String?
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
        Group {
            if isModelOnlyChange {
                modelChangeNote
            } else {
                handoffRow
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(isPending ? 0.78 : 1)
        .help(Text(verbatim: "\(from.label) → \(to.label)"))
    }

    private var isDeviceMove: Bool {
        from.deviceSymbol != nil || to.deviceSymbol != nil
    }

    private var isModelOnlyChange: Bool {
        !isDeviceMove && Self.normalizedID(from.providerID) == Self.normalizedID(to.providerID)
    }

    private var handoffLabel: LocalizedStringKey {
        if isDeviceMove {
            return isPending ? "Thread moving" : "Thread moved"
        }
        return isPending ? "Context handoff pending" : "Context handoff"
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
        if let previous = prevTurn.host, let next = nextTurn.host, previous != next {
            let includeModel = providerChanged || modelChanged
            return (
                deviceEndpoint(previous, model: includeModel ? prevTurn.modelTitle ?? prevMID : nil, ask: ask),
                deviceEndpoint(next, model: includeModel ? nextTurn.modelTitle ?? nextMID : nil, ask: ask)
            )
        }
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
        let defaults = ask.defaultSelection(for: thread.hostDeviceID)
        let providerID = thread.providerID ?? defaults.providerID
        let modelID = thread.modelID ?? defaults.modelID
        let provider = ask.provider(providerID, for: thread.hostDeviceID)
        let selected = BrowserAskTurn(
            id: lastTurn.id, prompt: "", providerID: providerID, modelID: modelID,
            modelTitle: provider?.models.first(where: { $0.id == modelID })?.title ?? provider?.defaultModel?.title,
            host: .init(deviceID: thread.hostDeviceID))
        return transition(from: lastTurn, to: selected, fallbackProviderID: providerID, ask: ask)
    }

    @MainActor
    private static func deviceEndpoint(_ host: BrowserAskTurn.Host, model: String?, ask: AskSessionStore)
        -> OrbitAskHandoffEndpoint
    {
        let device = ask.hosts.first { $0.id == host.deviceID }
        let name =
            device?.name ?? (host.deviceID == nil ? String(localized: "This Mac") : String(localized: "Paired Mac"))
        return OrbitAskHandoffEndpoint(
            providerID: nil,
            label: model.map { name + " · " + conciseModelLabel($0) } ?? name,
            deviceSymbol: device?.symbol ?? "desktopcomputer")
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

    private var handoffRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.left.arrow.right")
                .font(.orbitAsk(13, iOS: .footnote))
                .foregroundStyle(.tertiary)
                .frame(width: 20, alignment: .center)

            Text(handoffLabel)
                .font(.orbitAsk(12.5, iOS: .footnote))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            endpointChip(from)

            Image(systemName: "arrow.right")
                .font(.orbitAsk(10, iOS: .caption2))
                .foregroundStyle(.tertiary)

            endpointChip(to)

            Spacer(minLength: 0)
        }
        .frame(minHeight: 24)
        .padding(.vertical, 4)
    }

    private var modelChangeNote: some View {
        HStack(spacing: 5) {
            OrbitProviderIcon(providerID: to.providerID, size: 12)
            Text(verbatim: from.label)
                .font(.orbitAsk(12, iOS: .caption))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
            Image(systemName: "arrow.right")
                .font(.orbitAsk(9.5, iOS: .caption2))
                .foregroundStyle(.tertiary)
            Text(verbatim: to.label)
                .font(.orbitAsk(12, iOS: .caption))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .frame(minHeight: 20)
        .padding(.vertical, 2)
    }

    private func endpointChip(_ endpoint: OrbitAskHandoffEndpoint) -> some View {
        HStack(spacing: 4) {
            if let symbol = endpoint.deviceSymbol {
                Image(systemName: symbol)
                    .font(.orbitAsk(12, iOS: .caption))
                    .foregroundStyle(.tertiary)
            } else {
                OrbitProviderIcon(providerID: endpoint.providerID, size: 13)
            }
            Text(verbatim: endpoint.label)
                .font(.orbitAsk(12.5, iOS: .footnote))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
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
        "browser_transcript": ToolMeta(category: .browser, done: "Read captions", active: "Reading captions"),
        "browser_copy": ToolMeta(category: .browser, done: "Opened hidden copy", active: "Opening hidden copy"),
        "browser_show": ToolMeta(category: .browser, done: "Showed place", active: "Showing place"),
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
    var interruptedCount: Int = 0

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

    /// Summarizes tool steps while keeping failed and interrupted steps strictly separate
    /// from completed work counts.
    static func describe(steps: [BrowserAskStep]) -> OrbitAskWorkSummary? {
        guard !steps.isEmpty else { return nil }
        var counts: [Category: Int] = [:]
        var failedCount = 0
        var interruptedCount = 0

        for step in steps {
            if step.wasInterrupted == true {
                interruptedCount += 1
            } else if step.isError {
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
            if failedCount == 0 && interruptedCount > 0 {
                let text =
                    interruptedCount == 1
                    ? String(localized: "1 interrupted action")
                    : String(localized: "\(interruptedCount) interrupted actions")
                return OrbitAskWorkSummary(
                    text: text,
                    symbol: "stop.circle",
                    failedCount: 0,
                    interruptedCount: interruptedCount
                )
            }
            if failedCount > 0 && interruptedCount > 0 {
                let failedClause =
                    failedCount == 1
                    ? String(localized: "1 failed action")
                    : String(localized: "\(failedCount) failed actions")
                let interruptedClause =
                    interruptedCount == 1
                    ? String(localized: "1 interrupted")
                    : String(localized: "\(interruptedCount) interrupted")
                return OrbitAskWorkSummary(
                    text: String(localized: "\(failedClause) and \(interruptedClause)"),
                    symbol: "exclamationmark.triangle",
                    failedCount: failedCount,
                    interruptedCount: interruptedCount
                )
            }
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

        if interruptedCount > 0 {
            clauses.append(
                interruptedCount == 1
                    ? String(localized: "1 interrupted")
                    : String(localized: "\(interruptedCount) interrupted")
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

        let summarySymbol: String
        if leading.count > 1 || otherCount > 0 {
            summarySymbol = "wrench.and.screwdriver"
        } else {
            summarySymbol = leading.first?.symbol ?? "wrench.and.screwdriver"
        }
        let capitalized = joined.prefix(1).uppercased() + joined.dropFirst()
        return OrbitAskWorkSummary(
            text: capitalized,
            symbol: summarySymbol,
            failedCount: failedCount,
            interruptedCount: interruptedCount
        )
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
/// What the agent thinks and does between two messages is one row, as in T3 Code, which opens to show
/// each thought and action in order. While it works, only its latest thought and action show below.
struct OrbitAskWorkTimelineView<DetailAccessory: View>: View {
    // MARK: - Static Variables

    #if os(iOS)
        private static var rowHitInset: CGFloat { -8 }
    #else
        private static var rowHitInset: CGFloat { 0 }
    #endif

    /// Quieter than the reply, and still easy to read.
    private static var quiet: Color { .primary.opacity(0.64) }

    // MARK: - Types

    private struct ToolBurst: Identifiable {
        let id: String
        let steps: [BrowserAskStep]
        let summary: OrbitAskWorkSummary
    }

    /// What happened between two messages.
    private struct WorkGroup: Identifiable {
        var entries: [TimelineEntry]

        var id: String { "work-\(entries.first?.id ?? "")" }
        var steps: [BrowserAskStep] {
            entries.flatMap { entry -> [BrowserAskStep] in
                if case .burst(let burst) = entry { burst.steps } else { [] }
            }
        }
        var activeSteps: [BrowserAskStep] {
            entries.compactMap { entry -> BrowserAskStep? in
                if case .activeStep(let step) = entry { step } else { nil }
            }
        }
        var latestThought: String? {
            for case .thought(_, let text, _) in entries.reversed() { return text }
            return nil
        }
    }

    private enum Section: Identifiable {
        case message(id: String, text: String)
        case work(WorkGroup)

        var id: String {
            switch self {
            case .message(let id, _): id
            case .work(let group): group.id
            }
        }
    }

    private enum TimelineEntry: Identifiable {
        case thought(id: String, text: String, isNarration: Bool = false)
        case burst(ToolBurst)
        case activeStep(BrowserAskStep)

        var id: String {
            switch self {
            case .thought(let id, _, _): id
            case .burst(let burst): burst.id
            case .activeStep(let step): "active-\(step.id)"
            }
        }
    }

    // MARK: - Variables

    let turn: BrowserAskTurn
    var isSteered: Bool = false
    var reduceMotion: Bool = false
    var bodyFontSize: CGFloat = 14
    @ViewBuilder let detailAccessory: (String) -> DetailAccessory

    @State private var isExpanded = false
    @State private var expandedGroupIDs: Set<String> = []

    private var hasDetails: Bool { turn.hasWorkLog }

    private var showsThinkingIndicator: Bool {
        guard turn.state.isRunning, !turn.isReconnecting else { return false }
        let hasReply = !turn.reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasActiveStep = turn.steps.contains(where: Self.isActiveStep)
        return !hasReply && !hasActiveStep && turn.pendingApprovals.isEmpty
    }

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
        if turn.endedByQuit { return String(localized: "Interrupted when Ohm quit") }
        if turn.state == .stopped {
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

    private static func isActiveStep(_ step: BrowserAskStep) -> Bool {
        !step.isFinished && !step.isError && step.wasInterrupted != true
    }

    private static func chronologicalEntries(
        for turn: BrowserAskTurn,
        splitActiveSteps: Bool = false
    ) -> [TimelineEntry] {
        let reasoning = turn.reasoning
        let steps = turn.steps
        let totalLength = reasoning.count

        guard !steps.isEmpty else {
            return thoughtEntries(from: reasoning, prefix: "thought-0")
        }

        // Legacy turns persisted before `reasoningOffset` have all offsets at nil.
        if steps.allSatisfy({ $0.reasoningOffset == nil }) {
            var entries = thoughtEntries(from: reasoning, prefix: "legacy-thought")
            let burstSteps = splitActiveSteps ? steps.filter { !isActiveStep($0) } : steps
            if let summary = OrbitAskWorkSummary.describe(steps: burstSteps) {
                entries.append(.burst(ToolBurst(id: "finished-all", steps: burstSteps, summary: summary)))
            }
            if splitActiveSteps {
                for step in steps where isActiveStep(step) {
                    entries.append(.activeStep(step))
                }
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
                let boundary = min(stepOffset, max(cursor, step.narrationStart ?? stepOffset))
                let chunk = slice(of: reasoning, from: cursor, to: boundary)
                entries.append(contentsOf: thoughtEntries(from: chunk, prefix: "thought-\(cursor)"))
                if boundary < stepOffset {
                    let text = slice(of: reasoning, from: boundary, to: stepOffset)
                    entries.append(.thought(id: "reply-\(boundary)", text: text, isNarration: true))
                }
                cursor = stepOffset
            }
            if splitActiveSteps && isActiveStep(step) {
                flushBurst()
                entries.append(.activeStep(step))
            } else {
                pendingSteps.append(step)
            }
        }
        flushBurst()

        if cursor < totalLength {
            let trailing = slice(of: reasoning, from: cursor, to: totalLength)
            entries.append(contentsOf: thoughtEntries(from: trailing, prefix: "thought-\(cursor)"))
        }

        return entries
    }

    private static func sections(of entries: [TimelineEntry]) -> [Section] {
        var sections: [Section] = []
        for entry in entries {
            if case .thought(let id, let text, true) = entry {
                sections.append(.message(id: id, text: text))
            } else if case .work(var group)? = sections.last {
                group.entries.append(entry)
                sections[sections.count - 1] = .work(group)
            } else {
                sections.append(.work(WorkGroup(entries: [entry])))
            }
        }
        return sections
    }

    private static func thoughtEntries(
        from text: String,
        prefix: String
    ) -> [TimelineEntry] {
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
        let sections = Self.sections(of: Self.chronologicalEntries(for: turn, splitActiveSteps: true))

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(verbatim: Self.headerLabel(for: turn, isSteered: isSteered, now: context.date))
                        .font(.orbitAsk(14, iOS: .subheadline))
                        .foregroundStyle(Self.quiet)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
            }
            .frame(minHeight: 24)

            ForEach(sections) { section in
                sectionView(section, isLatest: section.id == sections.last?.id)
            }

            if showsThinkingIndicator {
                OrbitActivityShimmer(reduceMotion: reduceMotion) {
                    Text("Thinking")
                        .font(.orbitAsk(14, iOS: .subheadline))
                        .lineLimit(1)
                }
                .frame(minHeight: 24, alignment: .leading)
            }
        }
    }

    private var finishedTimeline: some View {
        let sections = Self.sections(of: Self.chronologicalEntries(for: turn))

        return VStack(alignment: .leading, spacing: 0) {
            Button {
                guard hasDetails else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Text(verbatim: Self.headerLabel(for: turn, isSteered: isSteered))
                        .font(.orbitAsk(14, iOS: .subheadline))
                        .foregroundStyle(Self.quiet)
                        .monospacedDigit()
                        .lineLimit(1)
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.orbitAsk(10, weight: .semibold, iOS: .caption2))
                        .foregroundStyle(.tertiary)
                    Spacer(minLength: 8)
                }
                .frame(minHeight: 24)
                .padding(.vertical, 6)
                .contentShape(Rectangle().inset(by: Self.rowHitInset))
            }
            .buttonStyle(.plain)
            .accessibilityValue(Text(isExpanded ? "Expanded" : "Collapsed"))

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(sections) { section in
                        // A turn that only thought and acted has nothing else to open.
                        sectionView(section, isLatest: false, isOpen: sections.count == 1)
                    }
                }
                .padding(.top, 2)
                .padding(.bottom, 8)
            }

            Divider()
        }
    }

    @ViewBuilder
    private func sectionView(_ section: Section, isLatest: Bool, isOpen: Bool = false) -> some View {
        switch section {
        case .message(_, let text): narrationRow(text)
        case .work(let group): workSection(group, isLatest: isLatest, isOpen: isOpen)
        }
    }

    @ViewBuilder
    private func workSection(_ group: WorkGroup, isLatest: Bool, isOpen: Bool) -> some View {
        let isExpanded = isOpen || expandedGroupIDs.contains(group.id)
        VStack(alignment: .leading, spacing: 8) {
            if !isOpen, !group.steps.isEmpty || !isLatest { groupHeader(group, isExpanded: isExpanded) }
            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(group.entries) { entry in
                        switch entry {
                        case .thought(_, let text, _): thoughtRow(text)
                        case .burst(let burst): ForEach(burst.steps) { stepRow($0) }
                        case .activeStep(let step): stepRow(step)
                        }
                    }
                }
                .padding(.leading, isOpen ? 0 : 18)
            } else if isLatest {
                if let thought = group.latestThought {
                    thoughtRow(OrbitAskWorkSummary.liveThoughtLine(from: thought), lineLimit: 2)
                }
                ForEach(group.activeSteps) { stepRow($0) }
            }
        }
    }

    private func narrationRow(_ text: String) -> some View {
        OrbitAskMarkdownView(
            text: text,
            fontSize: bodyFontSize
        )
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    private func thoughtRow(_ text: String, lineLimit: Int? = nil) -> some View {
        Text(BrowserAskRichParagraph.inlineMarkdown(text))
            .font(.orbitAsk(14, iOS: .subheadline))
            .foregroundStyle(Self.quiet)
            .lineLimit(lineLimit)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 10)
            .padding(.vertical, 2)
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(.quaternary)
                    .frame(width: 2)
            }
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
    }

    private func groupHeader(_ group: WorkGroup, isExpanded: Bool) -> some View {
        let summary = OrbitAskWorkSummary.describe(steps: group.steps)
        // One action that failed among others is the agent's to work around.
        let isFailure = summary.map { $0.failedCount > 0 && $0.failedCount == group.steps.count } ?? false
        let color = isFailure ? OhmStatusTone.danger.color : Self.quiet
        return Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                if expandedGroupIDs.remove(group.id) == nil { expandedGroupIDs.insert(group.id) }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: summary?.symbol ?? "brain")
                    .font(.orbitAsk(16, iOS: .subheadline))
                    .foregroundStyle(color)
                    .frame(width: 20, alignment: .center)
                Text(verbatim: summary?.text ?? String(localized: "Thought"))
                    .font(.orbitAsk(14, iOS: .subheadline))
                    .foregroundStyle(color)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.orbitAsk(10, weight: .semibold, iOS: .caption2))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                Spacer(minLength: 8)
            }
            .frame(minHeight: 24)
            .contentShape(Rectangle().inset(by: Self.rowHitInset))
        }
        .buttonStyle(.plain)
        .accessibilityValue(Text(isExpanded ? "Expanded" : "Collapsed"))
    }

    private func stepRow(_ step: BrowserAskStep) -> some View {
        let detail = OrbitAskWorkSummary.scrubbedDetail(for: step)
        let isInterrupted = step.wasInterrupted == true
        let isRealFailure = step.isError && !isInterrupted
        let isActive = Self.isActiveStep(step)
        let label =
            isActive
            ? OrbitAskWorkSummary.activeActionLabel(for: step.toolName, kind: step.kind)
            : OrbitAskWorkSummary.actionLabel(for: step.toolName, kind: step.kind)

        return HStack(spacing: 6) {
            Image(systemName: OrbitAskWorkSummary.symbol(for: step.toolName, kind: step.kind))
                .font(.orbitAsk(16, iOS: .subheadline))
                .foregroundStyle(isRealFailure ? OhmStatusTone.danger.color : Self.quiet)
                .frame(width: 20, alignment: .center)

            if isActive {
                OrbitActivityShimmer(reduceMotion: reduceMotion) {
                    HStack(spacing: 5) {
                        Text(verbatim: label)
                            .font(.orbitAsk(14, iOS: .subheadline))
                            .lineLimit(1)
                        if let detail {
                            Text(verbatim: detail)
                                .font(
                                    .orbitAsk(
                                        14,
                                        design: detail.hasPrefix("/") ? .monospaced : .default,
                                        iOS: .subheadline
                                    )
                                )
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
            } else {
                Text(verbatim: label)
                    .font(.orbitAsk(14, iOS: .subheadline))
                    .foregroundStyle(isRealFailure ? OhmStatusTone.danger.color : Self.quiet)
                    .lineLimit(1)
                if let detail {
                    Text(verbatim: detail)
                        .font(
                            .orbitAsk(
                                14,
                                design: detail.hasPrefix("/") ? .monospaced : .default,
                                iOS: .subheadline
                            )
                        )
                        .foregroundStyle(isRealFailure ? OhmStatusTone.danger.color : Self.quiet)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    detailAccessory(detail)
                }
            }

            Spacer(minLength: 4)
            if isRealFailure {
                Image(systemName: "xmark")
                    .font(.orbitAsk(11, weight: .semibold, iOS: .caption))
                    .foregroundStyle(OhmStatusTone.danger.color)
                    .frame(width: 16, height: 16)
                    .accessibilityLabel("Failed")
            } else if isInterrupted {
                Image(systemName: "stop.circle")
                    .font(.orbitAsk(12, iOS: .caption))
                    .foregroundStyle(.tertiary)
                    .frame(width: 16, height: 16)
                    .accessibilityLabel("Interrupted")
            }
        }
        .frame(minHeight: 24)
    }
}

extension OrbitAskWorkTimelineView where DetailAccessory == EmptyView {
    init(
        turn: BrowserAskTurn,
        isSteered: Bool = false,
        reduceMotion: Bool = false,
        bodyFontSize: CGFloat = 14
    ) {
        self.init(
            turn: turn,
            isSteered: isSteered,
            reduceMotion: reduceMotion,
            bodyFontSize: bodyFontSize,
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

// MARK: - User Bubble Width Layout

/// Caps a single trailing-aligned bubble to a fraction of the available row width
/// without stretching shorter messages.
struct OrbitAskUserBubbleWidthLayout: Layout {
    // MARK: - Variables

    var fraction: CGFloat = 0.8

    // MARK: - Actions - Layout

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let maxWidth = proposal.width.map { max(0, $0 * fraction) }
        let childSize = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: proposal.height))
        return CGSize(width: proposal.width ?? childSize.width, height: childSize.height)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard let subview = subviews.first else { return }
        let maxWidth = max(0, bounds.width * fraction)
        let childSize = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
        subview.place(
            at: CGPoint(x: bounds.maxX - childSize.width, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: childSize.width, height: childSize.height)
        )
    }
}

// MARK: - Queued Follow-Ups Strip

/// The messages waiting behind the running turn, first to go first. They drag into another order as reminders do,
/// and wait dimmed for Resume once the person stops.
struct OrbitAskQueuedFollowUpsStrip: View {
    // MARK: - Static Variables

    private static let spacing: CGFloat = 6

    // MARK: - Variables

    let ask: AskSessionStore
    let threadID: UUID
    let canInteract: () -> Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var heights: [UUID: CGFloat] = [:]
    @State private var dragged: (id: UUID, offset: CGFloat)?

    // MARK: - Body

    var body: some View {
        let items = ask.visibleQueuedFollowUps(in: threadID)
        let isPaused = ask.thread(threadID)?.isQueuePaused == true
        if canInteract(), !items.isEmpty {
            VStack(alignment: .trailing, spacing: Self.spacing) {
                if isPaused {
                    HStack(spacing: 8) {
                        Text("Queue paused").foregroundStyle(.secondary)
                        Button("Resume", systemImage: "play.fill") {
                            if canInteract() { ask.resumeQueue(in: threadID) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(ask.sendBlocker(in: ask.thread(threadID)) != nil)
                    }
                    .font(.subheadline)
                }
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    QueuedFollowUpRow(
                        item: item, ask: ask, threadID: threadID, canInteract: canInteract,
                        moveUp: index > 0 ? { move(item.id, to: items[index - 1].id) } : nil,
                        moveDown: index < items.count - 1 ? { move(item.id, to: items[index + 1].id) } : nil
                    )
                    .opacity(isPaused ? 0.55 : 1)
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.height
                    } action: {
                        heights[item.id] = $0
                    }
                    .offset(y: offset(of: index, in: items))
                    .zIndex(dragged?.id == item.id ? 1 : 0)
                    .gesture(reorder(item.id, in: items), including: items.count > 1 ? .all : .subviews)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .id(threadID)
        }
    }

    // MARK: - Actions - Reordering

    private func reorder(_ id: UUID, in items: [QueuedAskFollowUp]) -> some Gesture {
        let drag = DragGesture(minimumDistance: 4, coordinateSpace: .global)
        #if os(iOS)
            return LongPressGesture(minimumDuration: 0.25).sequenced(before: drag)
                .onChanged { if case .second(_, let value?) = $0 { follow(value.translation.height, id) } }
                .onEnded { _ in drop(in: items) }
        #else
            return drag.onChanged { follow($0.translation.height, id) }.onEnded { _ in drop(in: items) }
        #endif
    }

    private func follow(_ offset: CGFloat, _ id: UUID) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { dragged = (id, offset) }
    }

    private func drop(in items: [QueuedAskFollowUp]) {
        guard let dragged, let place = landing(in: items) else {
            self.dragged = nil
            return
        }
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
            if canInteract() { ask.moveQueuedFollowUp(dragged.id, to: items[place.to].id, in: threadID) }
            self.dragged = nil
        }
    }

    private func move(_ id: UUID, to targetID: UUID) {
        guard canInteract() else { return }
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
            ask.moveQueuedFollowUp(id, to: targetID, in: threadID)
        }
    }

    /// Where the dragged message comes from and lands: past every neighbor it covers half of.
    private func landing(in items: [QueuedAskFollowUp]) -> (from: Int, to: Int)? {
        guard let dragged, let from = items.firstIndex(where: { $0.id == dragged.id }) else { return nil }
        var to = from
        var left = abs(dragged.offset)
        let step = dragged.offset < 0 ? -1 : 1
        while items.indices.contains(to + step) {
            let room = (heights[items[to + step].id] ?? 0) + Self.spacing
            guard left > room / 2 else { break }
            left -= room
            to += step
        }
        return (from, to)
    }

    private func offset(of index: Int, in items: [QueuedAskFollowUp]) -> CGFloat {
        guard let dragged, let place = landing(in: items) else { return 0 }
        if index == place.from { return dragged.offset }
        let room = (heights[dragged.id] ?? 0) + Self.spacing
        if index > place.from, index <= place.to { return -room }
        return index < place.from && index >= place.to ? room : 0
    }
}

private struct QueuedFollowUpRow: View {
    // MARK: - Variables

    let item: QueuedAskFollowUp
    let ask: AskSessionStore
    let threadID: UUID
    let canInteract: () -> Bool
    let moveUp: (() -> Void)?
    let moveDown: (() -> Void)?
    @State private var edit: String?

    // MARK: - Body

    var body: some View {
        OrbitAskUserBubbleWidthLayout(fraction: 0.8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Queued", systemImage: "arrow.turn.down.right")
                        .font(.orbitAsk(11, weight: .medium, iOS: .caption2))
                        .foregroundStyle(.tertiary)

                    ForEach(item.page?.names ?? [], id: \.self) { contextLabel($0, symbol: "doc.text") }
                    ForEach(item.attachments) { contextLabel($0.filename, symbol: $0.symbolName) }

                    if let edit {
                        TextField(
                            "Edit follow-up", text: Binding(get: { self.edit ?? "" }, set: { self.edit = $0 }),
                            axis: .vertical
                        )
                        .lineLimit(1...5)
                        HStack {
                            Button("Cancel") { self.edit = nil }
                            Button("Save") {
                                if canInteract(), ask.editQueuedFollowUp(item.id, in: threadID, prompt: edit) {
                                    self.edit = nil
                                }
                            }
                            .disabled(edit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    } else {
                        Text(verbatim: item.prompt)
                            .font(.orbitAsk(14, iOS: .subheadline))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if edit == nil {
                    Menu {
                        Group {
                            Button(
                                ask.thread(threadID)?.isRunning == true ? "Send Now and Redirect" : "Send Now",
                                systemImage: "arrow.turn.up.right"
                            ) {
                                if canInteract() { ask.sendQueuedFollowUp(item.id, in: threadID) }
                            }
                            .disabled(ask.sendBlocker(in: ask.thread(threadID)) != nil)
                            Button("Edit", systemImage: "pencil") {
                                if canInteract() { edit = item.prompt }
                            }
                            if let moveUp { Button("Move Up", systemImage: "arrow.up", action: moveUp) }
                            if let moveDown { Button("Move Down", systemImage: "arrow.down", action: moveDown) }
                            Button("Remove", systemImage: "trash", role: .destructive) {
                                if canInteract() { ask.removeQueuedFollowUp(item.id, in: threadID) }
                            }
                        }
                        .labelStyle(.titleAndIcon)
                    } label: {
                        Label("Queued message actions", systemImage: "ellipsis")
                            .labelStyle(.iconOnly)
                            .frame(minWidth: 24, minHeight: 24)
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.button)
                    .buttonStyle(.borderless)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }
            .padding(12)
            .background(
                .fill.quaternary,
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    // MARK: - Subviews

    private func contextLabel(_ title: String, symbol: String) -> some View {
        Label {
            Text(verbatim: title).lineLimit(1).truncationMode(.middle)
        } icon: {
            Image(systemName: symbol).foregroundStyle(.tertiary)
        }
        .font(.orbitAsk(11.5, iOS: .caption))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(.quaternary, in: Capsule())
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
