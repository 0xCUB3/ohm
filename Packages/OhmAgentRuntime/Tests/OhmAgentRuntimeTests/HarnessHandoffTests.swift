import Darwin
import Foundation
import OhmCore
import Testing
@testable import OhmAgentRuntime

@Suite("T3 Harness Handoff")
struct HarnessHandoffTests {
    @Test("A -> B -> A watermark invalidation starts A fresh instead of resuming pre-B session")
    func aToBToAInvalidatesA() {
        var book = WrappedSessionBook()
        let keyA = WrappedSessionBook.scopeKey(spaceID: nil, harness: .claudeCode, permissionMode: .guardMode, workingDirectory: nil)
        let keyB = WrappedSessionBook.scopeKey(spaceID: nil, harness: .codex, permissionMode: .guardMode, workingDirectory: nil)

        let turn1A = book.claudeTurn(key: keyA, allowReuse: true)
        #expect(turn1A.resumeID == nil)
        let reply1A = UUID()
        book.recordSuccess(key: keyA, harness: .claudeCode, codexThread: nil, allowReuse: true, generation: book.generation, replyID: reply1A)

        // Turn 2 on B
        let codexThread = WrappedSessionBook.CodexThread(id: "thr-b-1", usage: nil)
        let reply2B = UUID()
        book.recordSuccess(key: keyB, harness: .codex, codexThread: codexThread, allowReuse: true, generation: book.generation, replyID: reply2B)

        // Switching back to A while latest reply belongs to B forgets A's stale session.
        let staleA = book.forgetIfStale(forKey: keyA, latestReplyMessageID: reply2B)
        #expect(staleA.forgot == true)
        let turn3A = book.claudeTurn(key: keyA, allowReuse: true)
        #expect(turn3A.resumeID == nil)
        #expect(turn3A.sessionID != turn1A.sessionID)
    }

    @Test("Author of latest reply keeps resuming without forgetting")
    func latestReplyAuthorResumes() {
        var book = WrappedSessionBook()
        let key = WrappedSessionBook.scopeKey(spaceID: nil, harness: .claudeCode, permissionMode: .guardMode, workingDirectory: nil)

        let turn1 = book.claudeTurn(key: key, allowReuse: true)
        let reply1 = UUID()
        book.recordSuccess(key: key, harness: .claudeCode, codexThread: nil, allowReuse: true, generation: book.generation, replyID: reply1)

        let stale = book.forgetIfStale(forKey: key, latestReplyMessageID: reply1)
        #expect(stale.forgot == false)

        let turn2 = book.claudeTurn(key: key, allowReuse: true)
        #expect(turn2.sessionID == turn1.sessionID)
        #expect(turn2.resumeID == turn1.sessionID.uuidString)
    }

    @Test("Local or unknown reply UUID marks prior wrapped agent stale")
    func localAnswerMarksWrappedStale() {
        var book = WrappedSessionBook()
        let keyCodex = WrappedSessionBook.scopeKey(spaceID: nil, harness: .codex, permissionMode: .guardMode, workingDirectory: nil)
        let reply1 = UUID()
        book.recordSuccess(
            key: keyCodex,
            harness: .codex,
            codexThread: .init(id: "thr-1", usage: nil),
            allowReuse: true,
            generation: book.generation,
            replyID: reply1
        )
        #expect(book.codexThread(key: keyCodex, allowReuse: true)?.id == "thr-1")

        let localReplyID = UUID()
        let result = book.forgetIfStale(forKey: keyCodex, latestReplyMessageID: localReplyID)
        #expect(result.forgot == true)
        #expect(book.codexThread(key: keyCodex, allowReuse: true) == nil)
    }

    @Test("Fresh prewarm reservation survives forgetIfStale before first reply")
    func freshPrewarmReservationSurvives() {
        var book = WrappedSessionBook()
        let key = WrappedSessionBook.scopeKey(spaceID: nil, harness: .claudeCode, permissionMode: .guardMode, workingDirectory: nil)
        let reserved = book.peekOrReserveClaudeSession(forKey: key, allowReuse: true)

        let check = book.forgetIfStale(forKey: key, latestReplyMessageID: UUID())
        #expect(check.forgot == false)
        let turn1 = book.claudeTurn(key: key, allowReuse: true)
        #expect(turn1.sessionID == reserved.sessionID)
        #expect(turn1.resumeID == nil)
    }

