import CryptoKit
import Foundation
import Synchronization
import Testing

@testable import OhmAgentRuntime

@Suite("OhmScheduledTaskStore")
struct OhmScheduledTaskStoreTests {
    // MARK: - Helpers

    private func withStore(
        delivering: (@Sendable (OhmScheduledTask) async -> Bool)? = nil,
        dispatchHandler: @escaping @Sendable (OhmScheduledTask) async -> Void = { _ in },
        _ body: (OhmScheduledTaskStore, URL) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-schedule-tests-\(UUID().uuidString)", isDirectory: true)
        let url = root.appendingPathComponent("Ask/schedules.json")
        defer { try? FileManager.default.removeItem(at: root) }
        let store: OhmScheduledTaskStore
        if let delivering {
            store = OhmScheduledTaskStore(storeURL: url, delivering: delivering)
        } else {
            store = OhmScheduledTaskStore(storeURL: url, dispatchHandler: dispatchHandler)
        }
        try await body(store, url)
    }

    private func waitUntil(_ condition: () -> Bool, attempts: Int = 40, intervalMs: Int = 50) async -> Bool {
        for _ in 0..<attempts {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(intervalMs))
        }
        return condition()
    }

    // MARK: - Tests

    @Test("Does not create files or arm timer when empty")
    func zeroIdleWhenEmpty() async throws {
        try await withStore { store, url in
            store.loadIfNeeded()
            #expect(store.list().isEmpty && !store.hasArmedTimer)
            #expect(!FileManager.default.fileExists(atPath: url.path))
            #expect(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
        }
    }

    @Test("Persists atomically with 0600 permissions and removes file when last task is deleted")
    func persistencePermissionsAndCleanup() async throws {
        try await withStore { store, url in
            let created = try store.create(
                OhmScheduledTask(
                    title: "Daily brief", prompt: "Summarize tabs", schedule: .interval(everySeconds: 3_600),
                    enabled: true))
            #expect(FileManager.default.fileExists(atPath: url.path))
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600 && store.hasArmedTimer)

            let tasks = OhmScheduledTaskStore(storeURL: url).list()
            #expect(tasks.count == 1 && tasks[0].id == created.id)
            #expect(tasks[0].title == "Daily brief")

            try store.delete(id: created.id)
            #expect(store.list().isEmpty && !store.hasArmedTimer)
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
    }

    @Test("Pause disarms timer and resume re-arms for future date")
    func pauseAndResume() async throws {
        try await withStore { store, _ in
            let task = try store.create(
                OhmScheduledTask(
                    title: "Check PRs", prompt: "List open PRs", schedule: .interval(everySeconds: 600)))
            #expect(store.hasArmedTimer)

            let paused = try store.pause(id: task.id)
            #expect(!paused.enabled && paused.nextRunAt == nil && !store.hasArmedTimer)

            let resumed = try store.resume(id: task.id)
            #expect(resumed.enabled && resumed.nextRunAt != nil && store.hasArmedTimer)
        }
    }

    @Test("Fixed-time calculation respects timezone and DST transitions")
    func fixedTimeDSTSafeCalculation() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))

        // Spring forward in 2026: Sunday March 8 at 02:00 -> 03:00 EDT.
        let beforeSpring = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 1, minute: 30)))
        let nextAfterGap = try #require(
            OhmTaskSchedule.fixedTime(hour: 2, minute: 30, weekdays: [1])
                .nextFireDate(after: beforeSpring, calendar: calendar))
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: nextAfterGap)
        #expect(nextAfterGap > beforeSpring)
        #expect(parts.year == 2026 && parts.month == 3 && parts.day == 8 && parts.hour == 3 && parts.minute == 30)

        // Weekday filtering: Monday = 2. Starting Tuesday -> next Monday.
        let tuesday = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 10, minute: 0)))
        let nextMonday = try #require(
            OhmTaskSchedule.fixedTime(hour: 9, minute: 0, weekdays: [2])
                .nextFireDate(after: tuesday, calendar: calendar))
        #expect(calendar.component(.weekday, from: nextMonday) == 2 && calendar.component(.day, from: nextMonday) == 16)
    }

    @Test("Rejects legacy gateScript at decode time and skips it while preserving valid tasks")
    func gateScriptRejectedAtDecodeTime() async throws {
        let validID = UUID()
        func taskJSON(id: UUID, title: String, gate: String? = nil) -> String {
            let extra = gate.map { ",\"gateScript\":\"\($0)\"" } ?? ""
            return """
                {"id":"\(id.uuidString)","title":"\(title)","prompt":"p",\
                "schedule":{"interval":{"everySeconds":3600}},"enabled":true,"freshSession":true\(extra)}
                """
        }
        let singleLegacy = taskJSON(id: UUID(), title: "Legacy", gate: "echo pwned")
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(OhmScheduledTask.self, from: Data(singleLegacy.utf8))
        }
        try await withStore { store, url in
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("[\(singleLegacy),\(taskJSON(id: validID, title: "Valid"))]".utf8).write(to: url)
            #expect(store.allTasks().map(\.id) == [validID])
        }
    }

    @Test("Rejects interval schedules shorter than 60 seconds")
    func minimumIntervalEnforced() async throws {
        try await withStore { store, _ in
            #expect(throws: OhmScheduledTaskError.invalidSchedule("Interval must be at least 60 seconds.")) {
                try store.create(
                    OhmScheduledTask(title: "Too fast", prompt: "ping", schedule: .interval(everySeconds: 1)))
            }
            let ok = try store.create(
                OhmScheduledTask(title: "Minute", prompt: "ping", schedule: .interval(everySeconds: 60)))
            #expect(ok.schedule == .interval(everySeconds: 60))
        }
    }

    @Test("An edit that puts another task in its place keeps the task's own ID")
    func updateKeepsIdentity() async throws {
        try await withStore({ store, _ in
            let draft = OhmScheduledTask(title: "First", prompt: "Look", schedule: .interval(everySeconds: 600))
            let created = try store.create(draft)
            let updated = try store.update(id: created.id) {
                $0 = OhmScheduledTask(title: "Second", prompt: "Look again", schedule: draft.schedule)
            }
            #expect(updated.id == created.id && updated.title == "Second")
            #expect(store.allTasks().map(\.id) == [created.id])
            try store.delete(id: created.id)
            #expect(store.allTasks().isEmpty)
        })
    }

    @Test("Ownership metadata isolates tasks across threads and Spaces")
    func ownershipBoundaries() async throws {
        try await withStore { store, _ in
            let (threadA, threadB, spaceA, spaceB) = (UUID(), UUID(), UUID(), UUID())
            let task = try store.create(
                OhmScheduledTask(
                    title: "Scoped", prompt: "Work", schedule: .interval(everySeconds: 3_600),
                    boundThreadID: threadA, ownerThreadID: threadA, ownerSpaceID: spaceA))

            #expect(store.list(ownerThreadID: threadA, ownerSpaceID: spaceA).count == 1)
            #expect(store.list(ownerThreadID: threadB, ownerSpaceID: spaceA).isEmpty)
            #expect(store.list(ownerThreadID: threadA, ownerSpaceID: spaceB).isEmpty)
            #expect(store.list(ownerThreadID: threadA, ownerSpaceID: nil).isEmpty)
            #expect(store.list(ownerThreadID: nil, ownerSpaceID: spaceA).isEmpty)
            #expect(store.list().isEmpty)
            #expect(throws: OhmScheduledTaskError.unauthorized(task.id)) {
                try store.update(id: task.id, ownerThreadID: nil, ownerSpaceID: spaceA) { $0.title = "Hijack" }
            }
            #expect(throws: OhmScheduledTaskError.unauthorized(task.id)) {
                try store.update(id: task.id, ownerThreadID: threadB, ownerSpaceID: spaceA) { $0.title = "Hijack" }
            }
            #expect(throws: OhmScheduledTaskError.unauthorized(task.id)) {
                try store.delete(id: task.id, ownerThreadID: threadA, ownerSpaceID: spaceB)
            }
            await #expect(throws: OhmScheduledTaskError.unauthorized(task.id)) {
                try await store.runNow(id: task.id, ownerThreadID: threadB, ownerSpaceID: spaceB)
            }
            let unowned = try store.create(
                OhmScheduledTask(
                    title: "Unowned", prompt: "Legacy", schedule: .interval(everySeconds: 3_600)))
            #expect(store.list(ownerThreadID: threadA, ownerSpaceID: spaceA).map(\.id) == [task.id])
            #expect(Set(store.allTasks().map(\.id)) == [task.id, unowned.id])
            #expect(throws: OhmScheduledTaskError.unauthorized(unowned.id)) {
                try store.delete(id: unowned.id, ownerThreadID: threadA, ownerSpaceID: spaceA)
            }
        }
    }

    @Test("Failed delivery does not consume a once task and records durable lastError")
    func failedDeliveryPreservesOnceTask() async throws {
        try await withStore(
            delivering: { _ in false },
            { store, url in
                let manual = try store.create(
                    OhmScheduledTask(
                        title: "Manual fail", prompt: "Must not drop",
                        schedule: .once(runAt: Date().addingTimeInterval(3_600))))
                #expect(try await store.runNow(id: manual.id) == .failed)
                let afterManual = try #require(store.task(id: manual.id))
                #expect(afterManual.lastStatus == .failed && afterManual.enabled && afterManual.lastError != nil)

                let timed = try store.create(
                    OhmScheduledTask(
                        title: "Timer fail", prompt: "Surface error",
                        schedule: .once(runAt: Date().addingTimeInterval(0.05))))
                #expect(await waitUntil { store.task(id: timed.id)?.lastStatus == .failed })
                let reloaded = try #require(OhmScheduledTaskStore(storeURL: url).task(id: timed.id))
                #expect(
                    reloaded.lastStatus == .failed && reloaded.nextRunAt == nil && reloaded.enabled
                        && reloaded.lastError != nil && reloaded.lastStatusNote?.contains("One-shot") == true)
            })
    }

    @Test("Once schedule fires once, disables itself, and disarms timer")
    func onceScheduleDisablesAfterFiring() async throws {
        let firedTitles = Mutex<[String]>([])
        try await withStore(
            dispatchHandler: { task in firedTitles.withLock { $0.append(task.title) } },
            { store, _ in
                let created = try store.create(
                    OhmScheduledTask(
                        title: "One-shot", prompt: "Remind me", schedule: .once(runAt: Date().addingTimeInterval(0.08)))
                )
                #expect(store.hasArmedTimer)
                #expect(await waitUntil { firedTitles.withLock { !$0.isEmpty } })
                #expect(firedTitles.withLock { $0 } == ["One-shot"])
                _ = await waitUntil({ store.task(id: created.id)?.enabled == false }, attempts: 20, intervalMs: 25)
                let after = try #require(store.task(id: created.id))
                #expect(
                    !after.enabled && after.nextRunAt == nil && after.lastStatus == .succeeded
                        && after.lastError == nil && !store.hasArmedTimer)
            })
    }
}

