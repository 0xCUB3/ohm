import Foundation
import OhmCore

/// Reads what an agent's calls ran, changed and found from the lines it prints, each agent in its own words, so a chat
/// shows the same for all of them. What Ohm's own tools say of a login, a memory or an app stays out of it.
struct AgentWorkReader {
    // MARK: - Types

    private struct Call {
        let tool: String
        let kind: HarnessToolKind
        let isOhms: Bool
        var file: String?
        var isPrivate: Bool {
            isOhms && (tool.hasPrefix("vault_") || tool.hasPrefix("memory_") || tool.hasPrefix("computer"))
        }
        var isEval: Bool { tool == "browser_evaluate" || tool == "browser_repl" }
        var isQuestion: Bool { UserQuestionRequest.isAsked(by: tool) }
    }

    // MARK: - Variables

    private var calls: [String: Call] = [:]
    private var files: [String: String] = [:]  // Whole files read or written, used to diff full rewrites.
    private var hasPlan = false

    // MARK: - Actions - Agents

    /// One line of Claude Code's `stream-json`.
    mutating func claude(_ record: [String: Any]) -> [HarnessEvent] {
        guard let content = (record["message"] as? [String: Any])?["content"] as? [[String: Any]] else { return [] }
        return content.compactMap { item in
            switch item["type"] as? String {
            case "tool_use":
                guard let id = item["id"] as? String, let used = item["name"] as? String else { return nil }
                let input = item["input"] as? [String: Any]
                let name = HarnessToolKind.stepName(used, input)
                return started(id, tool: name, kind: ClaudeCodeHarness.toolDetail(name: name, input: input).kind, input)
            case "tool_result":
                guard let id = item["tool_use_id"] as? String else { return nil }
                return finished(id, result: item["content"], details: record["tool_use_result"] as? [String: Any])
            default: return nil
            }
        }
    }

    /// One notification of Codex's app-server.
    mutating func codex(_ method: String, _ params: [String: Any]?) -> [HarnessEvent] {
        switch method {
        case "item/started", "item/completed":
            return (params?["item"] as? [String: Any]).map { codexItem($0, isDone: method == "item/completed") } ?? []
        case "item/commandExecution/outputDelta":
            guard let id = params?["itemId"] as? String, let chunk = params?["delta"] as? String, !chunk.isEmpty else {
                return []
            }
            return [.toolCallOutput(callID: id, chunk)]
        case "turn/plan/updated": return plan(params?["plan"], text: "step")
        default: return []
        }
    }

    /// One line of `codex exec --json`.
    mutating func codexExec(_ record: [String: Any]) -> [HarnessEvent] {
        guard let type = record["type"] as? String, type == "item.started" || type == "item.completed",
            let item = record["item"] as? [String: Any]
        else { return [] }
        return codexItem(item, isDone: type == "item.completed")
    }

    /// One `session/update` of an agent that speaks ACP.
    mutating func acp(_ notification: [String: Any]) -> [HarnessEvent] {
        guard let params = notification["params"] as? [String: Any] else { return [] }
        let update = params["update"] as? [String: Any] ?? params
        let type = update["sessionUpdate"] as? String
        if type == "plan" { return plan(update["entries"], text: "content") }
        guard type == "tool_call" || type == "tool_call_update", let id = update["toolCallId"] as? String else {
            return []
        }
        var input = update["rawInput"] as? [String: Any]
        let tool = (input?["ToolName"] ?? input?["toolName"]) as? String ?? update["title"] as? String
        input = (input?["Arguments"] as? [String: Any] ?? input?["arguments"] as? [String: Any]) ?? input
        var events: [HarnessEvent] = []
        if calls[id] == nil || input != nil,
            let event = started(
                id, tool: tool ?? calls[id]?.tool ?? "",
                kind: Self.acpKind(update["kind"] as? String) ?? calls[id]?.kind ?? .other, input)
        {
            events.append(event)
        }
        let content = update["content"] as? [[String: Any]] ?? []
        let changes = content.compactMap { part -> AgentFileChange? in
            guard part["type"] as? String == "diff", let path = part["path"] as? String,
                let new = part["newText"] as? String
            else { return nil }
            let old = part["oldText"] as? String
            return AgentFileChange(path: path, kind: old == nil ? .added : .changed, from: old ?? "", to: new)
        }
        if !changes.isEmpty { events.append(.toolCallWork(callID: id, AgentStepWork(changes: changes))) }
        let output: Any? = content.isEmpty ? update["rawOutput"] : content.compactMap { $0["content"] }
        if let output, let event = finished(id, result: output) { events.append(event) }
        return events
    }

