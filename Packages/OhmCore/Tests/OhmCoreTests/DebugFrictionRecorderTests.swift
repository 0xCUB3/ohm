#if DEBUG
import Foundation
import Testing
@testable import OhmCore

@Suite("DebugFrictionRecorder")
struct DebugFrictionRecorderTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-friction-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func readAllBytes(in dir: URL) throws -> String {
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "jsonl" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
    }

    @Test("Canary secrets in URL paths, titles, HUDs, prompts, and Private Spaces never leak into JSONL")
    @MainActor
    func canaryRedaction() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let recorder = DebugFrictionRecorder(
            directory: dir,
            platform: "macOS",
            enabledOverride: true,
            logPrivateStructural: false,
            stripSites: false
        )

        let secretPath = "CANARY_SECRET_PATH_991"
        let secretQuery = "CANARY_TOKEN_XYZ"
        let secretPrompt = "CANARY_PROMPT_BODY_442"
        let secretTitle = "CANARY_TAB_TITLE_773"
        let secretPrivateHost = "canary-private-site.example"

        let tabID = UUID()
        let spaceID = UUID()
        let msgID = UUID()

        // Normal flow with canary secrets in path, query, HUD, and prompt
        recorder.withAttempt(
            name: "navigate",
            surface: .page,
            tabID: tabID,
            spaceID: spaceID,
            siteURL: URL(string: "https://docs.github.com/\(secretPath)?token=\(secretQuery)")
        ) {
            recorder.recordHUD("Reopened \(secretTitle)")
            recorder.recordAsk(.submit, messageID: msgID, promptText: secretPrompt, provider: "onDevice")
            recorder.recordAsk(.firstOutput, messageID: msgID, provider: "onDevice")
            recorder.recordAsk(.complete, messageID: msgID, provider: "onDevice")
        }

        // Transition into Private Space: clears ring buffer and drops Private events completely
        recorder.setPrivateContext(true)
        #expect(recorder.recentEvents.isEmpty)
        recorder.recordNavigation(
            .start,
            tabID: UUID(),
            url: URL(string: "https://\(secretPrivateHost)/secret"),
            engine: "webkit",
            isPrivate: true
        )
        recorder.recordAsk(.submit, messageID: UUID(), promptText: "CANARY_PRIVATE_PROMPT", isPrivate: true)
        recorder.flushSync()

        let raw = try readAllBytes(in: dir)
        #expect(raw.contains("\"site\":\"github.com\""))
        #expect(raw.contains("\"hud\":\"reopened\""))
        #expect(!raw.contains(secretPath))
        #expect(!raw.contains(secretQuery))
        #expect(!raw.contains(secretPrompt))
        #expect(!raw.contains(secretTitle))
        #expect(!raw.contains(secretPrivateHost))
        #expect(!raw.contains("CANARY_PRIVATE_PROMPT"))
        #expect(!raw.contains(tabID.uuidString))
        #expect(!raw.contains(spaceID.uuidString))
    }

    @Test("Private structural opt-in records p:1 with zero identifying fields")
    @MainActor
    func privateStructuralOptIn() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let recorder = DebugFrictionRecorder(
            directory: dir,
            platform: "iOS",
            enabledOverride: true,
            logPrivateStructural: true,
            stripSites: false
        )
        recorder.setPrivateContext(true)
        recorder.recordAsk(.blocked, messageID: UUID(), promptText: "SECRET_PRIVATE", provider: "claude", isPrivate: true)
        recorder.recordNavigation(.fail, tabID: UUID(), url: URL(string: "https://secretbank.com/login"), engine: "webkit", isPrivate: true)
        recorder.flushSync()

        let raw = try readAllBytes(in: dir)
        #expect(raw.contains("\"p\":1"))
        #expect(raw.contains("\"n\":\"ask.blocked\""))
        #expect(raw.contains("\"n\":\"nav.fail\""))
        #expect(!raw.contains("secretbank"))
        #expect(!raw.contains("SECRET_PRIVATE"))
        #expect(!raw.contains("\"site\""))
        #expect(!raw.contains("\"tab\""))
        #expect(!raw.contains("\"sp\""))
        #expect(!raw.contains("\"hash\""))
    }

    @Test("Attempt correlation threads parentAttemptID and mark severity bumps on repeat")
    @MainActor
    func attemptCorrelationAndMarks() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let recorder = DebugFrictionRecorder(directory: dir, platform: "macOS", enabledOverride: true)
        recorder.withAttempt(name: "closeTab", surface: .page) {
            _ = recorder.withAttempt(name: "closeTabID", surface: .page) { true }
        }
        let s1 = recorder.markFriction(surface: .page, engine: "webkit", isLoading: true, askInFlight: false)
        let s2 = recorder.markFriction(surface: .page, engine: "webkit", isLoading: true, askInFlight: false)
        let s3 = recorder.markFriction(surface: .page, engine: "webkit", isLoading: true, askInFlight: false)
        let s4 = recorder.markFriction(surface: .page, engine: "webkit", isLoading: true, askInFlight: false)
        #expect(s1 == 1 && s2 == 2 && s3 == 3 && s4 == 3)

        let child = recorder.recentEvents.first { $0.n == "closeTabID" }
        let parent = recorder.recentEvents.first { $0.n == "closeTab" }
        #expect(child?.pid == parent?.aid)
    }

    @Test("safeEnumCaseName strips associated values")
    func enumCaseStripping() {
        enum SampleCmd {
            case navigate(String)
            case newTab
        }
        #expect(DebugFrictionRecorder.safeEnumCaseName(SampleCmd.navigate("https://secret.example/x")) == "navigate")
        #expect(DebugFrictionRecorder.safeEnumCaseName(SampleCmd.newTab) == "newTab")
    }

    @Test("DebugStoreProbe tracks open, close, reopen, and Private Space silence without editing BrowserStore")
    @MainActor
    func storeProbeDiffs() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let recorder = DebugFrictionRecorder(directory: dir, platform: "macOS", enabledOverride: true)
        let store = BrowserStore.sample()
        let probe = DebugStoreProbe(store: store, recorder: recorder)
        defer { probe.stop() }

        let opened = store.openTab(url: URL(string: "https://example.org/secret-path")!)
        try await Task.sleep(for: .milliseconds(40))
        store.closeTab(opened.id)
        try await Task.sleep(for: .milliseconds(40))
        _ = store.reopenLastClosedTab()
        try await Task.sleep(for: .milliseconds(40))
        store.isAskPanelOpen = true
        try await Task.sleep(for: .milliseconds(40))

        // Switch into Private Space: ring buffer must purge and private actions must not emit.
        if let privateSpace = store.spaces.first(where: { $0.kind == .private }) {
            store.selectSpace(privateSpace.id)
            try await Task.sleep(for: .milliseconds(40))
            _ = store.openTab(url: URL(string: "https://private-bank.example/accounts")!)
            try await Task.sleep(for: .milliseconds(40))
        }

        recorder.flushSync()
        let raw = try readAllBytes(in: dir)
        #expect(raw.contains("\"n\":\"store.tabOpened\""))
        #expect(raw.contains("\"n\":\"store.tabClosed\""))
        #expect(raw.contains("\"n\":\"store.tabReopened\""))
        #expect(raw.contains("\"n\":\"store.askOpened\""))
        #expect(!raw.contains("secret-path"))
        #expect(!raw.contains("private-bank"))
        #expect(recorder.recentEvents.isEmpty)
    }

    @Test("Real DebugFrictionRecorder JSONL parses cleanly through Scripts/friction_report")
    @MainActor
    func realJSONLToReportCLI() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let recorder = DebugFrictionRecorder(directory: dir, platform: "macOS", enabledOverride: true)
        let tabID = UUID()
        let msgID = UUID()
        recorder.recordNavigation(.start, tabID: tabID, url: URL(string: "https://sub.example.com/private-path?tok=1")!)
        recorder.recordNavigation(.crash, tabID: tabID, url: URL(string: "https://sub.example.com/private-path?tok=1")!, engine: "webkit")
        recorder.recordAsk(.submit, messageID: msgID, promptText: "Sensitive prompt text", provider: "claude")
        recorder.recordAsk(.stop, messageID: msgID, provider: "claude")
        recorder.recordDeadInput(kind: "click.deadChrome", surface: .page, elapsedWaitMs: 450)
        recorder.recordHitch(durationMs: 260, surface: .page)
        recorder.recordHUD("Couldn't connect to server")
        _ = recorder.markFriction(surface: .page, engine: "webkit", isLoading: false, askInFlight: false)
        recorder.flushSync()

        // Locate Scripts/friction_report relative to this test file.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // OhmCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // OhmCore
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // ohm
        let cli = repoRoot.appendingPathComponent("Scripts/friction_report")
        guard FileManager.default.isExecutableFile(atPath: cli.path) else {
            return
        }

        let proc = Process()
        proc.executableURL = cli
        proc.arguments = ["--dir", dir.path, "--day", "all", "--json"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        try proc.run()
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0)

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let clusters = try #require(json["clusters"] as? [[String: Any]])
        let detectors = Set(clusters.compactMap { $0["detector"] as? String })
        #expect(detectors.contains("engine_pain"))
        #expect(detectors.contains("ask_recovery"))
        #expect(detectors.contains("dead_action"))
        #expect(detectors.contains("wait_hitch"))
        let marks = try #require(json["marks"] as? [[String: Any]])
        #expect(marks.count == 1)
        let rawReport = String(decoding: data, as: UTF8.self)
        #expect(!rawReport.contains("private-path"))
        #expect(!rawReport.contains("Sensitive prompt"))
    }
}
#endif
