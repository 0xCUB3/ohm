import Foundation

extension AgentToolCatalog {
    // MARK: - Static Variables

    private static let discovery: [String: Terms] = [
        "browser_repl": Terms(
            primary:
                "repl js javascript console network inspect transcript captions media video audio menu downloads history evaluate batch spaces adblock",
            secondary: "download", suggestions: "browser_js browser_eval repl"),
        "watch": Terms(primary: "download pr watch", secondary: "downloads"),
        "activity": Terms(
            primary: "activity", secondary: "history", suggestions: "activity_recent activity_search activity_read"),
        "ohm_diagnose": Terms(primary: "diagnose broken bug heal", secondary: "adblock repair"),
        "browser_screenshot": Terms(
            primary: "shot capture image pdf screenshot", suggestions: "browser_capture browser_pdf screenshot"),
        "browser_show": Terms(
            primary: "captcha 2fa mfa handoff hand show", suggestions: "browser_handoff browser_captcha"),
        "browser_navigate": Terms(
            primary: "reload chromium webkit engine navigate back forward",
            suggestions: "browser_goto browser_reload browser_back browser_forward navigate"),
        "browser_login": Terms(
            primary: "login passkey signin auth password", suggestions: "browser_signin browser_passkey login"),
        requestSecretToolName: Terms(primary: "secret token", secondary: "password"),
        askQuestionToolName: Terms(primary: "question ask"),
        visualsGuideToolName: Terms(primary: "visual visuals chart diagram"),
        "delegate_task": Terms(primary: "subagent delegate parallel"),
        "task_status": Terms(primary: "list delegated tasks", secondary: "subagent"),
        "task_cancel": Terms(tertiary: "subagent"),
        "orchestrator_capabilities": Terms(secondary: "delegate"),
        "thread": Terms(primary: "thread"),
        "schedule_task": Terms(primary: "cron schedule timer webhook"),
        "device": Terms(primary: "sim simulator emulator ios android device", suggestions: "simulator"),
        "computer": Terms(primary: "mac desktop app window computer", suggestions: "mac"),
        "memory": Terms(
            primary: "memory remember recall note",
            suggestions: "memory_search memory_recall memory_read memory_remember memory_forget"),
        "ohm_repair": Terms(primary: "repair", secondary: "heal"),
        "browser_snapshot": Terms(suggestions: "browser_snap snapshot"),
        "browser_act": Terms(suggestions: "browser_click browser_type browser_fill browser_press browser_scroll"),
        "browser_search": Terms(suggestions: "search"),
        "browser_fetch": Terms(suggestions: "fetch"),
        "browser_read": Terms(suggestions: "read"),
        "browser_open": Terms(suggestions: "open"),
        "browser_close": Terms(suggestions: "close"),
        "browser_tabs": Terms(suggestions: "tabs"),
    ]

    private static let replHelperSnippets: [String: String] = [
        "browser_evaluate": #"browser_repl({code: "return await evaluate('...')"})"#,
        "browser_console": #"browser_repl({code: "return await console()"})"#,
        "browser_network": #"browser_repl({code: "return await network()"})"#,
        "browser_inspect": #"browser_repl({code: "return await inspect({selector: '...'})"})"#,
        "browser_transcript": #"browser_repl({code: "return await transcript()"})"#,
        "browser_media": #"browser_repl({code: "return await media()"})"#,
        "browser_copy": #"browser_repl({code: "return await copy()"})"#,
        "browser_batch": #"browser_repl({code: "return await batch([...])"})"#,
        "browser_menu": #"browser_repl({code: "return await menu({list: 'commands'})"})"#,
        "browser_focus": #"browser_repl({code: "return await tabs.focus(tabID)"})"#,
        "browser_spaces": #"browser_repl({code: "return await spaces()"})"#,
        "browser_adblock": #"browser_repl({code: "return await adblock({action: 'status'})"})"#,
        "vault_new_password": #"browser_repl({code: "return await vault.newPassword()"})"#,
    ]

    static let entries = allTools.map(Entry.init)
    static let eagerEntries = eagerToolOrder.compactMap { name in entries.first { $0.name == name } }

    // MARK: - Types

    private struct Terms {
        var primary = ""
        var secondary = ""
        var tertiary = ""
        var suggestions = ""
    }

    /// The decoded schema is immutable JSON. Pack-dependent text is resolved for each request.
    struct Entry: @unchecked Sendable {
        // MARK: - Variables

        let definition: AgentToolDefinition
        var name: String { definition.name }
        let schema: [String: Any]
        let annotations: [String: Bool]
        let signature: String
        let schemaText: String
        let arguments: Set<String>
        let scores: [String: Int]
        let suggestions: Set<String>

        // MARK: - Initializers