    /// One line of Pi's.
    mutating func pi(_ record: [String: Any]) -> [HarnessEvent] {
        guard let id = record["toolCallId"] as? String else { return [] }
        switch record["type"] as? String {
        case "tool_execution_start":
            let name = PiHarness.plainToolName(record["toolName"] as? String ?? "tool")
            let input = record["args"] as? [String: Any]
            return Self.list(
                started(id, tool: name, kind: ClaudeCodeHarness.toolDetail(name: name, input: input).kind, input))
        case "tool_execution_update": return Self.list(finished(id, result: record["partialResult"]))
        case "tool_execution_end": return Self.list(finished(id, result: record["result"]))
        default: return []
        }
    }

    // MARK: - Actions - Calls

    private mutating func started(
        _ id: String, tool: String, kind: HarnessToolKind, _ input: [String: Any]?
    ) -> HarnessEvent? {
        var effectiveTool = tool
        var effectiveInput = input
        var effectiveKind = kind
        if HarnessToolKind.canonicalOhmToolName(tool) == AgentToolCatalog.toolCallToolName,
            let nested = input?["name"] as? String, !nested.isEmpty
        {
            effectiveTool = nested
            effectiveInput = input?["arguments"] as? [String: Any]
            effectiveKind = ClaudeCodeHarness.toolDetail(name: nested, input: effectiveInput).kind
        }
        let call = Call(
            tool: HarnessToolKind.canonicalOhmToolName(effectiveTool),
            kind: HarnessToolKind.ohmToolKind(for: effectiveTool) ?? effectiveKind,
            isOhms: HarnessToolKind.isOhmToolName(effectiveTool),
            file: effectiveInput?["startLine"] == nil && effectiveInput?["endLine"] == nil
                ? effectiveInput.flatMap(Self.path) : nil)
        calls[id] = call
        guard !call.isPrivate, let effectiveInput else { return nil }
        var work = Self.given(effectiveInput, to: call)
        if call.kind == .edit, let path = Self.path(in: effectiveInput) {
            let content = effectiveInput["content"] as? String
            if let content, let old = files[path] {
                work.changes = [AgentFileChange(path: path, from: old, to: content)]
            }
            files[path] = content
        }
        return self.work(work, of: id)
    }
    private mutating func finished(_ id: String, result: Any?, details: [String: Any]? = nil) -> HarnessEvent? {
        guard let call = calls[id], !call.isPrivate else { return nil }
        let text = Self.text(of: result)
        if call.tool == "workspace_read", let path = call.file, let read = text.flatMap(OhmJSON.parseObject),
            read["truncated"] as? Bool != true
        {
            files[path] = read["content"] as? String
        }
        return work(Self.found(text, details: details, by: call), of: id)
    }
    private func work(_ work: AgentStepWork, of id: String) -> HarnessEvent? {
        work == AgentStepWork() ? nil : .toolCallWork(callID: id, work)
    }
    private static func list(_ event: HarnessEvent?) -> [HarnessEvent] { event.map { [$0] } ?? [] }

