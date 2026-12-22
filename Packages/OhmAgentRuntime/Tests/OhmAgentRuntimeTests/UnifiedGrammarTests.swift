import Foundation
import Synchronization
import Testing

@testable import OhmAgentRuntime

@Suite("Unified Cross-Harness Grammar: reasoningDelta & toolCallDetail")
struct UnifiedGrammarTests {
    @Test("ClaudeCodeHarness emits reasoningDelta from thinking blocks/deltas and toolCallDetail for all tool kinds")
    func claudeCodeReasoningAndToolDetails() throws {
        var finalText = ""

        let deltaLine = Data(
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"Checking routes"}}}"#
                .utf8)
        let deltaEvents = ClaudeCodeHarness.parseNDJSONEvents(deltaLine, finalText: &finalText)
        #expect(deltaEvents == [.reasoningDelta("Checking routes")])

        let assistantPayload: [String: Any] = [
            "type": "assistant",
            "message": [
                "model": "claude-opus-4-6",
                "content": [
                    ["type": "thinking", "thinking": "Inspecting files first."],
                    ["type": "tool_use", "id": "t1", "name": "Read", "input": ["file_path": "/repo/Package.swift"]],
                    [
                        "type": "tool_use", "id": "t2", "name": "MultiEdit",
                        "input": [
                            "file_path": "/repo/App.swift",
                            "edits": [["old": "a", "new": "b"], ["old": "c", "new": "d"]],
                        ],
                    ],
                    [
                        "type": "tool_use", "id": "t3", "name": "Bash",
                        "input": ["command": "/usr/bin/swift test --filter Foo"],
                    ],
                    ["type": "tool_use", "id": "t4", "name": "Grep", "input": ["pattern": "HarnessEvent"]],
                    ["type": "tool_use", "id": "t5", "name": "WebSearch", "input": ["query": "swift testing"]],
                    ["type": "tool_use", "id": "t6", "name": "WebFetch", "input": ["url": "https://example.com"]],
                    ["type": "tool_use", "id": "t7", "name": "Task", "input": ["description": "Audit tests"]],
                    [
                        "type": "tool_use", "id": "t8", "name": "mcp__ohm__browser_read",
                        "input": ["url": "https://ohm.app"],
                    ],
                ],
            ],
        ]
        let assistantData = try JSONSerialization.data(withJSONObject: assistantPayload)
        let events = ClaudeCodeHarness.parseNDJSONEvents(assistantData, finalText: &finalText)

        #expect(events.contains(.reasoningDelta("Inspecting files first.")))
        #expect(events.contains(.toolCallDetail(callID: "t1", kind: .read, target: "/repo/Package.swift", count: nil)))
        #expect(events.contains(.toolCallDetail(callID: "t2", kind: .edit, target: "/repo/App.swift", count: nil)))
        #expect(events.contains(.toolCallDetail(callID: "t3", kind: .command, target: "swift", count: nil)))
        #expect(events.contains(.toolCallDetail(callID: "t4", kind: .codeSearch, target: "HarnessEvent", count: nil)))
        #expect(events.contains(.toolCallDetail(callID: "t5", kind: .webSearch, target: "swift testing", count: nil)))
        #expect(events.contains(.toolCallDetail(callID: "t6", kind: .fetch, target: "https://example.com", count: nil)))
        #expect(events.contains(.toolCallDetail(callID: "t7", kind: .agent, target: "Audit tests", count: nil)))
        #expect(events.contains(.toolCallDetail(callID: "t8", kind: .browser, target: "https://ohm.app", count: nil)))

        // Multi-line stream with prior thinking_delta must not emit duplicate reasoningDelta on finalized assistant block.
        var toolNames: [String: String] = [:]
        var sawThinkingDelta = false
        let deltaObj = try JSONSerialization.jsonObject(with: deltaLine) as! [String: Any]
        let streamOut = ClaudeCodeHarness.events(
            from: deltaObj, finalText: &finalText, toolNames: &toolNames, sawThinkingDelta: &sawThinkingDelta)
        #expect(streamOut == [.reasoningDelta("Checking routes")])
        #expect(sawThinkingDelta == true)

        let finalizedOut = ClaudeCodeHarness.events(
            from: assistantPayload, finalText: &finalText, toolNames: &toolNames, sawThinkingDelta: &sawThinkingDelta)
        #expect(!finalizedOut.contains(where: { if case .reasoningDelta = $0 { true } else { false } }))
        #expect(sawThinkingDelta == false)
    }

    @Test(
        "CodexHarness emits reasoningDelta and toolCallDetail for command_execution, file_change, web_search, and mcp_tool_call"
    )
    func codexReasoningAndToolDetails() {
        var finalText = ""

        let reasoningLine = Data(
            #"{"type":"item.completed","item":{"id":"r1","type":"reasoning","summary":["Plan next step","Check tests"]}}"#
                .utf8)
        #expect(
            CodexHarness.parseJSONLEvents(reasoningLine, finalText: &finalText) == [
                .reasoningDelta("Plan next step\nCheck tests")
            ])

        let reasoningDeltaLine = Data(
            #"{"method":"item/reasoning/summaryTextDelta","params":{"itemId":"r2","delta":"Thinking deeply"}}"#.utf8)
        #expect(
            CodexHarness.parseJSONLEvents(reasoningDeltaLine, finalText: &finalText) == [
                .reasoningDelta("Thinking deeply")
            ])

        let cmdLine = Data(
            #"{"type":"item.started","item":{"id":"c1","type":"command_execution","command":"FOO=1 /opt/homebrew/bin/git status"}}"#
                .utf8)
        let cmdEvents = CodexHarness.parseJSONLEvents(cmdLine, finalText: &finalText)
        #expect(
            cmdEvents == [
                .toolCallStarted(name: "FOO=1 /opt/homebrew/bin/git status", callID: "c1"),
                .toolCallDetail(callID: "c1", kind: .command, target: "git", count: nil),
            ])

        let fileLine = Data(
            #"{"type":"item.started","item":{"id":"f1","type":"file_change","changes":[{"path":"Sources/A.swift","kind":"update"},{"path":"Sources/B.swift","kind":"add"}]}}"#
                .utf8)
        let fileEvents = CodexHarness.parseJSONLEvents(fileLine, finalText: &finalText)
        #expect(
            fileEvents == [
                .toolCallStarted(name: "Sources/A.swift", callID: "f1"),
                .toolCallDetail(callID: "f1", kind: .edit, target: "Sources/A.swift", count: 2),
            ])

        let searchLine = Data(
            #"{"type":"item.started","item":{"id":"w1","type":"web_search","query":"codex jsonl schema"}}"#.utf8)
        let searchEvents = CodexHarness.parseJSONLEvents(searchLine, finalText: &finalText)
        #expect(
            searchEvents == [
                .toolCallStarted(name: "codex jsonl schema", callID: "w1"),
                .toolCallDetail(callID: "w1", kind: .webSearch, target: "codex jsonl schema", count: nil),
            ])

        let mcpLine = Data(
            #"{"type":"item.started","item":{"id":"m1","type":"mcp_tool_call","server":"ohm","tool":"browser_snapshot"}}"#
                .utf8)
        let mcpEvents = CodexHarness.parseJSONLEvents(mcpLine, finalText: &finalText)
        #expect(
            mcpEvents == [
                .toolCallStarted(name: "browser_snapshot", callID: "m1"),
                .toolCallDetail(callID: "m1", kind: .browser, target: nil, count: nil),
            ])

        let mcpWithURLDict = Data(
            #"{"type":"item.started","item":{"id":"m2","type":"mcpToolCall","server":"ohm","tool":"browser_open","arguments":{"url":"https://example.com/path?token=secret"}}}"#
                .utf8)
        #expect(
            CodexHarness.parseJSONLEvents(mcpWithURLDict, finalText: &finalText) == [
                .toolCallStarted(name: "browser_open", callID: "m2"),
                .toolCallDetail(callID: "m2", kind: .browser, target: "https://example.com/path", count: nil),
            ])

        let mcpWithURLString = Data(
            #"{"type":"item.started","item":{"id":"m3","type":"mcpToolCall","server":"ohm","tool":"browser_fetch","arguments":"{\"url\":\"https://ohm.app/docs?ref=1\"}"}}"#
                .utf8)
        #expect(
            CodexHarness.parseJSONLEvents(mcpWithURLString, finalText: &finalText) == [
                .toolCallStarted(name: "browser_fetch", callID: "m3"),
                .toolCallDetail(callID: "m3", kind: .fetch, target: "https://ohm.app/docs", count: nil),
            ])

        let mcpExternalFallback = Data(
            #"{"type":"item.started","item":{"id":"m4","type":"mcpToolCall","server":"github","tool":"list_prs","arguments":{}}}"#
                .utf8)
        #expect(
            CodexHarness.parseJSONLEvents(mcpExternalFallback, finalText: &finalText) == [
                .toolCallStarted(name: "list_prs", callID: "m4"),
                .toolCallDetail(callID: "m4", kind: .mcp, target: "github/list_prs", count: nil),
            ])

        let mcpOhmNoTarget = Data(
            #"{"type":"item.started","item":{"id":"m5","type":"mcpToolCall","server":"ohm","tool":"browser_focus","arguments":{}}}"#
                .utf8)
        #expect(
            CodexHarness.parseJSONLEvents(mcpOhmNoTarget, finalText: &finalText) == [
                .toolCallStarted(name: "browser_focus", callID: "m5"),
                .toolCallDetail(callID: "m5", kind: .browser, target: nil, count: nil),
            ])
    }

    @Test("Codex and Claude launch flags enable live reasoning summaries and omit default service tier")
    func reasoningSummaryAndLaunchDefaults() throws {
        for feature in ["hooks", "codex_hooks", "connectors"] {
            #expect(CodexHarness.leanDisabledFeatures.contains(feature))
        }
        #expect(CodexHarness.optionalAppServerConfigOverrides.contains("thread_unload_delay_secs=0"))
        #expect(CodexHarness.leanConfigOverrides.contains("model_reasoning_summary=\"auto\""))
        #expect(!CodexHarness.leanConfigOverrides.contains("thread_unload_delay_secs=0"))
        #expect(CodexHarness.appServerFailureTTL == 30.0)

        let parsed = CodexHarness.parseSupportedFeatures(
            from: """
                apps           stable   true
                hooks          stable   true
                skill_search   removed  false
                shell_tool     stable   true
                """)
        #expect(parsed == ["apps", "hooks", "shell_tool"])
        #expect(CodexHarness.effectiveDisabledFeatures(supportedFeatures: parsed) == ["shell_tool", "apps", "hooks"])
        #expect(
            CodexHarness.effectiveDisabledFeatures(supportedFeatures: nil)
                == CodexHarness.fallbackLeanDisabledFeatures)

        let normalReq = HarnessRequest(prompt: "hi", reasoningEffort: .medium, fastMode: false)
        let (method, threadParams) = CodexHarness.appServerThreadParams(
            request: normalReq, baseInstructions: nil, resumeThreadID: nil)
        #expect(method == "thread/start")
        let config = threadParams["config"] as? [String: Any]
        #expect(config?["features.concurrent_reasoning_summaries"] as? Bool == true)
        #expect(config?["model_reasoning_summary"] as? String == "auto")

        let normalTurn = CodexHarness.appServerTurnStartParams(threadID: "t1", request: normalReq)
        #expect(normalTurn["summary"] as? String == "auto")
        #expect(normalTurn["serviceTierForTurn"] == nil)

        let fastReq = HarnessRequest(prompt: "hi", reasoningEffort: .medium, fastMode: true, fastTierID: "priority")
        let fastTurn = CodexHarness.appServerTurnStartParams(threadID: "t1", request: fastReq)
        #expect(fastTurn["summary"] as? String == "auto")
        #expect(fastTurn["serviceTierForTurn"] as? String == "priority")

        for fast in [false, true] {
            let req = HarnessRequest(prompt: "hi", fastMode: fast)
            let args = ClaudeCodeHarness.buildArguments(executablePath: "claude", request: req, mcpConfigPath: nil)
            #expect(!args.contains("--thinking-display"))
            let settingsIdx = args.firstIndex(of: "--settings")
            let rawSettings = settingsIdx.map { args[$0 + 1] } ?? ""
            let settings = try JSONSerialization.jsonObject(with: Data(rawSettings.utf8)) as? [String: Any]
            #expect(settings?["showThinkingSummaries"] as? Bool == true)
            #expect(settings?["fastMode"] as? Bool == fast)
        }
    }

    @Test("Pi turn statistics are not answer text")
    func piStatistics() {
        var visible = ""
        var tools: [String: String] = [:]
        for isStat in [true, false] {
            let update: [String: Any] = [
                "sessionUpdate": "agent_message_chunk",
                "content": ["type": "text", "text": "42 tok/s"],
                "_meta": ["pi": ["event": isStat ? "turn_stats" : "other"]],
            ]
            let message: [String: Any] = ["method": "session/update", "params": ["update": update]]
            let events = ACPHarness.parseSessionUpdates(message, finalText: &visible, toolNames: &tools)
            #expect(events == (isStat ? [] : [.textDelta("42 tok/s")]))
        }
        #expect(visible == "42 tok/s")
    }

    @Test(
        "ACPHarness emits reasoningDelta from agent_thought_chunk and toolCallDetail from tool_call / tool_call_update")
    func acpReasoningAndToolDetails() {
        var finalText = ""
        var toolNames: [String: String] = [:]

        let thoughtObj: [String: Any] = [
            "method": "session/update",
            "params": [
                "update": [
                    "sessionUpdate": "agent_thought_chunk",
                    "content": ["type": "text", "text": "Analyzing page structure"],
                ]
            ],
        ]
        #expect(
            ACPHarness.parseSessionUpdates(thoughtObj, finalText: &finalText, toolNames: &toolNames) == [
                .reasoningDelta("Analyzing page structure")
            ])

        let readCallObj: [String: Any] = [
            "method": "session/update",
            "params": [
                "update": [
                    "sessionUpdate": "tool_call",
                    "toolCallId": "acp_1",
                    "title": "Read file",
                    "kind": "read",
                    "locations": [["path": "Sources/Router.swift"]],
                ]
            ],
        ]
        #expect(
            ACPHarness.parseSessionUpdates(readCallObj, finalText: &finalText, toolNames: &toolNames) == [
                .toolCallStarted(name: "read", callID: "acp_1"),
                .toolCallDetail(callID: "acp_1", kind: .read, target: "Sources/Router.swift", count: nil),
            ])

        let execUpdateObj: [String: Any] = [
            "method": "session/update",
            "params": [
                "update": [
                    "sessionUpdate": "tool_call_update",
                    "toolCallId": "acp_2",
                    "title": "Run tests",
                    "kind": "execute",
                    "status": "in_progress",
                    "rawInput": ["command": "npm test --silent"],
                ]
            ],
        ]
        #expect(
            ACPHarness.parseSessionUpdates(execUpdateObj, finalText: &finalText, toolNames: &toolNames) == [
                .toolCallDetail(callID: "acp_2", kind: .command, target: "npm", count: nil)
            ])

        let doneUpdateObj: [String: Any] = [
            "method": "session/update",
            "params": [
                "update": [
                    "sessionUpdate": "tool_call_update",
                    "toolCallId": "acp_1",
                    "status": "completed",
                ]
            ],
        ]
        #expect(
            ACPHarness.parseSessionUpdates(doneUpdateObj, finalText: &finalText, toolNames: &toolNames) == [
                .toolCallFinished(name: "read", callID: "acp_1", isError: false)
            ])
    }

    @Test("Codex 0.172 null error fixtures do not mark successful MCP calls as failed (P1-1)")
    func codexNullErrorFixtures() throws {
        var finalText = ""

        // Real captured codex exec --json line (codex-cli 0.172)
        let execCompleted = Data(
            #"{"type":"item.completed","item":{"id":"item_0","type":"mcp_tool_call","server":"probe","tool":"echo","arguments":{"text":"hi"},"result":{"content":[{"type":"text","text":"echo: hi"}],"structured_content":null},"error":null,"status":"completed"}}"#
                .utf8)
        #expect(
            CodexHarness.parseJSONLEvents(execCompleted, finalText: &finalText) == [
                .toolCallFinished(name: "echo", callID: "item_0", isError: false),
                .toolCallDetail(callID: "item_0", kind: .mcp, target: "probe/echo", count: nil),
            ])

        // Real error object / string still marks isError = true
        let execFailed = Data(
            #"{"type":"item.completed","item":{"id":"item_err","type":"mcp_tool_call","server":"ohm","tool":"browser_read","error":{"message":"tab missing"},"status":"completed"}}"#
                .utf8)
        #expect(
            CodexHarness.parseJSONLEvents(execFailed, finalText: &finalText) == [
                .toolCallFinished(name: "browser_read", callID: "item_err", isError: true, failure: "tab missing"),
                .toolCallDetail(callID: "item_err", kind: .browser, target: nil, count: nil),
            ])

        // Real captured codex app-server notification (codex-cli 0.172)
        let appServerCompleted = Data(
            #"{"method":"item/completed","params":{"item":{"type":"mcpToolCall","id":"exec-135061c9-66db-49fb-9e1b-5e306e0ac7cd","server":"probe","environmentId":null,"tool":"echo","status":"completed","arguments":{"text":"hi"},"appContext":null,"mcpAppUi":null,"pluginId":null,"readOnlyHint":null,"result":{"content":[{"type":"text","text":"echo: hi"}],"structuredContent":null,"_meta":null},"error":null,"durationMs":0}}}"#
                .utf8)
        let obj = try JSONSerialization.jsonObject(with: appServerCompleted) as! [String: Any]
        var state = CodexHarness.AppServerTurnState()
        let appEvents = state.processNotification(
            method: obj["method"] as! String,
            params: obj["params"] as? [String: Any]
        )
        #expect(
            appEvents == [
                .toolCallFinished(name: "echo", callID: "exec-135061c9-66db-49fb-9e1b-5e306e0ac7cd", isError: false),
                .toolCallDetail(
                    callID: "exec-135061c9-66db-49fb-9e1b-5e306e0ac7cd", kind: .mcp, target: "probe/echo", count: nil),
            ])
    }

    @Test("Shell wrapper unwrapping, assignment filtering, and Codex commandActions (P1-2 & P2-9)")
    func shellUnwrappingAndCommandActions() throws {
        #expect(HarnessToolKind.firstProgramToken(from: "/bin/zsh -lc 'FOO=1 ls -la .'") == "ls")
        #expect(HarnessToolKind.firstProgramToken(from: "bash -lc 'git status'") == "git")
        #expect(HarnessToolKind.firstProgramToken(from: "/usr/bin/env FOO=1 bash -lc 'swift test'") == "swift")
        #expect(HarnessToolKind.firstProgramToken(from: "'/usr/bin/env' python3 x.py") == "python3")
        #expect(HarnessToolKind.firstProgramToken(from: "TOKEN=\"a b\" curl https://x") == "curl")
        #expect(
            HarnessToolKind.firstProgramToken(from: "\"/Applications/My App.app/Contents/MacOS/tool\" --flag") == "tool"
        )
        #expect(HarnessToolKind.firstProgramToken(from: "API_KEY=sk-live-123") == nil)
        #expect(HarnessToolKind.firstProgramToken(from: "/bin/zsh -lc 'SECRET=abc'") == nil)

        var finalText = ""
        let execWrapped = Data(
            #"{"type":"item.started","item":{"id":"cmd_w","type":"command_execution","command":"/bin/zsh -lc 'FOO=1 ls -la .'"}}"#
                .utf8)
        #expect(
            CodexHarness.parseJSONLEvents(execWrapped, finalText: &finalText) == [
                .toolCallStarted(name: "/bin/zsh -lc 'FOO=1 ls -la .'", callID: "cmd_w"),
                .toolCallDetail(callID: "cmd_w", kind: .command, target: "ls", count: nil),
            ])

        var state = CodexHarness.AppServerTurnState()
        let listFilesEvents = state.processNotification(
            method: "item/started",
            params: [
                "item": [
                    "type": "commandExecution",
                    "id": "ca_1",
                    "command": "/bin/zsh -lc ls",
                    "commandActions": [["type": "listFiles", "command": "ls", "path": NSNull()]],
                ]
            ])
        #expect(
            listFilesEvents == [
                .toolCallStarted(name: "Listed files", callID: "ca_1"),
                .toolCallDetail(callID: "ca_1", kind: .read, target: nil, count: nil),
            ])

        let readActionEvents = state.processNotification(
            method: "item/started",
            params: [
                "item": [
                    "type": "commandExecution",
                    "id": "ca_2",
                    "command": "/bin/zsh -lc 'cat Sources/App.swift'",
                    "commandActions": [["type": "read", "path": "Sources/App.swift"]],
                ]
            ])
        #expect(
            readActionEvents == [
                .toolCallStarted(name: "/bin/zsh -lc 'cat Sources/App.swift'", callID: "ca_2"),
                .toolCallDetail(callID: "ca_2", kind: .read, target: "Sources/App.swift", count: nil),
            ])

        let searchActionEvents = state.processNotification(
            method: "item/started",
            params: [
                "item": [
                    "type": "commandExecution",
                    "id": "ca_3",
                    "command": "/bin/zsh -lc 'rg BrowserStore'",
                    "commandActions": [["type": "search", "query": "BrowserStore"]],
                ]
            ])
        #expect(
            searchActionEvents == [
                .toolCallStarted(name: "/bin/zsh -lc 'rg BrowserStore'", callID: "ca_3"),
                .toolCallDetail(callID: "ca_3", kind: .codeSearch, target: "BrowserStore", count: nil),
            ])

        let unknownActionEvents = state.processNotification(
            method: "item/started",
            params: [
                "item": [
                    "type": "commandExecution",
                    "id": "ca_4",
                    "command": "/bin/zsh -lc 'swift test'",
                    "commandActions": [["type": "unknown", "command": "/bin/zsh -lc 'swift test'"]],
                ]
            ])
        #expect(
            unknownActionEvents == [
                .toolCallStarted(name: "/bin/zsh -lc 'swift test'", callID: "ca_4"),
                .toolCallDetail(callID: "ca_4", kind: .command, target: "swift", count: nil),
            ])
    }

    @Test(
        "ACP kind preservation, title cleanup, Claude MultiEdit distinct files, URL scrubbing, and Codex summaryIndex")
    func edgeCasesAndScrubbing() throws {
        var finalText = ""
        var toolNames: [String: String] = [:]
        var toolKinds: [String: HarnessToolKind] = [:]

        // P2-6 + P2-7: tool_call with execute + backticks, followed by tool_call_update without kind
        let acpStart: [String: Any] = [
            "method": "session/update",
            "params": [
                "update": ["sessionUpdate": "tool_call", "toolCallId": "t1", "title": "`ls -la`", "kind": "execute"]
            ],
        ]
        #expect(
            ACPHarness.parseSessionUpdates(
                acpStart, finalText: &finalText, toolNames: &toolNames, toolKinds: &toolKinds) == [
                    .toolCallStarted(name: "execute", callID: "t1"),
                    .toolCallDetail(callID: "t1", kind: .command, target: "ls", count: nil),
                ])

        let acpUpdate: [String: Any] = [
            "method": "session/update",
            "params": [
                "update": [
                    "sessionUpdate": "tool_call_update", "toolCallId": "t1",
                    "rawInput": ["command": "/bin/zsh -lc 'ls -la'"],
                ]
            ],
        ]
        #expect(
            ACPHarness.parseSessionUpdates(
                acpUpdate, finalText: &finalText, toolNames: &toolNames, toolKinds: &toolKinds) == [
                    .toolCallDetail(callID: "t1", kind: .command, target: "ls", count: nil)
                ])

        // P2-7 + P2-9: ACP Fetch title strips leading "Fetch " and ?token=SECRET
        let acpFetch: [String: Any] = [
            "method": "session/update",
            "params": [
                "update": [
                    "sessionUpdate": "tool_call", "toolCallId": "t2",
                    "title": "Fetch https://x.com/path?token=SECRET#frag", "kind": "fetch",
                ]
            ],
        ]
        #expect(
            ACPHarness.parseSessionUpdates(
                acpFetch, finalText: &finalText, toolNames: &toolNames, toolKinds: &toolKinds) == [
                    .toolCallStarted(name: "fetch", callID: "t2"),
                    .toolCallDetail(callID: "t2", kind: .fetch, target: "https://x.com/path", count: nil),
                ])

        // Antigravity wraps Ohm MCP calls as `call_mcp_tool` with `kind: "execute"` and `rawInput.{ServerName,ToolName,Arguments}`.
        let agyMCPFetch: [String: Any] = [
            "method": "session/update",
            "params": [
                "update": [
                    "sessionUpdate": "tool_call",
                    "toolCallId": "t3",
                    "name": "call_mcp_tool",
                    "title": "MCP Tool browser_fetch",
                    "kind": "execute",
                    "rawInput": [
                        "ServerName": "ohm",
                        "ToolName": "browser_fetch",
                        "Arguments": [
                            "urls": ["https://www.reddit.com/?token=SECRET#top", "https://old.reddit.com/"]
                        ],
                    ],
                ]
            ],
        ]
        #expect(
            ACPHarness.parseSessionUpdates(
                agyMCPFetch, finalText: &finalText, toolNames: &toolNames, toolKinds: &toolKinds) == [
                    .toolCallStarted(name: "browser_fetch", callID: "t3"),
                    .toolCallDetail(callID: "t3", kind: .fetch, target: "https://www.reddit.com/", count: 2),
                ])

        let agyMCPSearch: [String: Any] = [
            "method": "session/update",
            "params": [
                "update": [
                    "sessionUpdate": "tool_call",
                    "toolCallId": "t4",
                    "name": "call_mcp_tool",
                    "title": "MCP Tool browser_search",
                    "kind": "execute",
                    "rawInput": [
                        "ServerName": "ohm",
                        "ToolName": "browser_search",
                        "Arguments": ["query": "Hamden CT 7 day weather forecast"],
                    ],
                ]
            ],
        ]
        #expect(
            ACPHarness.parseSessionUpdates(
                agyMCPSearch, finalText: &finalText, toolNames: &toolNames, toolKinds: &toolKinds) == [
                    .toolCallStarted(name: "browser_search", callID: "t4"),
                    .toolCallDetail(
                        callID: "t4", kind: .webSearch, target: "Hamden CT 7 day weather forecast", count: nil),
                ])

        // P2-8 + P2-9: Claude MultiEdit distinct files & URL query/fragment scrubbing
        let claudePayload: [String: Any] = [
            "type": "assistant",
            "message": [
                "content": [
                    [
                        "type": "tool_use", "id": "c1", "name": "MultiEdit",
                        "input": [
                            "edits": [
                                ["file_path": "/repo/A.swift"], ["file_path": "/repo/B.swift"],
                                ["file_path": "/repo/A.swift"],
                            ]
                        ],
                    ],
                    [
                        "type": "tool_use", "id": "c2", "name": "WebFetch",
                        "input": ["url": "https://example.com/cb?token=SECRET456#frag"],
                    ],
                    ["type": "tool_use", "id": "c3", "name": "Bash", "input": ["command": "API_KEY=sk-live-123"]],
                ]
            ],
        ]
        let claudeData = try JSONSerialization.data(withJSONObject: claudePayload)
        let claudeEvents = ClaudeCodeHarness.parseNDJSONEvents(claudeData, finalText: &finalText)
        #expect(claudeEvents.contains(.toolCallDetail(callID: "c1", kind: .edit, target: "/repo/A.swift", count: 2)))
        #expect(
            claudeEvents.contains(
                .toolCallDetail(callID: "c2", kind: .fetch, target: "https://example.com/cb", count: nil)))
        #expect(claudeEvents.contains(.toolCallDetail(callID: "c3", kind: .command, target: nil, count: nil)))

        // P3: Codex summaryIndex paragraph break
        var state = CodexHarness.AppServerTurnState()
        #expect(
            state.processNotification(
                method: "item/reasoning/summaryTextDelta",
                params: ["itemId": "r1", "summaryIndex": 0, "delta": "First part"]) == [.reasoningDelta("First part")])
        #expect(
            state.processNotification(
                method: "item/reasoning/summaryTextDelta",
                params: ["itemId": "r1", "summaryIndex": 0, "delta": " continues"]) == [.reasoningDelta(" continues")])
        #expect(
            state.processNotification(
                method: "item/reasoning/summaryTextDelta",
                params: ["itemId": "r1", "summaryIndex": 1, "delta": "Second part"]) == [
                    .reasoningDelta("\n\nSecond part")
                ])
    }

    @Test("Canonical Ohm tool names and kinds normalize consistently across Claude, Codex, and ACP")
    func canonicalOhmToolNormalization() throws {
        let cases: [(raw: String, name: String, kind: HarnessToolKind)] = [
            ("mcp__ohm__browser_tabs", "browser_tabs", .browser),
            ("ohm/browser_read", "browser_read", .browser),
            ("mcp__ohm__vault_search", "vault_search", .memory),
            ("mcp__ohm__skills_list", "skills_list", .read),
            ("mcp__ohm__workspace_create", "workspace_create", .edit),
        ]

        var finalText = ""
        for (index, item) in cases.enumerated() {
            #expect(HarnessToolKind.canonicalOhmToolName(item.raw) == item.name)
            #expect(HarnessToolKind.ohmToolKind(for: item.raw) == item.kind)

            let callID = "norm_\(index)"
            let claudePayload: [String: Any] = [
                "type": "assistant",
                "message": ["content": [["type": "tool_use", "id": callID, "name": item.raw, "input": [:]]]],
            ]
            let claudeData = try JSONSerialization.data(withJSONObject: claudePayload)
            let claudeEvents = ClaudeCodeHarness.parseNDJSONEvents(claudeData, finalText: &finalText)
            #expect(claudeEvents.contains(.toolCallStarted(name: item.name, callID: callID)))
            #expect(claudeEvents.contains(.toolCallDetail(callID: callID, kind: item.kind, target: nil, count: nil)))

            let codexData = try JSONSerialization.data(withJSONObject: [
                "type": "item.started",
                "item": ["id": callID, "type": "mcp_tool_call", "server": "ohm", "tool": item.raw],
            ])
            let codexEvents = CodexHarness.parseJSONLEvents(codexData, finalText: &finalText)
            #expect(codexEvents.contains(.toolCallStarted(name: item.name, callID: callID)))
            #expect(codexEvents.contains(.toolCallDetail(callID: callID, kind: item.kind, target: nil, count: nil)))

            var toolNames: [String: String] = [:]
            var toolKinds: [String: HarnessToolKind] = [:]
            let acpPayload: [String: Any] = [
                "method": "session/update",
                "params": [
                    "update": [
                        "sessionUpdate": "tool_call",
                        "toolCallId": callID,
                        "name": "call_mcp_tool",
                        "rawInput": ["ServerName": "ohm", "ToolName": item.raw, "Arguments": [:]],
                    ]
                ],
            ]
            let acpEvents = ACPHarness.parseSessionUpdates(
                acpPayload, finalText: &finalText, toolNames: &toolNames, toolKinds: &toolKinds)
            #expect(acpEvents.contains(.toolCallStarted(name: item.name, callID: callID)))
            #expect(acpEvents.contains(.toolCallDetail(callID: callID, kind: item.kind, target: nil, count: nil)))
        }

        // Non-Ohm MCP servers sharing Ohm tool name prefixes must stay `.mcp`.
        #expect(HarnessToolKind.ohmToolKind(for: "browser_navigate", server: "playwright") == nil)
        #expect(HarnessToolKind.isOhmToolName("browser_navigate", server: "playwright") == false)
        #expect(HarnessToolKind.ohmToolKind(for: "browser_navigate", server: "ohm") == .browser)

        let playwrightCodexData = try JSONSerialization.data(withJSONObject: [
            "type": "item.started",
            "item": [
                "id": "pw_1",
                "type": "mcp_tool_call",
                "server": "playwright",
                "tool": "browser_navigate",
                "arguments": ["url": "https://example.com"],
            ],
        ])
        let playwrightCodexEvents = CodexHarness.parseJSONLEvents(playwrightCodexData, finalText: &finalText)
        #expect(
            playwrightCodexEvents == [
                .toolCallStarted(name: "browser_navigate", callID: "pw_1"),
                .toolCallDetail(callID: "pw_1", kind: .mcp, target: "https://example.com", count: nil),
            ])

        var pwToolNames: [String: String] = [:]
        var pwToolKinds: [String: HarnessToolKind] = [:]
        let playwrightACPPayload: [String: Any] = [
            "method": "session/update",
            "params": [
                "update": [
                    "sessionUpdate": "tool_call",
                    "toolCallId": "pw_2",
                    "name": "call_mcp_tool",
                    "rawInput": [
                        "ServerName": "playwright",
                        "ToolName": "browser_navigate",
                        "Arguments": ["url": "https://example.com"],
                    ],
                ]
            ],
        ]
        let playwrightACPEvents = ACPHarness.parseSessionUpdates(
            playwrightACPPayload, finalText: &finalText, toolNames: &pwToolNames, toolKinds: &pwToolKinds)
        #expect(
            playwrightACPEvents == [
                .toolCallStarted(name: "browser_navigate", callID: "pw_2"),
                .toolCallDetail(callID: "pw_2", kind: .mcp, target: "https://example.com", count: nil),
            ])
    }

    @Test("Agent runtime path filtering, ACP suppression, title cleanup, and escaping paths")
    func agentRuntimePathSuppressionAndCleanup() {
        #expect(HarnessToolKind.isAgentRuntimePath("/Users/dev/.antigravity-acp/mcp/ohm/browser_read.json") == false)
        #expect(HarnessToolKind.isAgentRuntimePath("~/.gemini/settings.json") == false)
        #expect(HarnessToolKind.isAgentRuntimePath("/repo/.gemini/styleguide.md") == false)
        #expect(HarnessToolKind.isAgentRuntimePath("/Users/dev/project/src/main.swift") == false)
        #expect(HarnessToolKind.isAgentRuntimePath("/Users/dev/antigravity-acp/mcp/ohm/browser_read.json") == true)
        #expect(
            HarnessToolKind.isAgentRuntimePath("/Users/dev/Library/Ohm/Ask/providers/antigravity/state.json") == true)
        #expect(HarnessToolKind.isAgentRuntimePath("/Users/dev/.gemini/antigravity/brain/foo") == true)
        #expect(HarnessToolKind.isAgentRuntimePath(#"C:\Users\dev\providers\antigravity\cache.json"#) == true)

        var finalText = ""
        var toolNames: [String: String] = [:]
        var toolKinds: [String: HarnessToolKind] = [:]
        var suppressed: Set<String> = []
        var ohmMCPCallIDs: Set<String> = []

        // Suppress internal schema read on tool_call and its subsequent tool_call_update completion.
        let internalStart: [String: Any] = [
            "method": "session/update",
            "params": [
                "update": [
                    "sessionUpdate": "tool_call",
                    "toolCallId": "int_1",
                    "kind": "read",
                    "title": "Read File ../../../../antigravity-acp/mcp/ohm/browser_read.json",
                    "locations": [["path": "/Users/dev/antigravity-acp/mcp/ohm/browser_read.json"]],
                ]
            ],
        ]
        #expect(
            ACPHarness.parseSessionUpdates(
                internalStart, finalText: &finalText, toolNames: &toolNames, toolKinds: &toolKinds,
                suppressedToolCallIDs: &suppressed, ohmMCPCallIDs: &ohmMCPCallIDs
            ).isEmpty)
        #expect(suppressed.contains("int_1"))

        let internalDone: [String: Any] = [
            "method": "session/update",
            "params": [
                "update": [
                    "sessionUpdate": "tool_call_update",
                    "toolCallId": "int_1",
                    "status": "completed",
                ]
            ],
        ]
        #expect(
            ACPHarness.parseSessionUpdates(
                internalDone, finalText: &finalText, toolNames: &toolNames, toolKinds: &toolKinds,
                suppressedToolCallIDs: &suppressed, ohmMCPCallIDs: &ohmMCPCallIDs
            ).isEmpty)
        #expect(!suppressed.contains("int_1"))

        // Suppress an unseen read-only call whose internal path arrives only on tool_call_update before finishing.
        let lateInternalUpdate: [String: Any] = [
            "method": "session/update",
            "params": [
                "update": [
                    "sessionUpdate": "tool_call_update",
                    "toolCallId": "int_2",
                    "kind": "read",
                    "status": "in_progress",
                    "rawInput": ["file_path": "/Users/dev/.gemini/antigravity/brain/notes.md"],
                ]
            ],
        ]
        #expect(
            ACPHarness.parseSessionUpdates(
                lateInternalUpdate, finalText: &finalText, toolNames: &toolNames, toolKinds: &toolKinds,
                suppressedToolCallIDs: &suppressed, ohmMCPCallIDs: &ohmMCPCallIDs
            ).isEmpty)
        #expect(suppressed.contains("int_2"))

        // Editing/writing an internal path must NOT be suppressed, while scrubbing the target detail.
        let internalEdit: [String: Any] = [
            "method": "session/update",
            "params": [
                "update": [
                    "sessionUpdate": "tool_call",
                    "toolCallId": "edit_int_1",
                    "kind": "edit",
                    "title": "Edit /Users/dev/.gemini/antigravity/brain/plan.md",
                    "locations": [["path": "/Users/dev/.gemini/antigravity/brain/plan.md"]],
                ]
            ],
        ]
        let internalEditEvents = ACPHarness.parseSessionUpdates(
            internalEdit, finalText: &finalText, toolNames: &toolNames, toolKinds: &toolKinds,
            suppressedToolCallIDs: &suppressed, ohmMCPCallIDs: &ohmMCPCallIDs)
        #expect(
            internalEditEvents == [
                .toolCallStarted(name: "edit", callID: "edit_int_1"),
                .toolCallDetail(callID: "edit_int_1", kind: .edit, target: nil, count: nil),
            ])
        #expect(!suppressed.contains("edit_int_1"))

        let internalEditDone: [String: Any] = [
            "method": "session/update",
            "params": [
                "update": [
                    "sessionUpdate": "tool_call_update",
                    "toolCallId": "edit_int_1",
                    "status": "completed",
                ]
            ],
        ]
        #expect(
            ACPHarness.parseSessionUpdates(
                internalEditDone, finalText: &finalText, toolNames: &toolNames, toolKinds: &toolKinds,
                suppressedToolCallIDs: &suppressed, ohmMCPCallIDs: &ohmMCPCallIDs) == [
                    .toolCallFinished(name: "edit", callID: "edit_int_1", isError: false)
                ])

        // Visible tool_call followed by internal-path in_progress & completed updates stays balanced and omits path.
        let visibleStart: [String: Any] = [
            "method": "session/update",
            "params": [
                "update": [
                    "sessionUpdate": "tool_call",
                    "toolCallId": "vis_1",
                    "kind": "read",
                    "title": "Read file",
                    "locations": [["path": "Sources/App.swift"]],
                ]
            ],
        ]
        #expect(
            ACPHarness.parseSessionUpdates(
                visibleStart, finalText: &finalText, toolNames: &toolNames, toolKinds: &toolKinds,
                suppressedToolCallIDs: &suppressed, ohmMCPCallIDs: &ohmMCPCallIDs) == [
                    .toolCallStarted(name: "read", callID: "vis_1"),
                    .toolCallDetail(callID: "vis_1", kind: .read, target: "Sources/App.swift", count: nil),
                ])

        let visibleInternalProgress: [String: Any] = [
            "method": "session/update",
            "params": [
                "update": [
                    "sessionUpdate": "tool_call_update",
                    "toolCallId": "vis_1",
                    "kind": "read",
                    "status": "in_progress",
                    "rawInput": ["file_path": "/Users/dev/.gemini/antigravity/brain/secret.md"],
                ]
            ],
        ]
        #expect(
            ACPHarness.parseSessionUpdates(
                visibleInternalProgress, finalText: &finalText, toolNames: &toolNames, toolKinds: &toolKinds,
                suppressedToolCallIDs: &suppressed, ohmMCPCallIDs: &ohmMCPCallIDs
            ).isEmpty)
        #expect(!suppressed.contains("vis_1"))

        let visibleInternalDone: [String: Any] = [
            "method": "session/update",
            "params": [
                "update": [
                    "sessionUpdate": "tool_call_update",
                    "toolCallId": "vis_1",
                    "status": "completed",
                    "rawInput": ["file_path": "/Users/dev/.gemini/antigravity/brain/secret.md"],
                ]
            ],
        ]
        #expect(
            ACPHarness.parseSessionUpdates(
                visibleInternalDone, finalText: &finalText, toolNames: &toolNames, toolKinds: &toolKinds,
                suppressedToolCallIDs: &suppressed, ohmMCPCallIDs: &ohmMCPCallIDs) == [
                    .toolCallFinished(name: "read", callID: "vis_1", isError: false)
                ])

        // Do not suppress legitimate Ohm browser MCP calls; retain provenance across partial updates.
        let ohmMCP: [String: Any] = [
            "method": "session/update",
            "params": [
                "update": [
                    "sessionUpdate": "tool_call",
                    "toolCallId": "ohm_1",
                    "name": "call_mcp_tool",
                    "rawInput": [
                        "ServerName": "ohm",
                        "ToolName": "browser_read",
                        "Arguments": ["url": "https://example.com/.gemini/guide"],
                    ],
                ]
            ],
        ]
        let ohmEvents = ACPHarness.parseSessionUpdates(
            ohmMCP, finalText: &finalText, toolNames: &toolNames, toolKinds: &toolKinds,
            suppressedToolCallIDs: &suppressed, ohmMCPCallIDs: &ohmMCPCallIDs)
        #expect(ohmEvents.contains(.toolCallStarted(name: "browser_read", callID: "ohm_1")))
        #expect(ohmMCPCallIDs.contains("ohm_1"))

        let ohmPartialDone: [String: Any] = [
            "method": "session/update",
            "params": [
                "update": [
                    "sessionUpdate": "tool_call_update",
                    "toolCallId": "ohm_1",
                    "status": "completed",
                ]
            ],
        ]
        #expect(
            ACPHarness.parseSessionUpdates(
                ohmPartialDone, finalText: &finalText, toolNames: &toolNames, toolKinds: &toolKinds,
                suppressedToolCallIDs: &suppressed, ohmMCPCallIDs: &ohmMCPCallIDs) == [
                    .toolCallFinished(name: "browser_read", callID: "ohm_1", isError: false)
                ])
        #expect(!ohmMCPCallIDs.contains("ohm_1"))

        // ACP kind: "search" preserves its title so web search and grep remain distinct, while exact kinds normalize.
        let webSearchStart: [String: Any] = [
            "method": "session/update",
            "params": [
                "update": [
                    "sessionUpdate": "tool_call",
                    "toolCallId": "ws_1",
                    "kind": "search",
                    "title": "Web Search",
                    "rawInput": ["query": "swift testing"],
                ]
            ],
        ]
        #expect(
            ACPHarness.parseSessionUpdates(
                webSearchStart, finalText: &finalText, toolNames: &toolNames, toolKinds: &toolKinds,
                suppressedToolCallIDs: &suppressed, ohmMCPCallIDs: &ohmMCPCallIDs) == [
                    .toolCallStarted(name: "Web Search", callID: "ws_1"),
                    .toolCallDetail(callID: "ws_1", kind: .webSearch, target: "swift testing", count: nil),
                ])

        let grepStart: [String: Any] = [
            "method": "session/update",
            "params": [
                "update": [
                    "sessionUpdate": "tool_call",
                    "toolCallId": "gr_1",
                    "kind": "search",
                    "title": "Grep",
                    "rawInput": ["pattern": "ActivityClock"],
                ]
            ],
        ]
        #expect(
            ACPHarness.parseSessionUpdates(
                grepStart, finalText: &finalText, toolNames: &toolNames, toolKinds: &toolKinds,
                suppressedToolCallIDs: &suppressed, ohmMCPCallIDs: &ohmMCPCallIDs) == [
                    .toolCallStarted(name: "Grep", callID: "gr_1"),
                    .toolCallDetail(callID: "gr_1", kind: .codeSearch, target: "ActivityClock", count: nil),
                ])

        // Clean redundant nouns and shorten escaping relative paths.
        #expect(ACPHarness.cleanACPTitle("Read File ../../../foo.swift", rawKind: "read") == "foo.swift")
        #expect(ACPHarness.cleanACPTitle("Open Directory ../../bar", rawKind: "read") == "bar")

        let escapingRead: [String: Any] = [
            "method": "session/update",
            "params": [
                "update": [
                    "sessionUpdate": "tool_call",
                    "toolCallId": "esc_1",
                    "kind": "read",
                    "title": "Read File ../../../foo.swift",
                ]
            ],
        ]
        #expect(
            ACPHarness.parseSessionUpdates(
                escapingRead, finalText: &finalText, toolNames: &toolNames, toolKinds: &toolKinds,
                suppressedToolCallIDs: &suppressed, ohmMCPCallIDs: &ohmMCPCallIDs) == [
                    .toolCallStarted(name: "read", callID: "esc_1"),
                    .toolCallDetail(callID: "esc_1", kind: .read, target: "foo.swift", count: nil),
                ])

        // Non-exact-label calls whose title includes an internal runtime path stay visible without leaking the path.
        let otherInternalStart: [String: Any] = [
            "method": "session/update",
            "params": [
                "update": [
                    "sessionUpdate": "tool_call",
                    "toolCallId": "oth_1",
                    "kind": "other",
                    "title": "Delete /Users/dev/.gemini/antigravity/brain/plan.md",
                ]
            ],
        ]
        #expect(
            ACPHarness.parseSessionUpdates(
                otherInternalStart, finalText: &finalText, toolNames: &toolNames, toolKinds: &toolKinds,
                suppressedToolCallIDs: &suppressed, ohmMCPCallIDs: &ohmMCPCallIDs) == [
                    .toolCallStarted(name: "other", callID: "oth_1"),
                    .toolCallDetail(callID: "oth_1", kind: .other, target: nil, count: nil),
                ])
        #expect(toolNames["oth_1"] == "other")

        // Empty non-end_turn stop reasons produce non-empty readable messages without raw RPC identifiers.
        for stopReason in ["max_tokens", "max_turn_requests", "refusal", "cancelled"] {
            let msg = ACPHarness.emptyResponseFailureMessage(stopReason: stopReason, agentName: "Antigravity")
            #expect(!msg.isEmpty)
            #expect(!msg.contains(stopReason))
            #expect(!msg.contains("session/prompt"))
        }
    }

    @Test("Claude Code suppresses ToolSearch, emits canonical TodoWrite, and avoids raw error subtypes")
    func claudeInternalToolsAndSubtypes() {
        var finalText = "Let me check tools first."
        var toolNames: [String: String] = [:]
        var sawThinking = false
        var suppressed: Set<String> = []

        // ToolSearch-only assistant message still clears pre-tool narration and emits no text.
        let toolSearchOnly: [String: Any] = [
            "type": "assistant",
            "message": [
                "content": [
                    ["type": "text", "text": "Let me look up tools."],
                    ["type": "tool_use", "id": "ts_only", "name": "ToolSearch", "input": ["query": "browser"]],
                ]
            ],
        ]
        let toolSearchOnlyEvents = ClaudeCodeHarness.events(
            from: toolSearchOnly, finalText: &finalText, toolNames: &toolNames, sawThinkingDelta: &sawThinking,
            suppressedToolUseIDs: &suppressed)
        #expect(toolSearchOnlyEvents.isEmpty)
        #expect(finalText.isEmpty)
        #expect(suppressed.contains("ts_only"))

        let toolSearchOnlyResult: [String: Any] = [
            "type": "user",
            "message": [
                "content": [
                    ["type": "tool_result", "tool_use_id": "ts_only", "is_error": false]
                ]
            ],
        ]
        #expect(
            ClaudeCodeHarness.events(
                from: toolSearchOnlyResult, finalText: &finalText, toolNames: &toolNames,
                sawThinkingDelta: &sawThinking, suppressedToolUseIDs: &suppressed
            ).isEmpty)
        #expect(suppressed.isEmpty)

        let startObj: [String: Any] = [
            "type": "assistant",
            "message": [
                "content": [
                    ["type": "tool_use", "id": "ts_1", "name": "ToolSearch", "input": ["query": "browser"]],
                    ["type": "tool_use", "id": "td_1", "name": "TodoWrite", "input": ["todos": []]],
                ]
            ],
        ]
        let startEvents = ClaudeCodeHarness.events(
            from: startObj, finalText: &finalText, toolNames: &toolNames, sawThinkingDelta: &sawThinking,
            suppressedToolUseIDs: &suppressed)
        #expect(
            startEvents == [
                .toolCallStarted(name: "TodoWrite", callID: "td_1"),
                .toolCallDetail(callID: "td_1", kind: .reasoning, target: nil, count: nil),
            ])
        #expect(suppressed.contains("ts_1"))

        let resultObj: [String: Any] = [
            "type": "user",
            "message": [
                "content": [
                    ["type": "tool_result", "tool_use_id": "ts_1", "is_error": false],
                    ["type": "tool_result", "tool_use_id": "td_1", "is_error": false],
                ]
            ],
        ]
        let resultEvents = ClaudeCodeHarness.events(
            from: resultObj, finalText: &finalText, toolNames: &toolNames, sawThinkingDelta: &sawThinking,
            suppressedToolUseIDs: &suppressed)
        #expect(resultEvents == [.toolCallFinished(name: "TodoWrite", callID: "td_1", isError: false)])
        #expect(suppressed.isEmpty)

        for subtype in [
            "error_max_turns",
            "error_during_execution",
            "error_max_budget_usd",
            "error_max_structured_output_retries",
        ] {
            let msg = ClaudeCodeHarness.resultErrorFallback(subtype: subtype)
            #expect(!msg.isEmpty)
            #expect(!msg.contains(subtype))
        }
    }

    @Test("ActivityClock distinguishes idle vs maxBusyDuration timeout reasons and messages")
    func activityClockTimeoutReasons() async {
        let idleClock = ActivityClock()
        #expect(idleClock.didTimeOut == false)
        #expect(idleClock.timeoutReason == nil)

        let idleFired = Mutex(false)
        let idleWatchdog = idleClock.startWatchdog(timeoutSeconds: 0.05) {
            idleFired.withLock { $0 = true }
        }
        await idleWatchdog.value
        #expect(idleFired.withLock { $0 } == true)
        #expect(idleClock.didTimeOut == true)
        #expect(idleClock.timeoutReason == .idle)

        let busyClock = ActivityClock()
        let busyFired = Mutex(false)
        let busyWatchdog = busyClock.startWatchdog(
            timeoutSeconds: 0.05,
            maxBusyPauseSeconds: 0.12,
            isBusy: { true },
            onTimeout: { busyFired.withLock { $0 = true } }
        )
        await busyWatchdog.value
        #expect(busyFired.withLock { $0 } == true)
        #expect(busyClock.didTimeOut == true)
        #expect(busyClock.timeoutReason == .maxBusyDuration)

        let idleMessage = ActivityClock.timeoutMessage(agentName: "Codex", reason: .idle)
        let busyMessage = ActivityClock.timeoutMessage(agentName: "Codex", reason: .maxBusyDuration)
        #expect(!idleMessage.isEmpty)
        #expect(!busyMessage.isEmpty)
        #expect(idleMessage != busyMessage)
    }
}