        init(_ definition: AgentToolDefinition) {
            let name = definition.name
            self.definition = definition
            let terms = discovery[name] ?? Terms()
            suggestions = Set(terms.suggestions.split(separator: " ").map(String.init))
            scores = Dictionary(
                uniqueKeysWithValues: [terms.primary, terms.secondary, terms.tertiary].enumerated().flatMap {
                    rank, group in
                    group.split(separator: " ").map { (String($0), 60 - rank * 10) }
                })
            var hints: [String: Bool] = [:]
            if definition.isReadOnly {
                hints["readOnlyHint"] = true
                if definition.isDestructive { hints["destructiveHint"] = true }
            } else {
                // MCP defaults destructiveHint and openWorldHint to true when omitted.
                hints["destructiveHint"] = definition.isDestructive
                hints["openWorldHint"] = false
            }
            if definition.isIdempotent { hints["idempotentHint"] = true }
            annotations = hints
            schemaText = definition.inputSchemaJSON.lowercased()
            schema = OhmJSON.parseObject(definition.inputSchemaJSON) ?? ["type": "object"]
            let props = schema["properties"] as? [String: Any] ?? [:]
            arguments = Set(props.keys)
            let required = Set((schema["required"] as? [String]) ?? [])
            let parts = props.keys.sorted { lhs, rhs in
                let lReq = required.contains(lhs)
                let rReq = required.contains(rhs)
                return lReq != rReq ? lReq : lhs < rhs
            }.map { key -> String in
                let opt = required.contains(key) ? "" : "?"
                if let prop = props[key] as? [String: Any], let vals = prop["enum"] as? [String], vals.count <= 6 {
                    return "\(key)\(opt):\(vals.joined(separator: "|"))"
                }
                return "\(key)\(opt)"
            }
            signature = "\(name)(\(parts.joined(separator: ", ")))"
        }

        // MARK: - Actions - Discovery

        func tool(description: String) -> [String: Any] {
            var tool: [String: Any] = ["name": name, "description": description, "inputSchema": schema]
            if !annotations.isEmpty { tool["annotations"] = annotations }
            return tool
        }
    }

    // MARK: - Actions - Discovery

    static func visibleEntries(allowed: Set<String>?, context: AgentPolicyContext) async -> [Entry] {
        let mode = await context.currentPermissions().mode
        return entries.filter { entry in
            guard allowed?.contains(entry.name) ?? true, !context.excludedToolNames.contains(entry.name) else {
                return false
            }
            guard selfHealToolNames.contains(entry.name) else { return true }
            guard context.allowInternalAskTools, !context.isPrivateSpace else { return false }
            return entry.name != "ohm_repair" || mode != .look
        }
    }

    static func unknownToolHint(for name: String, allowed: Set<String>?, context: AgentPolicyContext) async -> String? {
        let eligible = await visibleEntries(allowed: allowed, context: context)
        if let snippet = replHelperSnippets[name], !context.excludedToolNames.contains(name),
            eligible.contains(where: { $0.name == "browser_repl" })
        {
            return "\(name) runs inside browser_repl. Use: \(snippet)"
        }
        let lower = name.lowercased()
        let alias = eligible.first { $0.suggestions.contains(lower) }?.name
        guard
            let match = alias
                ?? closestName(
                    to: lower, among: eligible.map(\.name).filter { $0 != name },
                    limit: { max(2, min(4, $0.count / 4)) })
        else { return nil }
        let call = eagerToolNames.contains(match) ? "\(match)(...)" : #"tool_call({name: "\#(match)", arguments: {}})"#
        return "Did you mean '\(match)'? Use \(call)."
    }

    /// Keep the first match on ties. Only visit the diagonal band within the remaining edit budget.
    package static func closestName(
        to input: String, among candidates: some Sequence<String>, limit: (String) -> Int = { _ in 2 }
    ) -> String? {
        let lower = input.lowercased()
        var best: String?
        var budget = Int.max
        for name in candidates {
            let bound = min(budget, limit(name))
            let target = Array(name.lowercased())
            let source = Array(lower.prefix(target.count + bound + 1))
            guard abs(source.count - target.count) <= bound else { continue }
            var row = Array(0...target.count)
            for (i, letter) in source.enumerated() {
                let start = max(0, i - bound)
                var diagonal = row[start]
                row[start] = start == 0 ? i + 1 : bound + 1
                for j in start..<min(target.count, i + bound + 1) {
                    let above = row[j + 1]
                    row[j + 1] = min(above + 1, row[j] + 1, diagonal + (letter == target[j] ? 0 : 1))
                    diagonal = above
                }
            }
            let distance = row[target.count]
            guard distance <= bound else { continue }
            if distance == 0 { return name }
            best = name
            budget = distance - 1
        }
        return best
    }
}
