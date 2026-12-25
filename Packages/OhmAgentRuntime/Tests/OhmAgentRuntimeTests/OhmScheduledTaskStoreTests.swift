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
                title: "Daily brief", prompt: "Summarize tabs", schedule: .interval(everySeconds: 3_600),
                enabled: true)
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
                title: "Check PRs", prompt: "List open PRs", schedule: .interval(everySeconds: 600))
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
                try store.create(title: "Too fast", prompt: "ping", schedule: .interval(everySeconds: 1))
            }
            let ok = try store.create(title: "Minute", prompt: "ping", schedule: .interval(everySeconds: 60))
            #expect(ok.schedule == .interval(everySeconds: 60))
        }
    }

    @Test("Ownership metadata isolates tasks across threads and Spaces")
    func ownershipBoundaries() async throws {
        try await withStore { store, _ in
            let (threadA, threadB, spaceA, spaceB) = (UUID(), UUID(), UUID(), UUID())
            let task = try store.create(
                title: "Scoped", prompt: "Work", schedule: .interval(everySeconds: 3_600),
                boundThreadID: threadA, ownerThreadID: threadA, ownerSpaceID: spaceA)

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
                title: "Unowned", prompt: "Legacy", schedule: .interval(everySeconds: 3_600))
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
                    title: "Manual fail", prompt: "Must not drop",
                    schedule: .once(runAt: Date().addingTimeInterval(3_600)))
                #expect(try await store.runNow(id: manual.id) == .failed)
                let afterManual = try #require(store.task(id: manual.id))
                #expect(afterManual.lastStatus == .failed && afterManual.enabled && afterManual.lastError != nil)

                let timed = try store.create(
                    title: "Timer fail", prompt: "Surface error",
                    schedule: .once(runAt: Date().addingTimeInterval(0.05)))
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
                    title: "One-shot", prompt: "Remind me", schedule: .once(runAt: Date().addingTimeInterval(0.08)))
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