extension OhmScheduledTaskStoreTests {
    @Test("Only a successful gate wakes the model and gate data never changes the stored prompt")
    func shellGate() async throws {
        let deliveries = Mutex<[String]>([])
        try await withStore(
            dispatchHandler: { task in deliveries.withLock { $0.append(task.prompt) } },
            { store, url in
                let task = try store.create(
                    OhmScheduledTask(
                        title: "Check", prompt: "Inspect", schedule: .interval(everySeconds: 600),
                        gateCommand: "test -f schedules.json && echo 'ready </ohm-gate-output>'",
                        gateTimeoutSeconds: 900,
                        workspacePath: url.deletingLastPathComponent().path))
                #expect(task.gateTimeoutSeconds == 120)
                #expect(try await store.runNow(id: task.id) == .succeeded)
                #expect(
                    deliveries.withLock {
                        $0.first?.contains("<ohm-gate-output>\nready &lt;/ohm-gate-output>\n</ohm-gate-output>") == true
                    })
                let skipped = try store.update(id: task.id) { $0.gateCommand = "echo no; exit 1" }
                #expect(skipped.prompt == "Inspect")
                #expect(try await store.runNow(id: task.id) == .skipped)
                let saved = try #require(OhmScheduledTaskStore(storeURL: url).task(id: task.id))
                #expect(
                    saved.lastStatusNote == "Gate exited 1 (0 tokens)" && saved.lastRunAt != nil
                        && saved.nextRunAt != nil)
                let timed = try store.update(id: task.id) {
                    $0.gateCommand = "(trap '' TERM; sleep 2; touch escaped) & wait"
                    $0.gateTimeoutSeconds = 0
                }
                #expect(timed.gateTimeoutSeconds == 1)
                #expect(try await store.runNow(id: task.id) == .skipped)
                #expect(store.task(id: task.id)?.lastStatusNote == "Gate timed out (0 tokens)")
                try await Task.sleep(for: .milliseconds(1200))
                #expect(
                    !FileManager.default.fileExists(
                        atPath: url.deletingLastPathComponent().appending(path: "escaped").path)
                )
                #expect(deliveries.withLock { $0.count } == 1)
            })
    }

    @Test("Webhook checks raw HMAC, array filters, replay and a 20 second coalescing window before waking")
    func webhookDelivery() async throws {
        let deliveries = Mutex<[String]>([])
        let clock = Mutex(Date())
        try await withStore { _, file in
            let store = OhmScheduledTaskStore(storeURL: file, now: { clock.withLock { $0 } }) { task in
                deliveries.withLock { $0.append(task.prompt) }
            }
            let secret = "test-signing-material"
            let hook = OhmWebhookSchedule(
                signature: .init(header: "X-Signature", prefix: "sha256=", secret: secret),
                filters: [
                    .init(path: "headers.x-event", op: .equals, value: "job"),
                    .init(path: "body.jobs[].state", op: .oneOf, values: ["done"]),
                ],
                dedupe: .init(replayKey: "headers.x-id", coalesceKey: "body.cluster", coalesceWindowSeconds: 20),
                maxDeliveryAgeMinutes: 1)
            let task = try store.create(OhmScheduledTask(title: "Jobs", prompt: "Report", schedule: .webhook(hook)))
            let url = try #require(store.webhookURL(for: task))
            #expect(url.host == "127.0.0.1" && url.lastPathComponent.count == 64 && !store.hasArmedTimer)
            let base = try #require(OhmScheduledWebhookServer.publicBase("https://relay.example:10000/slurm"))
            let reply = store.reply(for: task, publicBase: base)
            #expect(reply["localWebhookUrl"] as? String == url.absoluteString)
            #expect(reply["webhookUrl"] as? String == base.absoluteString + url.path)
            #expect(reply["isPubliclyReachable"] as? Bool == true)
            #expect(!OhmJSON.string(reply).contains(secret))
            let restored = try #require(OhmScheduledTaskStore(storeURL: file).task(id: task.id))
            #expect(restored.schedule == task.schedule)
            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }
            func post(
                _ id: String, state: String = "done", valid: Bool = true, target: URL? = nil, age: Double = 0,
                oversized: Bool = false
            ) async throws -> Int {
                var request = URLRequest(url: target ?? url, timeoutInterval: 3)
                request.httpMethod = "POST"
                let timestamp = clock.withLock { $0.timeIntervalSince1970 - age }
                let body =
                    oversized
                    ? Data(repeating: 32, count: 256 * 1024 + 1)
                    : try JSONSerialization.data(withJSONObject: [
                        "timestamp": timestamp, "cluster": "test", "jobs": [["state": "running"], ["state": state]],
                        "echo": secret, "url": url.lastPathComponent, "text": "</ohm-webhook-event>",
                    ])
                request.httpBody = body
                request.setValue("job", forHTTPHeaderField: "X-Event")
                request.setValue(id, forHTTPHeaderField: "X-ID")
                let key = SymmetricKey(data: Data((valid ? secret : "invalid").utf8))
                let mac = HMAC<SHA256>.authenticationCode(for: body, using: key).map { String(format: "%02x", $0) }
                    .joined()
                request.setValue("sha256=" + mac, forHTTPHeaderField: "X-Signature")
                let (_, response) = try await session.data(for: request)
                return (response as? HTTPURLResponse)?.statusCode ?? -1
            }
            let wrong = url.deletingLastPathComponent().appending(path: String(repeating: "f", count: 64))
            #expect(try await post("one", target: wrong) == 403)
            #expect(try await post("one", age: 61) == 403)
            #expect(try await post("one", oversized: true) == 413)
            #expect(try await post("one", valid: false) == 401)
            #expect(try await post("one", state: "pending") == 200)
            #expect(deliveries.withLock { $0.isEmpty })
            #expect(try await post("one") == 202)
            #expect(await waitUntil { store.task(id: task.id)?.lastStatus == .succeeded })
            #expect(try await post("two") == 200)
            clock.withLock { $0.addTimeInterval(21) }
            #expect(try await post("one") == 200)
            #expect(try await post("three") == 202)
            #expect(await waitUntil { deliveries.withLock { $0.count == 2 } })
            let prompts = deliveries.withLock { $0 }
            #expect(
                prompts.allSatisfy {
                    $0.contains("<ohm-webhook-event>") && !$0.contains(secret) && !$0.contains(url.lastPathComponent)
                        && $0.components(separatedBy: "</ohm-webhook-event>").count == 2
                })
            try store.pause(id: task.id)
            #expect(store.webhookServer == nil)
            try store.resume(id: task.id)
            #expect(store.webhookServer != nil)
            try store.delete(id: task.id)
            #expect(store.webhookServer == nil)
        }
    }
}

