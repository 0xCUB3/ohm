import Foundation
import OhmCore

/// Human-readable tool labels, SF Symbols, summary grouping, and detail scrubbing for Ask timelines.
struct OrbitAskWorkSummary: Equatable, Sendable {
    // MARK: - Static Variables

    private static let thoughtHeadingRegex = try? NSRegularExpression(
        pattern: #"^\s*\*\*([^*\r\n]+)\*\*[ \t]*(?:\r?\n|$)"#)
    private static let runtimePathMarkers = [
        "/.system_generated/", "/antigravity-acp/", "/antigravity-cli/brain/", "/ohm-codex-",
        "/ohm/ask/providers/", "/.gemini/antigravity/", "/providers/antigravity/",
    ]
    private static let prefixTools: [(String, ToolMeta)] = [
        ("browser_", .init(.site, "Used browser", "Using browser")),
        ("vault_", .init(.login, "Checked saved logins", "Checking saved logins")),
        ("memory_", .init(.memory, "Checked memory", "Checking memory")),
        ("workspace_", .init(.read, "Read file", "Reading", "Read")),
    ]
    private static let kindTools: [BrowserAskStepKind: ToolMeta] = [
        .browser: .init(.site, "Used browser", "Using browser"),
        .webSearch: .init(.search, "Searched web", "Searching web"),
        .codeSearch: .init(.fileSearch, "Searched code", "Searching code"),
        .fetch: .init(.site, "Fetched page", "Fetching page"),
        .memory: .init(.memory, "Checked memory", "Checking memory"),
        .read: .init(.read, "Read file", "Reading", "Read"), .edit: .init(.edit, "Edited file", "Editing", "Edited"),
        .command: .init(.command, "Ran command", "Running", "Ran"),
        .agent: .init(.agent, "Asked an agent", "Asking an agent"),
    ]
    /// Browser tools drop `browser_` unless the bare name belongs to another tool.
    private static let exactTools: [String: ToolMeta] = {
        let groups: [([String], ToolMeta)] = [
            (["focus"], .init(.tabs, "Focused tab", "Focusing tab")),
            (["tabs"], .init(.tabs, "Listed tabs", "Listing tabs")),
            (["close"], .init(.tabs, "Closed tab", "Closing tab")),
            (["navigate"], .init(.site, "Navigated", "Navigating")),
            (["console"], .init(.site, "Checked console", "Checking console")),
            (["network"], .init(.site, "Checked network", "Checking network")),
            (["spaces"], .init(.tabs, "Checked spaces", "Checking spaces")),
            (["fetch", "webfetch", "web_fetch"], .init(.site, "Fetched page", "Fetching page")),
            (["open"], .init(.site, "Opened tab", "Opening tab")),
            (["search", "websearch", "web_search"], .init(.search, "Searched web", "Searching web")),
            (["snapshot"], .init(.site, "Inspected page", "Inspecting page")),
            (["browser_read"], .init(.site, "Read page", "Reading page")),
            (["browser_transcript"], .init(.site, "Read captions", "Reading captions")),
            (["browser_media"], .init(.site, "Inspected media", "Inspecting media")),
            (["browser_copy"], .init(.site, "Opened hidden copy", "Opening hidden copy")),
            (["browser_show"], .init(.site, "Showed place", "Showing place")),
            (["act", "batch"], .init(.act, "Interacted with page", "Interacting with page")),
            (["repl", "evaluate"], .init(.site, "Checked page", "Checking page", "Checked")),
            (["screenshot"], .init(.site, "Captured screenshot", "Capturing screenshot")),
            (["read", "read_file", "view_image", "workspace_read"], .init(.read, "Read file", "Reading", "Read")),
            (
                ["write", "edit", "multiedit", "edit_file", "write_file", "workspace_write", "workspace_edit"],
                .init(.edit, "Edited file", "Editing", "Edited")
            ),
            (["workspace_create"], .init(.other, "Created project", "Creating project")),
            (["workspace_list", "locate"], .init(.read, "Listed files", "Listing files")),
            (["workspace_locate"], .init(.read, "Located project", "Locating project")),
            (
                ["workspace_run", "curl", "bash", "shell", "run", "exec", "terminal"],
                .init(.command, "Ran command", "Running", "Ran")
            ),
            (["visuals_guide"], .init(.read, "Read drawing guide", "Reading drawing guide")),
            (["memory"], .init(.memory, "Checked memory", "Checking memory")),
            (["activity"], .init(.read, "Checked activity", "Checking activity")),
            (["device"], .init(.other, "Used device", "Using device")),
            (["thread"], .init(.agent, "Used chat", "Using chat")),
            (["watch"], .init(.other, "Watched job", "Watching job")),
            (["browser_login", "browser_sign_in"], .init(.login, "Filled login", "Filling login")),
            (["vault_new_password"], .init(.login, "Made password", "Making password")),
            (["vault_used"], .init(.login, "Used Passwords", "Using Passwords")),
            (["memory_recall"], .init(.memory, "Checked memory", "Checking memory")),
            (["memory_search"], .init(.memory, "Searched memory", "Searching memory")),
            (["memory_read"], .init(.memory, "Read memory", "Reading memory")),
            (["memory_remember"], .init(.memory, "Saved memory", "Saving memory")),
            (["memory_forget"], .init(.memory, "Forgot memory", "Forgetting memory")),
            (["grep"], .init(.fileSearch, "Searched code", "Searching code")),
            (["glob"], .init(.fileSearch, "Searched files", "Searching files")),
            (["agent", "task", "invoke_subagent"], .init(.agent, "Asked an agent", "Asking an agent")),
            (["delegate_task"], .init(.agent, "Delegated task", "Delegating task")),
            (["task_status"], .init(.agent, "Checked task", "Checking task")),
            (["task_cancel"], .init(.agent, "Cancelled task", "Cancelling task")),
            (["orchestrator_capabilities"], .init(.agent, "Checked agents", "Checking agents")),
            (["thread_list"], .init(.agent, "Listed chats", "Listing chats")),
            (["thread_read"], .init(.agent, "Read chat", "Reading chat")),
            (["thread_launch"], .init(.agent, "Started chat", "Starting chat")),
            (["thread_send"], .init(.agent, "Messaged chat", "Messaging chat")),
            (["agent_wait"], .init(.agent, "Heard from an agent", "Waiting for an agent")),
            (["image_generation"], .init(.other, "Made a picture", "Making a picture")),
            (["ask_question", "askuserquestion"], .init(.question, "Asked you", "Asking you")),
            (["compact"], .init(.other, "Chat compacted", "Compacting chat")),
            (["todowrite", "todo_write"], .init(.reasoning, "Updated plan", "Updating plan")),
        ]
        return Dictionary(uniqueKeysWithValues: groups.flatMap { names, meta in names.map { ($0, meta) } })
    }()

    // MARK: - Types

    /// Step kind in tie-break order when counts match.
    enum Category: Int, CaseIterable, Sendable {
        case act
        case site
        case search
        case login
        case edit
        case command
        case agent
        case read
        case fileSearch
        case memory
        case reasoning
        case tabs
        case question
        case other
        var symbol: String {
            switch self {
            case .command: "terminal"
            case .agent: "person.2"
            case .edit: "square.and.pencil"
            case .read: "eye"
            case .search, .fileSearch: "magnifyingglass"
            case .site: "globe"
            case .act: "cursorarrow.click"
            case .login: "key"
            case .tabs: "square.on.square"
            case .memory: "brain.head.profile"
            case .other: "wrench.and.screwdriver"
            case .question: "questionmark.bubble"
            case .reasoning: "checklist"
            }
        }
        var isUpkeep: Bool { self == .tabs || self == .reasoning || self == .other }
        func clause(for steps: [BrowserAskStep]) -> String {
            let n = steps.count
            let u = self == .edit || self == .read ? Set(steps.map { $0.detail ?? $0.id }).count : 0
            switch self {
            case .command: return OrbitAskWorkSummary.pick(n, "ran 1 command", "ran \(n) commands")
            case .edit: return OrbitAskWorkSummary.pick(u, "edited 1 file", "edited \(u) files")
            case .read: return OrbitAskWorkSummary.pick(u, "read 1 file", "read \(u) files")
            case .search: return String(localized: "searched the web")
            case .fileSearch: return String(localized: "searched files")
            case .site:
                let sites = Set(steps.compactMap(OrbitAskWorkSummary.site(of:)))
                if let only = sites.first, sites.count == 1 { return String(localized: "read \(only)") }
                let fallback = String(localized: "read the page")
                return sites.isEmpty ? fallback : String(localized: "read \(sites.count) sites")
            case .act:
                return steps.contains { $0.intent?.localizedCaseInsensitiveContains("fill") == true }
                    ? String(localized: "filled a form") : String(localized: "worked on the page")
            case .login: return String(localized: "used a saved login")
            case .agent: return String(localized: "asked other agents")
            case .tabs: return String(localized: "looked through tabs")
            case .memory: return String(localized: "checked memory")
            case .reasoning: return String(localized: "updated the plan")
            case .question: return String(localized: "asked you")
            case .other: return OrbitAskWorkSummary.pick(n, "took 1 step", "took \(n) steps")
            }
        }
    }

    private struct ToolMeta: Sendable {
        let category: Category
        let done: LocalizedStringResource
        let active: LocalizedStringResource
        var short: LocalizedStringResource?
        init(
            _ category: Category, _ done: LocalizedStringResource, _ active: LocalizedStringResource,
            _ short: LocalizedStringResource? = nil
        ) { (self.category, self.done, self.active, self.short) = (category, done, active, short) }
    }

    struct Lines: Hashable, Sendable {
        var added: Int
        var removed: Int
        init(added: Int, removed: Int) { (self.added, self.removed) = (added, removed) }
        init?(of steps: [BrowserAskStep]) {
            let changed = steps.filter { $0.addedLines != nil && !$0.isError }
            guard !changed.isEmpty else { return nil }
            added = changed.reduce(0) { $0 + ($1.addedLines ?? 0) }
            removed = changed.reduce(0) { $0 + ($1.removedLines ?? 0) }
        }
    }

    // MARK: - Variables

    let text: String
    let symbol: String
    var lines: Lines?
    var failedCount: Int = 0

    // MARK: - Actions - Classification

    static func normalizedToolName(_ toolName: String) -> String {
        let trimmed = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for prefix in ["mcp__ohm__", "ohm/", "ohm__"] where trimmed.hasPrefix(prefix) {
            return String(trimmed.dropFirst(prefix.count))
        }
        return trimmed
    }
    /// Whether `step` made the chat shorter, which is something that happened to the chat rather than work on the task.
    static func isCompaction(_ step: BrowserAskStep) -> Bool {
        normalizedToolName(step.toolName) == "compact" && !step.isError && step.wasInterrupted != true
    }
    /// Whether `step` saves a memory, which goes without saying unless it fails.
    static func isSilent(_ step: BrowserAskStep) -> Bool {
        normalizedToolName(step.toolName) == "memory_remember" && !step.isError && step.wasInterrupted != true
    }
    /// `turn` with only the steps a chat shows.
    static func withoutSilentSteps(_ turn: BrowserAskTurn) -> BrowserAskTurn {
        guard turn.steps.contains(where: isSilent) else { return turn }
        var shown = turn
        shown.steps.removeAll(where: isSilent)
        return shown
    }
    static func category(for toolName: String, kind: BrowserAskStepKind? = nil) -> Category {
        resolveMeta(for: toolName, kind: kind).category
    }
    static func activeActionLabel(for toolName: String, kind: BrowserAskStepKind? = nil) -> String {
        String(localized: resolveMeta(for: toolName, kind: kind).active)
    }
    static func label(of step: BrowserAskStep, isNamed: Bool) -> String {
        if let intent = intent(of: step) { return intent }
        let meta = resolveMeta(for: step.toolName, kind: step.kind)
        return String(localized: step.isActive ? meta.active : (isNamed ? meta.short : nil) ?? meta.done)
    }
    static func symbol(for toolName: String, kind: BrowserAskStepKind? = nil) -> String {
        if ["workspace_list", "locate", "workspace_locate"].contains(normalizedToolName(toolName)) {
            return "magnifyingglass"
        }
        return resolveMeta(for: toolName, kind: kind).category.symbol
    }
    static func intent(of step: BrowserAskStep) -> String? {
        let line = step.intent?.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line?.isEmpty == false ? line : nil
    }
    private static func site(of step: BrowserAskStep) -> String? {
        guard let detail = scrubbedDetail(for: step), !detail.contains(where: \.isWhitespace),
            let host = URL(string: detail.contains("://") ? detail : "https://\(detail)")?.host(), host.contains(".")
        else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
    private static func pick(
        _ count: Int, _ one: LocalizedStringResource, _ many: LocalizedStringResource
    ) -> String { String(localized: count == 1 ? one : many) }
    static func liveStepSummary(for step: BrowserAskStep) -> String {
        if isSilent(step) { return String(localized: "Thinking…") }
        if let intent = intent(of: step) { return intent }
        let label = activeActionLabel(for: step.toolName, kind: step.kind)
        guard let detail = scrubbedDetail(for: step) else { return "\(label)…" }
        let line = detail.split(whereSeparator: \.isNewline).first.map(String.init) ?? detail
        return "\(label) \(line.count > 64 ? String(line.prefix(63)) + "…" : line)"
    }
    static func scrubbedDetail(for step: BrowserAskStep) -> String? {
        guard let raw = step.detail?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let lower = raw.lowercased()
        let tool = step.toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let norm = normalizedToolName(step.toolName)
        let aliases = [tool, "ohm/\(tool)", norm, "ohm/\(norm)", "mcp__ohm__\(norm)", "ohm__\(norm)"]
        guard !aliases.contains(lower), !runtimePathMarkers.contains(where: lower.contains) else { return nil }
        return raw
    }
    static func describe(steps allSteps: [BrowserAskStep]) -> OrbitAskWorkSummary? {
        let steps = allSteps.filter { !isSilent($0) }
        guard !steps.isEmpty else { return nil }
        let interrupted = steps.filter { $0.wasInterrupted == true }
        let failed = steps.filter { $0.isError && $0.wasInterrupted != true }
        let done = steps.filter { !$0.isError && $0.wasInterrupted != true }
        // A failed command still ran; workarounds stay quiet beside primary actions.
        let told = done + failed.filter { category(for: $0.toolName, kind: $0.kind) == .command }
        var troubles: [String] = []
        if told.isEmpty, !failed.isEmpty { troubles.append(String(localized: "\(failed.count) failed")) }
        if !interrupted.isEmpty { troubles.append(String(localized: "\(interrupted.count) interrupted")) }
        let groups = Dictionary(grouping: told) { category(for: $0.toolName, kind: $0.kind) }
        let main = groups.keys.contains { !$0.isUpkeep } ? groups.filter { !$0.key.isUpkeep } : groups
        let ranked = main.sorted {
            $0.value.count != $1.value.count ? $0.value.count > $1.value.count : $0.key.rawValue < $1.key.rawValue
        }
        var clauses = ranked.prefix(3).map { $0.key.clause(for: $0.value) }
        if steps.count == 1, let intent = intent(of: steps[0]) { clauses = [intent] }
        if ranked.count > 3 { clauses.append(String(localized: "more")) }
        let text = (clauses + troubles).formatted(.list(type: .and, width: .standard))
        let symbol =
            ranked.isEmpty
            ? (failed.isEmpty ? "stop.circle" : "exclamationmark.triangle")
            : ranked.count == 1 ? ranked[0].key.symbol : Category.other.symbol
        return OrbitAskWorkSummary(
            text: text.prefix(1).uppercased() + text.dropFirst(), symbol: symbol, lines: Lines(of: done),
            failedCount: failed.count)
    }
    static func thoughtBlocks(from reasoning: String) -> [String] {
        // Older saved chats ran adjacent thought titles together with "****".
        reasoning.trimmingCharacters(in: .whitespacesAndNewlines).replacing("****", with: "**\n\n**")
            .components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
    static func thoughtLine(from reasoning: String) -> String {
        guard let latest = thoughtBlocks(from: reasoning).first else { return "" }
        let heading = thoughtHeadingRegex?
            .firstMatch(in: latest, range: NSRange(latest.startIndex..<latest.endIndex, in: latest))
            .flatMap { Range($0.range(at: 1), in: latest) }.map { String(latest[$0]) }
        return (heading ?? latest).replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "").replacingOccurrences(of: "`", with: "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    private static func resolveMeta(for toolName: String, kind: BrowserAskStepKind? = nil) -> ToolMeta {
        let name = normalizedToolName(toolName)
        if let exact = exactTools[name] ?? exactTools[name.replacing(/^browser_/, with: "")] { return exact }
        if let kind, let match = kindTools[kind] { return match }
        if let match = prefixTools.first(where: { name.hasPrefix($0.0) }) { return match.1 }
        let humanized = name.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        let title = LocalizedStringResource(
            stringLiteral: humanized.first.map { $0.uppercased() + humanized.dropFirst() } ?? toolName)
        return .init(.other, title, title)
    }
}