    private mutating func codexItem(_ item: [String: Any], isDone: Bool) -> [HarnessEvent] {
        guard let id = item["id"] as? String, let type = item["type"] as? String else { return [] }
        var work = AgentStepWork()
        switch type {
        case "command_execution", "commandExecution":
            work.command = (item["command"] as? String).map(HarnessToolKind.innerCommand)
            if isDone {
                work.exitCode = item["exitCode"] as? Int ?? item["exit_code"] as? Int
                (item["aggregatedOutput"] as? String ?? item["aggregated_output"] as? String)
                    .map { work.append(output: $0) }
            }
        case "file_change", "fileChange":
            work.changes = (item["changes"] as? [[String: Any]] ?? []).compactMap(Self.codexChange)
        case "collabAgentToolCall":
            work.input = item["prompt"] as? String
            if isDone {
                let states = item["agentsStates"] as? [String: [String: Any]] ?? [:]
                let said = states.values.compactMap { $0["message"] as? String }
                if !said.isEmpty { work.append(output: said.joined(separator: "\n\n")) }
            }
        case "subAgentActivity", "SubAgentActivity":
            let label = CodexHarness.subAgentLabel(from: item)
            let threadID = SubprocessLifecycle.sanitizedNonEmpty(item["agentThreadId"] as? String)
            let detail = threadID.map { "\(label) (\($0))" } ?? label
            if isDone {
                let output =
                    SubprocessLifecycle.sanitizedNonEmpty(item["summary"] as? String)
                    ?? SubprocessLifecycle.sanitizedNonEmpty(item["message"] as? String)
                    ?? detail
                work.append(output: output)
            } else {
                work.input = SubprocessLifecycle.sanitizedNonEmpty(item["prompt"] as? String) ?? detail
            }
        case "web_search", "webSearch": work.links = Self.links(in: item["results"])
        case "mcp_tool_call", "mcpToolCall":
            let input =
                item["arguments"] as? [String: Any] ?? (item["arguments"] as? String).flatMap(OhmJSON.parseObject)
            let tool = HarnessToolKind.stepName(
                item["tool"] as? String ?? type, input, server: item["server"] as? String)
            let named = (item["server"] as? String ?? "").lowercased() == "ohm" ? "ohm/" + tool : tool
            let given = started(id, tool: named, kind: .mcp, input ?? [:])
            return Self.list(isDone ? finished(id, result: item["result"]) : given)
        default: break
        }
        return Self.list(self.work(work, of: id))
    }

    private static func codexChange(_ change: [String: Any]) -> AgentFileChange? {
        guard let path = change["path"] as? String, let diff = change["diff"] as? String else { return nil }
        let kind = change["kind"] as? [String: Any]
        return switch kind?["type"] as? String ?? change["kind"] as? String {
        case "add": AgentFileChange(path: path, kind: .added, from: "", to: diff)
        case "delete": AgentFileChange(path: path, kind: .deleted, from: diff, to: "")
        default: AgentFileChange(path: kind?["move_path"] as? String ?? path, kind: .changed, patch: diff)
        }
    }

    private mutating func plan(_ steps: Any?, text: String) -> [HarnessEvent] {
        let plan = Self.plan(steps, text: text)
        guard !plan.isEmpty else { return [] }
        defer { hasPlan = true }
        let work: HarnessEvent = .toolCallWork(callID: "plan", AgentStepWork(plan: plan))
        guard !hasPlan else { return [work] }
        return [
            .toolCallStarted(name: "TodoWrite", callID: "plan"),
            .toolCallDetail(callID: "plan", kind: .reasoning, target: nil, count: nil),
            .toolCallFinished(name: "TodoWrite", callID: "plan", isError: false), work,
        ]
    }

    // MARK: - Actions - What a call says

    private static func nonEmpty(
        _ d: [String: Any], _ k1: String, _ k2: String? = nil, _ k3: String? = nil
    ) -> String? {
        if let v = d[k1] as? String, !v.isEmpty { return v }
        if let k2, let v = d[k2] as? String, !v.isEmpty { return v }
        if let k3, let v = d[k3] as? String, !v.isEmpty { return v }
        return nil
    }
    private static func path(in input: [String: Any]) -> String? {
        nonEmpty(input, "file_path", "path", "notebook_path") ?? nonEmpty(input, "target_file")
    }