    @Test("Permission modes and same-kind ACP agents maintain separate watermarks")
    func separateScopesAndACPAgents() {
        var book = WrappedSessionBook()
        let spaceID = UUID()
        let guardKey = WrappedSessionBook.scopeKey(spaceID: spaceID, harness: .claudeCode, permissionMode: .guardMode, workingDirectory: nil)
        let fullKey = WrappedSessionBook.scopeKey(spaceID: spaceID, harness: .claudeCode, permissionMode: .fullAccess, workingDirectory: nil)

        let guardTurn = book.claudeTurn(key: guardKey, allowReuse: true)
        let replyGuard = UUID()
        book.recordSuccess(key: guardKey, harness: .claudeCode, codexThread: nil, allowReuse: true, generation: book.generation, replyID: replyGuard)

        let fullTurn = book.claudeTurn(key: fullKey, allowReuse: true)
        let replyFull = UUID()
        book.recordSuccess(key: fullKey, harness: .claudeCode, codexThread: nil, allowReuse: true, generation: book.generation, replyID: replyFull)

        #expect(book.forgetIfStale(forKey: guardKey, latestReplyMessageID: replyFull).forgot == true)
        #expect(book.claudeTurn(key: guardKey, allowReuse: true).resumeID == nil)
        #expect(guardTurn.sessionID != fullTurn.sessionID)
        #expect(book.forgetIfStale(forKey: fullKey, latestReplyMessageID: replyFull).forgot == false)

        // Same-kind ACP agents (gemini vs opencode) keyed independently via acpKey
        let acpScope = WrappedSessionBook.scopeKey(spaceID: spaceID, harness: .acp, permissionMode: .guardMode, workingDirectory: nil)
        let geminiKey = WrappedSessionBook.acpKey(executablePath: "/usr/local/bin/gemini", arguments: ["--acp"], scopeKey: acpScope)
        let openCodeKey = WrappedSessionBook.acpKey(executablePath: "/usr/local/bin/opencode", arguments: ["acp"], scopeKey: acpScope)

        let geminiReply = UUID()
        book.recordSuccess(key: acpScope, harness: .acp, codexThread: nil, allowReuse: true, generation: book.generation, agentKey: geminiKey, replyID: geminiReply)
        let openCodeReply = UUID()
        book.recordSuccess(key: acpScope, harness: .acp, codexThread: nil, allowReuse: true, generation: book.generation, agentKey: openCodeKey, replyID: openCodeReply)

        #expect(book.forgetIfStale(forKey: acpScope, agentKey: geminiKey, latestReplyMessageID: openCodeReply).forgot == true)
        #expect(book.forgetIfStale(forKey: acpScope, agentKey: openCodeKey, latestReplyMessageID: openCodeReply).forgot == false)
    }

    @Test("Ephemeral/Private reuse=false skips watermark and Claude/Codex disable persistence even in Full Access")
    func ephemeralAndNoSessionPersistence() {
        var book = WrappedSessionBook()
        let key = WrappedSessionBook.scopeKey(spaceID: nil, harness: .claudeCode, permissionMode: .fullAccess, workingDirectory: nil)
        let replyID = UUID()
        book.recordSuccess(key: key, harness: .claudeCode, codexThread: nil, allowReuse: false, generation: book.generation, replyID: replyID)
        #expect(book.forgetIfStale(forKey: key, latestReplyMessageID: UUID()).forgot == false)

        let fullAccessEphemeral = HarnessRequest(
            prompt: "Audit config",
            workingDirectory: URL(fileURLWithPath: "/tmp/ohm-repo", isDirectory: true),
            permissionMode: .fullAccess,
            persistSession: false
        )
        let args = ClaudeCodeHarness.buildArguments(
            executablePath: "/opt/homebrew/bin/claude",
            request: fullAccessEphemeral,
            mcpConfigPath: "/tmp/mcp.json"
        )
        #expect(args.contains("--permission-mode"))
        #expect(args.contains("bypassPermissions"))
        #expect(args.contains("--no-session-persistence"))

        let codexFullAccessEphemeralArgs = CodexHarness.buildArguments(
            executablePath: "/opt/homebrew/bin/codex",
            mode: .execJSON,
            request: fullAccessEphemeral
        )
        #expect(codexFullAccessEphemeralArgs.contains("--dangerously-bypass-approvals-and-sandbox"))
        #expect(codexFullAccessEphemeralArgs.contains("--ephemeral"))

        let resumedReq = HarnessRequest(
            prompt: "Continue",
            permissionMode: .fullAccess,
            resumeSessionID: UUID().uuidString,
            persistSession: false
        )
        let resumedArgs = ClaudeCodeHarness.buildArguments(
            executablePath: "/opt/homebrew/bin/claude",
            request: resumedReq,
            mcpConfigPath: "/tmp/mcp.json"
        )
        #expect(!resumedArgs.contains("--no-session-persistence"))

        let codexResumedArgs = CodexHarness.buildArguments(
            executablePath: "/opt/homebrew/bin/codex",
            mode: .execJSON,
            request: resumedReq
        )
        #expect(!codexResumedArgs.contains("--ephemeral"))

        let persistentReq = HarnessRequest(
            prompt: "Persist",
            permissionMode: .fullAccess,
            persistSession: true
        )
        let codexPersistentArgs = CodexHarness.buildArguments(
            executablePath: "/opt/homebrew/bin/codex",
            mode: .execJSON,
            request: persistentReq
        )
        #expect(!codexPersistentArgs.contains("--ephemeral"))
    }