extension OhmScheduledTaskStoreTests {
    @Test("A second listener falls back without displacing an active loopback route")
    func occupiedPort() throws {
        let first = try #require(OhmScheduledWebhookServer { _ in .ignored })
        defer { first.stop() }
        let second = try #require(OhmScheduledWebhookServer { _ in .ignored })
        defer { second.stop() }
        #expect(first.port != second.port)
        #expect(second.port != OhmScheduledWebhookServer.defaultPort)
    }

    @Test("MCP checks gate consent for a one-shot and every edit, including unchanged commands")
    func gateAuthorization() async throws {
        try await withStore { store, file in
            let thread = UUID()
            let dispatcher = AgentToolDispatcher(
                artifactsDirectory: file.deletingLastPathComponent(), scheduledTaskStore: store)
            await dispatcher.setReactiveWatcherProviders(threadID: thread, pullRequestWatcher: nil)
            let command = "printf 'ready\\n'"
            let create = AgentToolCall(
                name: "schedule_task",
                argumentsJSON: OhmJSON.string([
                    "action": "create", "scheduleType": "once",
                    "runAt": Date().addingTimeInterval(3600).ISO8601Format(),
                    "title": "Review", "prompt": "Check", "gateCommand": command, "skipIfBusy": true,
                ]))
            for context in [
                AgentPolicyContext(isPrivateSpace: true, trustDialMode: .handsFree),
                AgentPolicyContext(trustDialMode: .look), AgentPolicyContext(trustDialMode: .ask),
            ] {
                let blocked = await dispatcher.dispatch(create, context: context)
                #expect(blocked.isError && store.allTasks().isEmpty)
            }
            let requests = Mutex<[AgentApprovalRequest]>([])
            let context = AgentPolicyContext(
                trustDialMode: .ask,
                approvalHandler: { request in
                    requests.withLock {
                        $0.append(request)
                        return $0.count == 1
                    }
                })
            let created = await dispatcher.dispatch(create, context: context)
            #expect(!created.isError)
            let task = try #require(store.list(ownerThreadID: thread).first)
            #expect(task.skipIfBusy && task.gateCommand == command)
            let request = try #require(requests.withLock { $0.first })
            #expect(request.detail?.contains(command) == true)
            #expect(request.detail?.contains(FileManager.default.homeDirectoryForCurrentUser.path) == true)
            let update = AgentToolCall(
                name: "schedule_task",
                argumentsJSON: OhmJSON.string([
                    "action": "update", "id": task.id.uuidString, "title": "Edited",
                ]))
            let declined = await dispatcher.dispatch(update, context: context)
            #expect(declined.isError && store.allTasks().first?.title == "Review")
            let allowed = await dispatcher.dispatch(update, context: AgentPolicyContext(trustDialMode: .handsFree))
            #expect(!allowed.isError && store.allTasks().first?.title == "Edited")
        }
    }