    private static func given(_ input: [String: Any], to call: Call) -> AgentStepWork {
        if call.isQuestion { return AgentStepWork(input: (try? UserQuestionRequest(toolArguments: input))?.text) }
        switch call.kind {
        case .command:
            let cmd = nonEmpty(input, "command", "cmd") ?? (input["command"] as? [String])?.joined(separator: " ")
            return AgentStepWork(command: cmd.map(HarnessToolKind.innerCommand))
        case .edit:
            guard let path = path(in: input) else { return AgentStepWork() }
            let parts = (input["edits"] as? [[String: Any]] ?? [input]).compactMap { edit -> AgentFileChange? in
                let oldVal = edit["old_string"] ?? edit["oldText"] ?? edit["old_text"]
                guard let old = oldVal as? String else { return nil }
                let newVal = edit["new_string"] ?? edit["newText"] ?? edit["new_text"]
                return AgentFileChange(path: path, from: old, to: newVal as? String ?? "", isPart: true)
            }
            if !parts.isEmpty {
                let patch = parts.map(\.patch).joined(separator: "\n")
                return AgentStepWork(changes: [AgentFileChange(path: path, kind: .changed, patch: patch)])
            }
            return AgentStepWork(
                changes: nonEmpty(input, "content", "new_source").map {
                    [AgentFileChange(path: path, kind: .added, from: "", to: $0)]
                } ?? [])
        case .reasoning: return AgentStepWork(plan: plan(input["todos"], text: "content"))
        case .agent: return AgentStepWork(input: nonEmpty(input, "prompt"))
        case .browser:
            let page = AgentStepWork.Page(
                address: nonEmpty(input, "url").map(HarnessToolKind.scrubURLTarget),
                tabID: nonEmpty(input, "tabID").flatMap(UUID.init(uuidString:)))
            return AgentStepWork(
                input: call.isEval ? nonEmpty(input, "code", "script", "expression") : nil,
                page: page == .init() ? nil : page)
        case .fetch:
            let page = nonEmpty(input, "url").map { AgentStepWork.Page(address: HarnessToolKind.scrubURLTarget($0)) }
            return AgentStepWork(page: page)
        case .mcp where !call.isOhms, .other where !call.isOhms:
            let shown = input.filter { $0.key != "intent" }
            return AgentStepWork(input: shown.isEmpty ? nil : json(shown))
        case .read, .webSearch, .codeSearch, .memory, .mcp, .other: return AgentStepWork()
        }
    }

    private static func found(_ text: String?, details: [String: Any]?, by call: Call) -> AgentStepWork {
        if call.isQuestion {
            return AgentStepWork(output: UserQuestionResponse.summary(ofResult: text, details: details))
        }
        let object: [String: Any]? =
            if call.isOhms, let text {
                OhmJSON.parseObject(text)
                    ?? text.split(separator: "\n", maxSplits: 1).first.flatMap { OhmJSON.parseObject(String($0)) }
            } else {
                nil
            }
        switch call.kind {
        case .command:
            if let object {
                let (out, err) = (object["stdout"] as? String ?? "", object["stderr"] as? String ?? "")
                let printed = out.isEmpty ? err : err.isEmpty ? out : out + "\n" + err
                return AgentStepWork(output: printed, exitCode: object["exitCode"] as? Int)
            }
            guard let text else { return AgentStepWork() }
            if let failed = text.prefixMatch(of: /Exit code (\d+)\n?/) {
                return AgentStepWork(output: String(text[failed.range.upperBound...]), exitCode: Int(failed.1))
            }
            return AgentStepWork(output: text)
        case .edit:
            guard let hunks = details?["structuredPatch"] as? [[String: Any]], !hunks.isEmpty,
                let path = details?["filePath"] as? String
            else { return AgentStepWork() }
            let patch = hunks.map { hunk in
                let old = "\(hunk["oldStart"] as? Int ?? 1),\(hunk["oldLines"] as? Int ?? 1)"
                let new = "\(hunk["newStart"] as? Int ?? 1),\(hunk["newLines"] as? Int ?? 1)"
                let h = "@@ -\(old) +\(new) @@"
                let lines = hunk["lines"] as? [String] ?? []
                return lines.isEmpty ? h : h + "\n" + lines.joined(separator: "\n")
            }.joined(separator: "\n")
            return AgentStepWork(changes: [AgentFileChange(path: path, kind: .changed, patch: patch)])
        case .read:
            if let file = details?["file"] as? [String: Any], let content = file["content"] as? String {
                return AgentStepWork(output: content, firstLine: file["startLine"] as? Int ?? 1)
            }
            if let object {
                let content = object["content"] as? String
                let names = (object["entries"] as? [[String: Any]])?.compactMap { $0["relativePath"] as? String }
                return AgentStepWork(
                    output: content ?? names?.joined(separator: "\n"), firstLine: content == nil ? nil : 1)
            }
            return AgentStepWork(output: text)
        case .webSearch: return AgentStepWork(links: links(in: text))
        case .browser, .fetch:
            guard let object else { return AgentStepWork() }
            let page = AgentStepWork.Page(
                title: object["title"] as? String,
                address: ((object["finalURL"] ?? object["url"]) as? String).map(HarnessToolKind.scrubURLTarget),
                tabID: ((object["tabID"] ?? object["id"]) as? String).flatMap(UUID.init(uuidString:)))
            return AgentStepWork(output: call.isEval ? text : nil, page: page == .init() ? nil : page)
        case .codeSearch, .agent: return AgentStepWork(output: text)
        case .mcp, .other: return AgentStepWork(output: call.isOhms ? nil : text)
        case .reasoning, .memory: return AgentStepWork()
        }
    }