    @Test("reset, forget, and stale-generation recordSuccess guard watermarks")
    func resetForgetAndStaleGeneration() {
        var book = WrappedSessionBook()
        let key = WrappedSessionBook.scopeKey(spaceID: nil, harness: .codex, permissionMode: .guardMode, workingDirectory: nil)
        let oldGen = book.generation
        _ = book.reset()

        // Stale-generation recordSuccess must be ignored
        let staleReply = UUID()
        book.recordSuccess(key: key, harness: .codex, codexThread: .init(id: "thr-stale", usage: nil), allowReuse: true, generation: oldGen, replyID: staleReply)
        #expect(book.codexThread(key: key, allowReuse: true) == nil)
        #expect(book.forgetIfStale(forKey: key, latestReplyMessageID: UUID()).forgot == false)

        // Fresh turn then explicit forget clears watermark
        let reply1 = UUID()
        book.recordSuccess(key: key, harness: .codex, codexThread: .init(id: "thr-live", usage: nil), allowReuse: true, generation: book.generation, replyID: reply1)
        _ = book.forget(key: key, acpKey: key, generation: book.generation)
        #expect(book.forgetIfStale(forKey: key, latestReplyMessageID: UUID()).forgot == false)
    }

    @Test("Stale warm MockACPAgent is evicted by forgetIfStale and stops cleanly with zero tracked PID")
    func staleWarmACPEvictionAndStop() async throws {
        let agent = try MockACPAgent()
        defer { agent.remove() }

        let harness = agent.makeHarness()
        let warmReq = HarnessRequest(prompt: "", workingDirectory: agent.directory, persistSession: true)
        await harness.prewarm(request: warmReq)
        let pid = await harness.warmPID
        #expect(pid != nil)
        if let pid {
            #expect(SubprocessLifecycle.isTrackedPID(pid))
        }

        var book = WrappedSessionBook()
        let scope = WrappedSessionBook.scopeKey(spaceID: nil, harness: .acp, permissionMode: .guardMode, workingDirectory: agent.directory)
        let acpKey = WrappedSessionBook.acpKey(executablePath: "/usr/bin/python3", arguments: [agent.script.path], scopeKey: scope)
        book.keepWarmACP(harness, acpKey: acpKey, allowReuse: true)
        let acpReply = UUID()
        book.recordSuccess(key: scope, harness: .acp, codexThread: nil, allowReuse: true, generation: book.generation, agentKey: acpKey, replyID: acpReply)

        let res = book.forgetIfStale(forKey: scope, agentKey: acpKey, latestReplyMessageID: UUID())
        #expect(res.forgot == true)
        #expect(res.evicted != nil)

        await res.evicted?.stop()
        if let pid {
            #expect(!SubprocessLifecycle.isTrackedPID(pid))
            let alive = kill(pid, 0)
            #expect(alive == -1 && errno == ESRCH)
        }
    }

