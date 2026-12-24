import Foundation
import OhmCore

/// Human-readable tool labels, SF Symbols, summary grouping, and detail scrubbing
/// shared across macOS and iOS Ask timelines.
struct OrbitAskWorkSummary: Equatable, Sendable {
    // MARK: - Static Variables

    private static let thoughtHeadingRegex = try? NSRegularExpression(
        pattern: #"^\s*\*\*([^*\r\n]+)\*\*[ \t]*(?:\r?\n|$)"#
    )

    /// A browser tool goes by its name without `browser_`, but where that names another tool too.
    private static let exactTools: [String: ToolMeta] = [
        "focus": ToolMeta(category: .tabs, done: "Focused tab", active: "Focusing tab"),
        "tabs": ToolMeta(category: .tabs, done: "Listed tabs", active: "Listing tabs"),
        "close": ToolMeta(category: .tabs, done: "Closed tab", active: "Closing tab"),
        "navigate": ToolMeta(category: .site, done: "Navigated", active: "Navigating"),
        "console": ToolMeta(category: .site, done: "Checked console", active: "Checking console"),
        "network": ToolMeta(category: .site, done: "Checked network", active: "Checking network"),
        "spaces": ToolMeta(category: .tabs, done: "Checked spaces", active: "Checking spaces"),
        "fetch": ToolMeta(category: .site, done: "Fetched page", active: "Fetching page"),
        "webfetch": ToolMeta(category: .site, done: "Fetched page", active: "Fetching page"),
        "web_fetch": ToolMeta(category: .site, done: "Fetched page", active: "Fetching page"),
        "open": ToolMeta(category: .site, done: "Opened tab", active: "Opening tab"),
        "search": ToolMeta(category: .search, done: "Searched web", active: "Searching web"),
        "websearch": ToolMeta(category: .search, done: "Searched web", active: "Searching web"),
        "web_search": ToolMeta(category: .search, done: "Searched web", active: "Searching web"),
        "snapshot": ToolMeta(category: .site, done: "Inspected page", active: "Inspecting page"),
        "browser_read": ToolMeta(category: .site, done: "Read page", active: "Reading page"),
        "browser_transcript": ToolMeta(category: .site, done: "Read captions", active: "Reading captions"),
        "browser_copy": ToolMeta(category: .site, done: "Opened hidden copy", active: "Opening hidden copy"),
        "browser_show": ToolMeta(category: .site, done: "Showed place", active: "Showing place"),
        "act": ToolMeta(category: .act, done: "Interacted with page", active: "Interacting with page"),
        "batch": ToolMeta(category: .act, done: "Interacted with page", active: "Interacting with page"),
        "repl": ToolMeta(category: .site, done: "Ran page script", active: "Running page script"),
        "evaluate": ToolMeta(category: .site, done: "Ran page script", active: "Running page script"),
        "screenshot": ToolMeta(category: .site, done: "Captured screenshot", active: "Capturing screenshot"),
        "read": ToolMeta(category: .read, done: "Read file", active: "Reading", short: "Read"),
        "read_file": ToolMeta(category: .read, done: "Read file", active: "Reading", short: "Read"),
        "view_image": ToolMeta(category: .read, done: "Read file", active: "Reading", short: "Read"),
        "workspace_read": ToolMeta(category: .read, done: "Read file", active: "Reading", short: "Read"),
        "write": ToolMeta(category: .edit, done: "Edited file", active: "Editing", short: "Edited"),
        "edit": ToolMeta(category: .edit, done: "Edited file", active: "Editing", short: "Edited"),
        "multiedit": ToolMeta(category: .edit, done: "Edited file", active: "Editing", short: "Edited"),
        "edit_file": ToolMeta(category: .edit, done: "Edited file", active: "Editing", short: "Edited"),
        "write_file": ToolMeta(category: .edit, done: "Edited file", active: "Editing", short: "Edited"),
        "workspace_write": ToolMeta(category: .edit, done: "Edited file", active: "Editing", short: "Edited"),
        "workspace_edit": ToolMeta(category: .edit, done: "Edited file", active: "Editing", short: "Edited"),
        "workspace_create": ToolMeta(category: .other, done: "Created project", active: "Creating project"),
        "workspace_list": ToolMeta(category: .read, done: "Listed files", active: "Listing files"),
        "workspace_locate": ToolMeta(category: .read, done: "Located project", active: "Locating project"),
        "locate": ToolMeta(category: .read, done: "Listed files", active: "Listing files"),
        "workspace_run": ToolMeta(category: .command, done: "Ran command", active: "Running", short: "Ran"),
        "browser_sign_in": ToolMeta(category: .login, done: "Signed in", active: "Signing in"),
        "vault_new_password": ToolMeta(category: .login, done: "Made password", active: "Making password"),
        "vault_used": ToolMeta(category: .login, done: "Used Passwords", active: "Using Passwords"),
        "memory_recall": ToolMeta(category: .memory, done: "Checked memory", active: "Checking memory"),
        "memory_search": ToolMeta(category: .memory, done: "Searched memory", active: "Searching memory"),
        "memory_read": ToolMeta(category: .memory, done: "Read memory", active: "Reading memory"),
        "memory_remember": ToolMeta(category: .memory, done: "Saved memory", active: "Saving memory"),
        "memory_forget": ToolMeta(category: .memory, done: "Forgot memory", active: "Forgetting memory"),
        "grep": ToolMeta(category: .fileSearch, done: "Searched code", active: "Searching code"),
        "glob": ToolMeta(category: .fileSearch, done: "Searched files", active: "Searching files"),
        "curl": ToolMeta(category: .command, done: "Ran command", active: "Running", short: "Ran"),
        "bash": ToolMeta(category: .command, done: "Ran command", active: "Running", short: "Ran"),
        "shell": ToolMeta(category: .command, done: "Ran command", active: "Running", short: "Ran"),
        "run": ToolMeta(category: .command, done: "Ran command", active: "Running", short: "Ran"),
        "exec": ToolMeta(category: .command, done: "Ran command", active: "Running", short: "Ran"),
        "terminal": ToolMeta(category: .command, done: "Ran command", active: "Running", short: "Ran"),
        "agent": ToolMeta(category: .agent, done: "Asked an agent", active: "Asking an agent"),
        "task": ToolMeta(category: .agent, done: "Asked an agent", active: "Asking an agent"),
        "invoke_subagent": ToolMeta(category: .agent, done: "Asked an agent", active: "Asking an agent"),
        "delegate_task": ToolMeta(category: .agent, done: "Delegated task", active: "Delegating task"),
        "task_status": ToolMeta(category: .agent, done: "Checked task", active: "Checking task"),
        "task_cancel": ToolMeta(category: .agent, done: "Cancelled task", active: "Cancelling task"),
        "orchestrator_capabilities": ToolMeta(category: .agent, done: "Checked agents", active: "Checking agents"),
        "thread_list": ToolMeta(category: .agent, done: "Listed chats", active: "Listing chats"),
        "thread_read": ToolMeta(category: .agent, done: "Read chat", active: "Reading chat"),
        "thread_launch": ToolMeta(category: .agent, done: "Started chat", active: "Starting chat"),
        "thread_send": ToolMeta(category: .agent, done: "Messaged chat", active: "Messaging chat"),
        "agent_wait": ToolMeta(category: .agent, done: "Heard from an agent", active: "Waiting for an agent"),
        "image_generation": ToolMeta(category: .other, done: "Made a picture", active: "Making a picture"),
        "compact": ToolMeta(category: .other, done: "Compacted the chat", active: "Compacting the chat"),
        "todowrite": ToolMeta(category: .reasoning, done: "Updated plan", active: "Updating plan"),
        "todo_write": ToolMeta(category: .reasoning, done: "Updated plan", active: "Updating plan"),
    ]