    private static func text(of result: Any?) -> String? {
        switch result {
        case let text as String: return text
        case let list as [Any]:
            let parts = list.compactMap(text)
            return parts.isEmpty ? nil : parts.joined(separator: "\n")
        case let object as [String: Any]:
            if object["type"] as? String == "image" { return nil }
            return text(of: object["text"]) ?? text(of: object["output"])
                ?? text(of: object["content"]) ?? text(of: object["stdout"])
        default: return nil
        }
    }

    private static func plan(_ steps: Any?, text: String) -> [AgentStepWork.Task] {
        (steps as? [[String: Any]] ?? []).compactMap { step in
            guard let words = step[text] as? String else { return nil }
            return switch (step["status"] as? String)?.lowercased() {
            case "completed": .init(text: words, state: .done)
            case "inprogress", "in_progress": .init(text: words, state: .active)
            default: .init(text: words, state: .waiting)
            }
        }
    }

    private static func links(in results: Any?) -> [AgentStepWork.Link] {
        switch results {
        case let text as String:
            if let all = try? JSONSerialization.jsonObject(with: Data(text.utf8)) { return links(in: all) }
            return text.split(separator: "\n").flatMap { line -> [AgentStepWork.Link] in
                guard let start = line.range(of: "[{") else { return [] }
                return (try? JSONSerialization.jsonObject(with: Data(line[start.lowerBound...].utf8))).map(links) ?? []
            }
        case let list as [Any]: return list.flatMap(links)
        case let object as [String: Any]:
            guard let address = object["url"] as? String, let title = object["title"] as? String else {
                return links(in: object["results"]) + links(in: object["hits"]) + links(in: object["links"])
            }
            let excerpt = (object["snippet"] ?? object["excerpt"] ?? object["description"]) as? String
            return [.init(title: title, address: address, excerpt: excerpt)]
        default: return []
        }
    }

    private static func json(_ object: [String: Any]) -> String? {
        let options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? JSONSerialization.data(withJSONObject: object, options: options)).map {
            String(decoding: $0, as: UTF8.self)
        }
    }

    private static let acpKinds: [String: HarnessToolKind] = [
        "read": .read, "edit": .edit, "delete": .edit, "move": .edit,
        "execute": .command, "search": .codeSearch, "fetch": .fetch,
    ]
    private static func acpKind(_ kind: String?) -> HarnessToolKind? { kind.flatMap { acpKinds[$0] } }
}