    @Test("OhmContextLayer.buildHandoffContext respects budget, keeps messages intact, prioritizes key turns, and scrubs secrets")
    func handoffContextPacketBehavior() {
        #expect(OhmContextLayer.buildHandoffContext(messages: [], targetHarness: "Codex") == nil)

        let sampleTurns: [HarnessHandoffTurn] = [
            HarnessHandoffTurn(id: UUID(), role: .user, text: "Original goal: audit billing page"),
            HarnessHandoffTurn(id: UUID(), role: .assistant, text: "Checked invoices with sk-proj-1234567890ABCDEFGHIJKLMNOP", provider: "Claude", failed: false, steps: ["Read page"])
        ]
        #expect(OhmContextLayer.buildHandoffContext(messages: sampleTurns, targetHarness: "Codex", isPrivateSpace: true) == nil)

        // Construct oversized history to force omission under small budget
        var largeTurns: [HarnessHandoffTurn] = [
            HarnessHandoffTurn(id: UUID(), role: .user, text: "GOAL-ALPHA"),
            HarnessHandoffTurn(id: UUID(), role: .assistant, text: String(repeating: "MIDDLE-FILLER ", count: 250), provider: "Claude"),
            HarnessHandoffTurn(id: UUID(), role: .assistant, text: "OLD-ERROR", provider: "Claude", failed: true, steps: ["Step failed"]),
            HarnessHandoffTurn(id: UUID(), role: .user, text: "NEWEST-REQUEST-TOKEN=ghp_1234567890abcdefghijklmnopqrstuvwxyz"),
            HarnessHandoffTurn(id: UUID(), role: .assistant, text: "NEWEST-REPLY", provider: "Codex", failed: true, steps: ["Inspected form"])
        ]
        // Include a secret inside middle/newest to check scrubbing
        largeTurns[0] = HarnessHandoffTurn(id: UUID(), role: .user, text: "GOAL-ALPHA sk-proj-1234567890ABCDEFGHIJKLMNOP")

        let packet = OhmContextLayer.buildHandoffContext(
            messages: largeTurns,
            targetHarness: "Codex (GPT-5.4)",
            activeURLs: ["https://example.com/checkout?token=sk-proj-1234567890ABCDEFGHIJKLMNOP"],
            isPrivateSpace: false,
            maxTokens: 250
        )
        #expect(packet != nil)
        if let packet {
            #expect(packet.text.contains("GOAL-ALPHA"))
            #expect(packet.text.contains("NEWEST-REQUEST-TOKEN="))
            #expect(packet.text.contains("NEWEST-REPLY"))
            #expect(packet.omittedTurnCount > 0)
            // Intact messages: never cut mid-MIDDLE-FILLER
            #expect(!packet.text.contains("MIDDLE-FILLER"))
            // Failed annotation & steps preserved on kept turn
            #expect(packet.text.contains("(failed)"))
            #expect(packet.text.contains("Inspected form"))
            // Secrets scrubbed
            #expect(!packet.text.contains("sk-proj-1234567890ABCDEFGHIJKLMNOP"))
            #expect(!packet.text.contains("ghp_1234567890abcdefghijklmnopqrstuvwxyz"))

            // Inline delivery puts history ahead of live user turn
            let wrapped = packet.wrapping("Current question")
            let historyIdx = wrapped.range(of: "Earlier in this conversation")!.lowerBound
            let liveIdx = wrapped.range(of: "Current question")!.lowerBound
            #expect(historyIdx < liveIdx)

            let req = HarnessRequest(prompt: "Live prompt", dynamicContextPrompt: packet.text)
            #expect(req.userMessageForPersistentTurn.contains("Earlier in this conversation"))
            #expect(req.userMessageForPersistentTurn.hasSuffix("## User Request\nLive prompt"))
        }
    }

