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
        /// The file it reads whole.
        var file: String?

        /// Whether nothing the call was given or gave back may show.
        var isPrivate: Bool { isOhms && ["vault_", "memory_", "computer"].contains { tool.hasPrefix($0) } }
    }

    // MARK: - Variables

    private var calls: [String: Call] = [:]
    /// The whole files the agent wrote or read, which tell what changes when it writes one over.
    private var files: [String: String] = [:]
    private var hasPlan = false

    // MARK: - Actions - Agents

    /// One line of Claude Code's `stream-json`.
    mutating func claude(_ record: [String: Any]) -> [HarnessEvent] {
        guard let content = (record["message"] as? [String: Any])?["content"] as? [[String: Any]] else { return [] }
        return content.compactMap { item in
            switch item["type"] as? String {
            case "tool_use":
                guard let id = item["id"] as? String, let name = item["name"] as? String else { return nil }
                let input = item["input"] as? [String: Any]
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
        var events: [HarnessEvent] = []
        var input = update["rawInput"] as? [String: Any]
        let nested = input?["Arguments"] as? [String: Any] ?? input?["arguments"] as? [String: Any]
        let tool = (input?["ToolName"] ?? input?["toolName"]) as? String ?? update["title"] as? String
        input = nested ?? input
        if calls[id] == nil || input != nil {
            let named = tool ?? calls[id]?.tool ?? ""
            let kind = Self.acpKind(update["kind"] as? String) ?? calls[id]?.kind ?? .other
            started(id, tool: named, kind: kind, input).map { events.append($0) }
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
        if let output { finished(id, result: output).map { events.append($0) } }
        return events
    }

    /// One line of Pi's.
    mutating func pi(_ record: [String: Any]) -> [HarnessEvent] {
        guard let id = record["toolCallId"] as? String else { return [] }
        switch record["type"] as? String {
        case "tool_execution_start":
            let name = PiHarness.plainToolName(record["toolName"] as? String ?? "tool")
            let input = record["args"] as? [String: Any]
            let kind = ClaudeCodeHarness.toolDetail(name: name, input: input).kind
            return [started(id, tool: name, kind: kind, input)].compactMap(\.self)
        case "tool_execution_update": return [finished(id, result: record["partialResult"])].compactMap(\.self)
        case "tool_execution_end": return [finished(id, result: record["result"])].compactMap(\.self)
        default: return []
        }
    }

    // MARK: - Actions - Calls

    private mutating func started(_ id: String, tool: String, kind: HarnessToolKind, _ input: [String: Any]?)
        -> HarnessEvent?
    {
        let call = Call(
            tool: HarnessToolKind.canonicalOhmToolName(tool), kind: HarnessToolKind.ohmToolKind(for: tool) ?? kind,
            isOhms: HarnessToolKind.isOhmToolName(tool),
            file: input?["startLine"] == nil && input?["endLine"] == nil ? input.flatMap(Self.path) : nil)
        calls[id] = call
        guard !call.isPrivate, let input else { return nil }
        var work = Self.given(input, to: call)
        if call.kind == .edit, let path = Self.path(in: input) {
            if let content = input["content"] as? String {
                if let old = files[path] { work.changes = [AgentFileChange(path: path, from: old, to: content)] }
                files[path] = content
            } else {
                files[path] = nil
            }
        }
        return self.work(work, of: id)
    }

    private mutating func finished(_ id: String, result: Any?, details: [String: Any]? = nil) -> HarnessEvent? {
        guard let call = calls[id], !call.isPrivate else { return nil }
        if call.tool == "workspace_read", let path = call.file,
            let read = Self.text(of: result).flatMap(OhmJSON.parseObject),
            read["truncated"] as? Bool != true
        {
            files[path] = read["content"] as? String
        }
        return work(Self.found(Self.text(of: result), details: details, by: call), of: id)
    }

    private func work(_ work: AgentStepWork, of id: String) -> HarnessEvent? {
        work == AgentStepWork() ? nil : .toolCallWork(callID: id, work)
    }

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
            let said = (item["agentsStates"] as? [String: [String: Any]] ?? [:]).values.compactMap {
                $0["message"] as? String
            }
            if isDone, !said.isEmpty { work.append(output: said.joined(separator: "\n\n")) }
        case "web_search", "webSearch": work.links = Self.links(in: item["results"])
        case "mcp_tool_call", "mcpToolCall":
            let tool = item["tool"] as? String ?? type
            let server = item["server"] as? String ?? ""
            let input =
                item["arguments"] as? [String: Any] ?? (item["arguments"] as? String).flatMap(OhmJSON.parseObject)
            let named = server.lowercased() == "ohm" ? "ohm/" + tool : tool
            let given = started(id, tool: named, kind: .mcp, input ?? [:])
            return [isDone ? finished(id, result: item["result"]) : given].compactMap(\.self)
        default: break
        }
        return [self.work(work, of: id)].compactMap(\.self)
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

    /// The agent's plan, which it tells outside its calls, as one step that stays where it first came up.
    private mutating func plan(_ steps: Any?, text: String) -> [HarnessEvent] {
        let plan = Self.plan(steps, text: text)
        guard !plan.isEmpty else { return [] }
        let id = "plan"
        defer { hasPlan = true }
        let start: [HarnessEvent] =
            hasPlan
            ? []
            : [
                .toolCallStarted(name: "TodoWrite", callID: id),
                .toolCallDetail(callID: id, kind: .reasoning, target: nil, count: nil),
                .toolCallFinished(name: "TodoWrite", callID: id, isError: false),
            ]
        return start + [.toolCallWork(callID: id, AgentStepWork(plan: plan))]
    }

    // MARK: - Actions - What a call says

    private static func path(in input: [String: Any]) -> String? {
        ["file_path", "path", "notebook_path", "target_file"].lazy.compactMap { input[$0] as? String }
            .first { !$0.isEmpty }
    }

    private static func given(_ input: [String: Any], to call: Call) -> AgentStepWork {
        func string(_ keys: String...) -> String? {
            keys.lazy.compactMap { input[$0] as? String }.first { !$0.isEmpty }
        }
        switch call.kind {
        case .command:
            let words = (input["command"] as? [String])?.joined(separator: " ")
            return AgentStepWork(command: (string("command", "cmd") ?? words).map(HarnessToolKind.innerCommand))
        case .edit:
            guard let path = path(in: input) else { return AgentStepWork() }
            let edits = input["edits"] as? [[String: Any]] ?? [input]
            let parts = edits.compactMap { edit -> AgentFileChange? in
                let old = edit["old_string"] ?? edit["oldText"] ?? edit["old_text"]
                let new = edit["new_string"] ?? edit["newText"] ?? edit["new_text"]
                guard let old = old as? String else { return nil }
                return AgentFileChange(path: path, from: old, to: new as? String ?? "", isPart: true)
            }
            if !parts.isEmpty {
                let patch = parts.map(\.patch).joined(separator: "\n")
                return AgentStepWork(changes: [AgentFileChange(path: path, kind: .changed, patch: patch)])
            }
            return AgentStepWork(
                changes: string("content", "new_source").map {
                    [AgentFileChange(path: path, kind: .added, from: "", to: $0)]
                }
                    ?? [])
        case .reasoning: return AgentStepWork(plan: plan(input["todos"], text: "content"))
        case .agent: return AgentStepWork(input: string("prompt"))
        case .browser:
            let page = AgentStepWork.Page(
                address: string("url").map(HarnessToolKind.scrubURLTarget),
                tabID: string("tabID").flatMap(UUID.init(uuidString:)))
            return AgentStepWork(
                input: call.tool == "browser_evaluate" || call.tool == "browser_repl"
                    ? string("code", "script", "expression") : nil,
                page: page == .init() ? nil : page)
        case .fetch:
            return AgentStepWork(page: string("url").map { .init(address: HarnessToolKind.scrubURLTarget($0)) })
        case .mcp where !call.isOhms, .other where !call.isOhms:
            let shown = input.filter { $0.key != "intent" }
            return AgentStepWork(input: shown.isEmpty ? nil : json(shown))
        case .read, .webSearch, .codeSearch, .memory, .mcp, .other: return AgentStepWork()
        }
    }

    private static func found(_ text: String?, details: [String: Any]?, by call: Call) -> AgentStepWork {
        let object = call.isOhms ? text.flatMap(OhmJSON.parseObject) : nil
        switch call.kind {
        case .command:
            if let object {
                let printed = [object["stdout"], object["stderr"]].compactMap { $0 as? String }.filter { !$0.isEmpty }
                return AgentStepWork(output: printed.joined(separator: "\n"), exitCode: object["exitCode"] as? Int)
            }
            guard let text else { return AgentStepWork() }
            // Claude Code puts a failed command's status in front of what it printed.
            if let failed = text.prefixMatch(of: /Exit code (\d+)\n?/) {
                return AgentStepWork(output: String(text[failed.range.upperBound...]), exitCode: Int(failed.1))
            }
            return AgentStepWork(output: text)
        case .edit:
            guard let hunks = details?["structuredPatch"] as? [[String: Any]], !hunks.isEmpty,
                let path = details?["filePath"] as? String
            else { return AgentStepWork() }
            let patch = hunks.map { hunk in
                let spans = ["oldStart", "oldLines", "newStart", "newLines"].map { hunk[$0] as? Int ?? 1 }
                let header = "@@ -\(spans[0]),\(spans[1]) +\(spans[2]),\(spans[3]) @@"
                return ([header] + (hunk["lines"] as? [String] ?? [])).joined(separator: "\n")
            }.joined(separator: "\n")
            return AgentStepWork(changes: [AgentFileChange(path: path, kind: .changed, patch: patch)])
        case .read:
            if let file = details?["file"] as? [String: Any], let content = file["content"] as? String {
                return AgentStepWork(output: content, firstLine: file["startLine"] as? Int ?? 1)
            }
            if let object {
                let names = (object["entries"] as? [[String: Any]])?.compactMap { $0["relativePath"] as? String }
                return AgentStepWork(
                    output: object["content"] as? String ?? names?.joined(separator: "\n"),
                    firstLine: object["content"] == nil ? nil : 1)
            }
            return AgentStepWork(output: text)
        case .webSearch: return AgentStepWork(links: links(in: text))
        case .browser, .fetch:
            guard let object else { return AgentStepWork() }
            let address = (object["finalURL"] ?? object["url"]) as? String
            let page = AgentStepWork.Page(
                title: object["title"] as? String, address: address.map(HarnessToolKind.scrubURLTarget),
                tabID: ((object["tabID"] ?? object["id"]) as? String).flatMap(UUID.init(uuidString:)))
            let shows = call.tool == "browser_evaluate" || call.tool == "browser_repl"
            return AgentStepWork(output: shows ? text : nil, page: page == .init() ? nil : page)
        case .codeSearch, .agent: return AgentStepWork(output: text)
        case .mcp, .other: return AgentStepWork(output: call.isOhms ? nil : text)
        case .reasoning, .memory: return AgentStepWork()
        }
    }

    /// All the text in a result, whichever shape an agent hands it on in.
    private static func text(of result: Any?) -> String? {
        switch result {
        case let text as String: return text
        case let list as [Any]:
            let parts = list.compactMap(text)
            return parts.isEmpty ? nil : parts.joined(separator: "\n")
        case let object as [String: Any]:
            if let type = object["type"] as? String, type == "image" { return nil }
            return ["text", "output", "content", "stdout"].lazy.compactMap { text(of: object[$0]) }.first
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

    /// The pages a search found, from its results or from the JSON inside its text.
    private static func links(in results: Any?) -> [AgentStepWork.Link] {
        switch results {
        case let text as String:
            if let data = text.data(using: .utf8), let all = try? JSONSerialization.jsonObject(with: data) {
                return links(in: all)
            }
            return text.split(separator: "\n").flatMap { line -> [AgentStepWork.Link] in
                guard let start = line.range(of: "[{") else { return [] }
                let list = try? JSONSerialization.jsonObject(with: Data(line[start.lowerBound...].utf8))
                return list.map(links) ?? []
            }
        case let list as [Any]: return list.flatMap(links)
        case let object as [String: Any]:
            guard let address = object["url"] as? String, let title = object["title"] as? String else {
                return ["results", "hits", "links"].flatMap { links(in: object[$0]) }
            }
            let excerpt = (object["snippet"] ?? object["excerpt"] ?? object["description"]) as? String
            return [.init(title: title, address: address, excerpt: excerpt)]
        default: return []
        }
    }

    private static func json(_ object: [String: Any]) -> String? {
        let options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: options) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private static func acpKind(_ kind: String?) -> HarnessToolKind? {
        switch kind {
        case "read": .read
        case "edit", "delete", "move": .edit
        case "execute": .command
        case "search": .codeSearch
        case "fetch": .fetch
        default: nil
        }
    }
}