    // MARK: - Types

    /// What a step was for, in the order equally common ones are told.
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
            case .reasoning: "checklist"
            }
        }

        /// Whether the step only prepared others, which go without saying beside them.
        var isUpkeep: Bool { self == .tabs || self == .reasoning || self == .other }

        /// What `steps` of this kind came to together.
        func clause(for steps: [BrowserAskStep]) -> String {
            switch self {
            case .command:
                return steps.count == 1
                    ? String(localized: "ran 1 command")
                    : String(localized: "ran \(steps.count) commands")
            case .edit:
                let count = Set(steps.map { $0.detail ?? $0.id }).count
                return count == 1 ? String(localized: "edited 1 file") : String(localized: "edited \(count) files")
            case .read:
                let count = Set(steps.map { $0.detail ?? $0.id }).count
                return count == 1 ? String(localized: "read 1 file") : String(localized: "read \(count) files")
            case .search: return String(localized: "searched the web")
            case .fileSearch: return String(localized: "searched files")
            case .site:
                let sites = Set(steps.compactMap(OrbitAskWorkSummary.site(of:)))
                if let only = sites.first, sites.count == 1 { return String(localized: "read \(only)") }
                return sites.isEmpty
                    ? String(localized: "read the page") : String(localized: "read \(sites.count) sites")
            case .act:
                return steps.contains { $0.intent?.localizedCaseInsensitiveContains("fill") == true }
                    ? String(localized: "filled a form") : String(localized: "worked on the page")
            case .login: return String(localized: "used a saved login")
            case .agent: return String(localized: "asked other agents")
            case .tabs: return String(localized: "looked through tabs")
            case .memory: return String(localized: "checked memory")
            case .reasoning: return String(localized: "updated the plan")
            case .other:
                return steps.count == 1
                    ? String(localized: "took 1 step") : String(localized: "took \(steps.count) steps")
            }
        }
    }

    private struct ToolMeta: Sendable {
        let category: Category
        let done: LocalizedStringResource
        let active: LocalizedStringResource
        /// What it did, before the name of what it did it to.
        var short: LocalizedStringResource?
    }

    /// The lines steps put into files and took out of them.
    struct Lines: Hashable, Sendable {
        var added: Int
        var removed: Int

        init(added: Int, removed: Int) {
            self.added = added
            self.removed = removed
        }

        /// Nil when none of `steps` changed a file.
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
        String(localized: resolveMeta(for: toolName, kind: kind).done)
    }

    static func activeActionLabel(for toolName: String, kind: BrowserAskStepKind? = nil) -> String {
        String(localized: resolveMeta(for: toolName, kind: kind).active)
    }

    /// What `step` does or did, in the agent's words or else the tool's.
    static func label(of step: BrowserAskStep, isNamed: Bool) -> String {
        if let intent = intent(of: step) { return intent }
        let meta = resolveMeta(for: step.toolName, kind: step.kind)
        return String(localized: step.isActive ? meta.active : (isNamed ? meta.short : nil) ?? meta.done)
    }

    static func symbol(for toolName: String, kind: BrowserAskStepKind? = nil) -> String {
        let name = normalizedToolName(toolName)
        if name == "workspace_list" || name == "locate" || name == "workspace_locate" {
            return "magnifyingglass"
        }
        return resolveMeta(for: toolName, kind: kind).category.symbol
    }

    /// What the agent says a step is for, on one line, or nil when it didn't say.
    static func intent(of step: BrowserAskStep) -> String? {
        let line = step.intent?.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line?.isEmpty == false ? line : nil
    }

    /// The website a step's target names, without its `www`.
    fileprivate static func site(of step: BrowserAskStep) -> String? {
        guard let detail = scrubbedDetail(for: step), !detail.contains(where: \.isWhitespace),
            let host = URL(string: detail.contains("://") ? detail : "https://\(detail)")?.host(), host.contains(".")
        else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    static func liveStepSummary(for step: BrowserAskStep) -> String {
        if let intent = intent(of: step) { return intent }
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

    /// Says what the steps came to, such as "Read 4 sites and filled a form", while keeping failed and interrupted
    /// ones apart from what was done.
    static func describe(steps: [BrowserAskStep]) -> OrbitAskWorkSummary? {
        guard !steps.isEmpty else { return nil }
        let interrupted = steps.filter { $0.wasInterrupted == true }
        let failed = steps.filter { $0.isError && $0.wasInterrupted != true }
        let done = steps.filter { !$0.isError && $0.wasInterrupted != true }
        // A command that failed still ran, and what the agent then worked around goes without saying.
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
            failedCount: failed.count, interruptedCount: interrupted.count)
    }

    static func thoughtBlocks(from reasoning: String) -> [String] {
        reasoning.trimmingCharacters(in: .whitespacesAndNewlines)
            // Chats saved before each thought had a paragraph of its own ran one title into the next.
            .replacing("****", with: "**\n\n**")
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// A thought's title, or its first words when it has none.
    static func thoughtLine(from reasoning: String) -> String {
        guard let latest = thoughtBlocks(from: reasoning).first else { return "" }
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
        if let exact = exactTools[name] ?? exactTools[name.replacing(/^browser_/, with: "")] { return exact }
        if let kind {
            switch kind {
            case .browser: return ToolMeta(category: .site, done: "Used browser", active: "Using browser")
            case .webSearch: return ToolMeta(category: .search, done: "Searched web", active: "Searching web")
            case .codeSearch: return ToolMeta(category: .fileSearch, done: "Searched code", active: "Searching code")
            case .fetch: return ToolMeta(category: .site, done: "Fetched page", active: "Fetching page")
            case .memory: return ToolMeta(category: .memory, done: "Checked memory", active: "Checking memory")
            case .read: return ToolMeta(category: .read, done: "Read file", active: "Reading", short: "Read")
            case .edit: return ToolMeta(category: .edit, done: "Edited file", active: "Editing", short: "Edited")
            case .command: return ToolMeta(category: .command, done: "Ran command", active: "Running", short: "Ran")
            case .agent: return ToolMeta(category: .agent, done: "Asked an agent", active: "Asking an agent")
            case .mcp, .other: break
            }
        }
        if name.hasPrefix("browser_") {
            return ToolMeta(category: .site, done: "Used browser", active: "Using browser")
        }
        if name.hasPrefix("vault_") {
            return ToolMeta(category: .login, done: "Checked saved logins", active: "Checking saved logins")
        }
        if name.hasPrefix("memory_") {
            return ToolMeta(category: .memory, done: "Checked memory", active: "Checking memory")
        }
        if name.hasPrefix("workspace_") {
            return ToolMeta(category: .read, done: "Read file", active: "Reading", short: "Read")
        }
        let humanized = name.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        let label = humanized.first.map { $0.uppercased() + humanized.dropFirst() } ?? toolName
        let title = LocalizedStringResource(stringLiteral: label)
        return ToolMeta(category: .other, done: title, active: title)
    }
}