    @Test("OhmCore AskMessage / AskHandoffEvent / AskModelSelection / AskRouteStamp legacy decode and URL drift")
    func ohmCoreModelsCompatibility() throws {
        // Legacy AskMessage missing new fields decodes with nil defaults
        let legacyMsgJSON = #"{"id":"00000000-0000-0000-0000-000000000002","role":"assistant","text":"Hi","createdAt":0}"#
        let msg = try JSONDecoder().decode(AskMessage.self, from: Data(legacyMsgJSON.utf8))
        #expect(msg.threadID == nil)
        #expect(msg.provider == nil)
        #expect(msg.handoff == nil)

        // Unknown enum values in AskModelSelection & AskRouteStamp decode leniently
        let unknownSelJSON = #"{"engine":"futureEngine","modelID":"m1","effort":"ultra"}"#
        let decodedSel = try JSONDecoder().decode(AskModelSelection.self, from: Data(unknownSelJSON.utf8))
        #expect(decodedSel.engine == nil)
        #expect(decodedSel.effort == nil)

        let unknownStampJSON = #"{"source":"cloud9","engine":"futureEngine","effort":"ultra"}"#
        let decodedStamp = try JSONDecoder().decode(AskRouteStamp.self, from: Data(unknownStampJSON.utf8))
        #expect(decodedStamp.source == .model)
        #expect(decodedStamp.engine == nil)
        #expect(decodedStamp.effort == nil)

        // AskHandoffEvent & PageCitation.paragraphIndex round-trip
        let spaceID = UUID()
        let event = AskHandoffEvent(fromProvider: "Claude Code", fromModel: "Opus 4.6", toProvider: "Codex", toModel: "GPT-5.4")
        let fullMsg = AskMessage(
            role: .assistant,
            text: "Continued",
            citations: [PageCitation(index: 1, tabID: UUID(), tabTitle: "Doc", excerpt: "Quote", paragraphIndex: 2)],
            threadID: UUID(),
            provider: .codex,
            handoff: event
        )
        let roundTripped = try JSONDecoder().decode(AskMessage.self, from: JSONEncoder().encode(fullMsg))
        #expect(roundTripped.handoff == event)
        #expect(roundTripped.provider == .codex)
        #expect(roundTripped.citations.first?.paragraphIndex == 2)

        // Trailing-slash normalization in BrowserTab.hasDriftedFromHome
        let tab = BrowserTab(spaceID: spaceID, title: "Home", urlString: "https://example.com/", homeURLString: "https://example.com")
        #expect(!tab.hasDriftedFromHome)
        let drifted = BrowserTab(spaceID: spaceID, title: "Other", urlString: "https://example.com/pricing", homeURLString: "https://example.com/")
        #expect(drifted.hasDriftedFromHome)
    }

    @Test("Keep on this Mac local-only turns are excluded from cloud handoff packets by default")
    func localOnlyTurnsExcludedFromCloudHandoff() {
        let onlyLocalTurns: [HarnessHandoffTurn] = [
            HarnessHandoffTurn(id: UUID(), role: .user, text: "Private local prompt", isLocalOnly: true),
            HarnessHandoffTurn(id: UUID(), role: .assistant, text: "Private local answer", provider: "Apple Intelligence", isLocalOnly: true)
        ]
        // Cloud handoff excludes local-only turns by default
        #expect(OhmContextLayer.buildHandoffContext(messages: onlyLocalTurns, targetHarness: "Claude Code") == nil)

        // On-device Ask can still opt into its own local-only history
        let onDevicePacket = OhmContextLayer.buildHandoffContext(
            messages: onlyLocalTurns,
            targetHarness: "On this Mac",
            includeLocalOnlyTurns: true
        )
        #expect(onDevicePacket != nil)
        #expect(onDevicePacket?.text.contains("Private local prompt") == true)

        let mixedTurns: [HarnessHandoffTurn] = [
            HarnessHandoffTurn(id: UUID(), role: .user, text: "CLOUD-GOAL-1", isLocalOnly: false),
            HarnessHandoffTurn(id: UUID(), role: .assistant, text: "CLOUD-REPLY-1", provider: "Claude", isLocalOnly: false),
            HarnessHandoffTurn(id: UUID(), role: .user, text: "LOCAL-SECRET-PROMPT", isLocalOnly: true),
            HarnessHandoffTurn(id: UUID(), role: .assistant, text: "LOCAL-SECRET-REPLY", provider: "Apple Intelligence", isLocalOnly: true)
        ]
        let cloudPacket = OhmContextLayer.buildHandoffContext(messages: mixedTurns, targetHarness: "Codex")
        #expect(cloudPacket != nil)
        #expect(cloudPacket?.transferredTurnCount == 2)
        #expect(cloudPacket?.text.contains("CLOUD-GOAL-1") == true)
        #expect(cloudPacket?.text.contains("CLOUD-REPLY-1") == true)
        #expect(cloudPacket?.text.contains("LOCAL-SECRET-PROMPT") == false)
        #expect(cloudPacket?.text.contains("LOCAL-SECRET-REPLY") == false)
    }
}