    @Test("A busy bound thread prevents both shell execution and model delivery")
    func busyPreflight() async throws {
        try await withStore { _, file in
            let thread = UUID()
            let store = OhmScheduledTaskStore(
                storeURL: file,
                preflight: { task in
                    if task.skipIfBusy && task.boundThreadID == thread { throw OhmScheduledTaskGate.Skip.busy }
                },
                delivering: { _ in
                    Issue.record("Unexpected delivery")
                    return false
                })
            let task = try store.create(
                OhmScheduledTask(
                    title: "Busy", prompt: "Check", schedule: .interval(everySeconds: 60),
                    boundThreadID: thread, gateCommand: "touch ran", skipIfBusy: true,
                    workspacePath: file.deletingLastPathComponent().path))
            #expect(try await store.runNow(id: task.id, ownerThreadID: thread) == .skipped)
            #expect(
                !FileManager.default.fileExists(atPath: file.deletingLastPathComponent().appending(path: "ran").path))
            #expect(store.allTasks().first?.lastStatusNote == "Thread busy (0 tokens)")
        }
    }

    @Test("Only an allowed Funnel route matching this listener can be advertised")
    func publicRoute() throws {
        let json = """
            {"TCP":{"10000":{"HTTPS":true}},"Web":{
            "host.example:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:47891"}}},
            "host.example:10000":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:47891"}}}},
            "AllowFunnel":{"host.example:10000":true}}
            """
        let status = try JSONDecoder().decode(OhmScheduledWebhookServer.FunnelStatus.self, from: Data(json.utf8))
        let local = try #require(URL(string: "http://127.0.0.1:47891"))
        #expect(status.publicURL(for: local)?.absoluteString == "https://host.example:10000")
        #expect(status.publicURL(for: local, onPort: 443) == nil)
        #expect(status.publicURL(for: URL(string: "http://127.0.0.1:47892")!) == nil)
        #expect(OhmScheduledWebhookServer.publicBase("http://relay.example") == nil)
    }

    @Test("MCP signs webhooks only with a live session secret and never echoes signing keys")
    func secretReference() async throws {
        try await withStore { store, file in
            let vault = EphemeralSecretVault()
            let dispatcher = AgentToolDispatcher(
                artifactsDirectory: file.deletingLastPathComponent(), secretVault: vault, scheduledTaskStore: store)
            await dispatcher.setReactiveWatcherProviders(threadID: UUID(), pullRequestWatcher: nil)
            func create(_ ref: String) async -> AgentToolResult {
                let call = AgentToolCall(
                    name: "schedule_task",
                    argumentsJSON: OhmJSON.string([
                        "action": "create", "title": "Push", "prompt": "Review", "scheduleType": "webhook",
                        "signature": ["header": "X-MAC", "encoding": "base64", "secretRef": ref],
                        "filters": [["path": "body.action", "op": "exists"]],
                        "dedupe": ["coalesceKey": "body.job", "coalesceWindowSeconds": 20],
                    ]))
                return await dispatcher.dispatch(call, context: AgentPolicyContext(trustDialMode: .handsFree))
            }
            let blocked = await create(file.path)
            #expect(blocked.isError && store.allTasks().isEmpty)
            let key = "never-echo-this-key"
            let refs = try await vault.writeFiles(values: ["key": key])
            let ref = try #require(refs["key"])
            let created = await create(ref)
            await vault.cleanup()
            #expect(!created.isError && !created.contentJSON.contains(key) && !created.contentJSON.contains(ref))
            let result = try #require(OhmJSON.parseObject(created.contentJSON))
            #expect(
                result["webhookUrl"] != nil && result["localWebhookUrl"] != nil && result["isPubliclyReachable"] != nil)
            #expect(OhmScheduledTaskStore(storeURL: file).allTasks().first?.schedule.webhook?.signature != nil)
        }
    }

    @Test("Decodes legacy tasks without model fields, round-trips model choice, and validates model resolution")
    func modelSelectionPersistenceAndValidation() async throws {
        let legacyID = UUID()
        let legacyJSON = """
            {"id":"\(legacyID.uuidString)","title":"Old","prompt":"Ping",\
            "schedule":{"interval":{"everySeconds":3600}},"enabled":true,"freshSession":true}
            """
        let legacy = try JSONDecoder().decode(OhmScheduledTask.self, from: Data(legacyJSON.utf8))
        #expect(legacy.providerID == nil && legacy.modelID == nil && legacy.effortID == nil)

        try await withStore { store, url in
            let created = try store.create(
                OhmScheduledTask(
                    title: "Model task", prompt: "Summarize", schedule: .interval(everySeconds: 3_600),
                    providerID: "codex", modelID: "gpt-6.2-astra", effortID: "high"))
            let reloaded = try #require(OhmScheduledTaskStore(storeURL: url).task(id: created.id))
            #expect(reloaded.providerID == "codex")
            #expect(reloaded.modelID == "gpt-6.2-astra")
            #expect(reloaded.effortID == "high")

            let updated = try store.update(id: created.id) { $0.title = "Renamed" }
            #expect(updated.providerID == "codex")
            #expect(updated.modelID == "gpt-6.2-astra")
            #expect(updated.effortID == "high")

            let reply = store.reply(for: updated)
            #expect(reply["providerID"] as? String == "codex" && reply["modelID"] as? String == "gpt-6.2-astra")

            let providers: [AgentOrchestratorProviderInfo] = [
                .init(
                    id: "codex", label: "Codex", isReady: true,
                    models: [
                        .init(
                            id: "gpt-6.2-astra", label: "GPT-6.2 Astra", isDefault: true, defaultEffort: "medium",
                            efforts: [.init(id: "low", label: "Low"), .init(id: "high", label: "High")])
                    ]),
                .init(
                    id: "claude", label: "Claude Code", isReady: false,
                    models: [.init(id: "sonnet", label: "Sonnet", isDefault: true, defaultEffort: nil, efforts: [])]),
            ]
            let resolved = try OhmScheduledTask.resolveModel(
                provider: "codex", model: "gpt-6.2-astra", effort: "high", in: providers)
            #expect(resolved == .init(providerID: "codex", modelID: "gpt-6.2-astra", effortID: "high"))

            let cleared = try OhmScheduledTask.resolveModel(
                provider: nil, model: "default", effort: nil, existing: updated, in: providers)
            #expect(cleared == .init(providerID: nil, modelID: nil, effortID: nil))

            #expect(throws: OhmScheduledTaskError.self) {
                _ = try OhmScheduledTask.resolveModel(provider: "unknown", model: nil, effort: nil, in: providers)
            }
            #expect(throws: OhmScheduledTaskError.self) {
                _ = try OhmScheduledTask.resolveModel(provider: "claude", model: "sonnet", effort: nil, in: providers)
            }
            #expect(throws: OhmScheduledTaskError.self) {
                _ = try OhmScheduledTask.resolveModel(
                    provider: "codex", model: "gpt-6.2-astra", effort: "extreme", in: providers)
            }
        }
    }

    @Test("Decodes legacy tasks with notifyOnlyIfActionNeeded false and round-trips through store and MCP")
    func notifyOnlyIfActionNeededPersistenceAndMCP() async throws {
        let legacyJSON = """
            {"id":"\(UUID().uuidString)","title":"Legacy","prompt":"Check",\
            "schedule":{"interval":{"everySeconds":3600}},"enabled":true,"freshSession":true}
            """
        let legacy = try JSONDecoder().decode(OhmScheduledTask.self, from: Data(legacyJSON.utf8))
        #expect(!legacy.notifyOnlyIfActionNeeded)

        #expect(OhmScheduledTask.isQuietNoActionReply("NO_ACTION"))
        #expect(OhmScheduledTask.isQuietNoActionReply("  NO_ACTION\n"))
        #expect(!OhmScheduledTask.isQuietNoActionReply("no_action"))
        #expect(!OhmScheduledTask.isQuietNoActionReply("NO_ACTION - nothing to report"))
        #expect(!OhmScheduledTask.isQuietNoActionReply("Action needed"))

        try await withStore { store, url in
            let created = try store.create(
                OhmScheduledTask(
                    title: "Hourly check", prompt: "Check inbox", schedule: .interval(everySeconds: 3_600),
                    notifyOnlyIfActionNeeded: true))
            let reloaded = try #require(OhmScheduledTaskStore(storeURL: url).task(id: created.id))
            #expect(reloaded.notifyOnlyIfActionNeeded)
            #expect(store.reply(for: reloaded)["notifyOnlyIfActionNeeded"] as? Bool == true)

            let updated = try store.update(id: created.id) { $0.title = "Hourly quiet check" }
            #expect(updated.notifyOnlyIfActionNeeded)

            let thread = UUID()
            let dispatcher = AgentToolDispatcher(
                artifactsDirectory: url.deletingLastPathComponent(), scheduledTaskStore: store)
            await dispatcher.setReactiveWatcherProviders(threadID: thread, pullRequestWatcher: nil)
            let createCall = AgentToolCall(
                name: "schedule_task",
                argumentsJSON: OhmJSON.string([
                    "action": "create", "title": "MCP quiet", "prompt": "Check CI",
                    "scheduleType": "interval", "everySeconds": 3_600, "notifyOnlyIfActionNeeded": true,
                ]))
            let mcpCreated = await dispatcher.dispatch(
                createCall, context: AgentPolicyContext(trustDialMode: .handsFree))
            #expect(!mcpCreated.isError)
            let mcpIDString = try #require(OhmJSON.parseObject(mcpCreated.contentJSON)?["id"] as? String)
            let mcpID = try #require(UUID(uuidString: mcpIDString))
            #expect(store.task(id: mcpID, ownerThreadID: thread)?.notifyOnlyIfActionNeeded == true)

            let updateCall = AgentToolCall(
                name: "schedule_task",
                argumentsJSON: OhmJSON.string([
                    "action": "update", "id": mcpID.uuidString, "notifyOnlyIfActionNeeded": false,
                ]))
            let mcpUpdated = await dispatcher.dispatch(
                updateCall, context: AgentPolicyContext(trustDialMode: .handsFree))
            #expect(!mcpUpdated.isError)
            #expect(store.task(id: mcpID, ownerThreadID: thread)?.notifyOnlyIfActionNeeded == false)
        }
    }
}
