import Foundation
import Synchronization
import Testing

@testable import OhmAgentRuntime

@Suite("OhmScheduledTaskStore")
struct OhmScheduledTaskStoreTests {
    private func makeTempStoreURL() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-schedule-tests-\(UUID().uuidString)", isDirectory: true)
        return dir.appendingPathComponent("Ask/schedules.json")
    }

    @Test("Does not create files or arm timer when empty")
    func zeroIdleWhenEmpty() throws {
        let url = makeTempStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent().deletingLastPathComponent()) }

        let store = OhmScheduledTaskStore(storeURL: url)
        store.loadIfNeeded()

        #expect(store.list().isEmpty)
        #expect(!store.hasArmedTimer)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
    }

    @Test("Persists atomically with 0600 permissions and removes file when last task is deleted")
    func persistencePermissionsAndCleanup() throws {
        let url = makeTempStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent().deletingLastPathComponent()) }

        let store = OhmScheduledTaskStore(storeURL: url)
        let created = try store.create(
            title: "Daily brief",
            prompt: "Summarize tabs",
            schedule: .interval(everySeconds: 3_600),
            enabled: true,
            gateScript: "true"
        )

        #expect(FileManager.default.fileExists(atPath: url.path))
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let posix = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(posix == 0o600)
        #expect(store.hasArmedTimer)

        // Reload in a fresh store instance.
        let reloaded = OhmScheduledTaskStore(storeURL: url)
        let tasks = reloaded.list()
        #expect(tasks.count == 1)
        #expect(tasks[0].id == created.id)
        #expect(tasks[0].title == "Daily brief")
        #expect(tasks[0].gateScript == "true")

        try store.delete(id: created.id)
        #expect(store.list().isEmpty)
        #expect(!store.hasArmedTimer)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test("Pause disarms timer and resume re-arms for future date")
    func pauseAndResume() throws {
        let url = makeTempStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent().deletingLastPathComponent()) }

        let store = OhmScheduledTaskStore(storeURL: url)
        let task = try store.create(
            title: "Check PRs",
            prompt: "List open PRs",
            schedule: .interval(everySeconds: 600)
        )
        #expect(store.hasArmedTimer)

        let paused = try store.pause(id: task.id)
        #expect(!paused.enabled)
        #expect(paused.nextRunAt == nil)
        #expect(!store.hasArmedTimer)

        let resumed = try store.resume(id: task.id)
        #expect(resumed.enabled)
        #expect(resumed.nextRunAt != nil)
        #expect(store.hasArmedTimer)
    }

    @Test("Fixed-time calculation respects timezone and DST transitions")
    func fixedTimeDSTSafeCalculation() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))

        // Spring forward in 2026: Sunday March 8 at 02:00 -> 03:00 EDT.
        let beforeSpring = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 1, minute: 30))
        )
        let gapSchedule = OhmTaskSchedule.fixedTime(hour: 2, minute: 30, weekdays: [1])
        let nextAfterGap = try #require(gapSchedule.nextFireDate(after: beforeSpring, calendar: calendar))
        #expect(nextAfterGap > beforeSpring)
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: nextAfterGap)
        #expect(components.year == 2026)
        #expect(components.month == 3)
        #expect(components.day == 8)
        #expect(components.hour == 3)
        #expect(components.minute == 30)

        // Weekday filtering: Monday = 2. Starting Tuesday -> next Monday.
        let tuesday = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 10, minute: 0))
        )
        let mondaySchedule = OhmTaskSchedule.fixedTime(hour: 9, minute: 0, weekdays: [2])
        let nextMonday = try #require(mondaySchedule.nextFireDate(after: tuesday, calendar: calendar))
        #expect(calendar.component(.weekday, from: nextMonday) == 2)
        #expect(calendar.component(.day, from: nextMonday) == 16)
    }

    @Test("Legacy gateScript never executes a shell command, while injected gateRunner still skips")
    func gateScriptNeverRunsShell() async throws {
        let url = makeTempStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent().deletingLastPathComponent()) }

        let sentinel = url.deletingLastPathComponent().appendingPathComponent("pwned")
        let dispatchCount = Mutex<Int>(0)
        let defaultStore = OhmScheduledTaskStore(
            storeURL: url,
            dispatchHandler: { _ in dispatchCount.withLock { $0 += 1 } }
        )
        let legacyTask = try defaultStore.create(
            title: "Legacy",
            prompt: "Should run without shell",
            schedule: .interval(everySeconds: 3_600),
            gateScript: "touch '\(sentinel.path)' && exit 1"
        )
        let legacyStatus = try await defaultStore.runNow(id: legacyTask.id)
        #expect(legacyStatus == .succeeded)
        #expect(!FileManager.default.fileExists(atPath: sentinel.path))
        #expect(dispatchCount.withLock { $0 } == 1)

        let injectedStore = OhmScheduledTaskStore(
            storeURL: url,
            gateRunner: { script, _ in !script.contains("skip") },
            dispatchHandler: { _ in dispatchCount.withLock { $0 += 1 } }
        )
        let skippedTask = try injectedStore.create(
            title: "Guarded",
            prompt: "Should skip",
            schedule: .interval(everySeconds: 3_600),
            gateScript: "skip"
        )
        let skippedStatus = try await injectedStore.runNow(id: skippedTask.id)
        #expect(skippedStatus == .skippedByGate)
        #expect(dispatchCount.withLock { $0 } == 1)
    }

    @Test("Ownership metadata isolates tasks across threads and Spaces")
    func ownershipBoundaries() async throws {
        let url = makeTempStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent().deletingLastPathComponent()) }

        let threadA = UUID()
        let threadB = UUID()
        let spaceA = UUID()
        let spaceB = UUID()
        let store = OhmScheduledTaskStore(storeURL: url)
        let task = try store.create(
            title: "Scoped", prompt: "Work", schedule: .interval(everySeconds: 3_600),
            boundThreadID: threadA, ownerThreadID: threadA, ownerSpaceID: spaceA)

        #expect(store.list(ownerThreadID: threadA, ownerSpaceID: spaceA).count == 1)
        #expect(store.list(ownerThreadID: threadB, ownerSpaceID: spaceA).isEmpty)
        #expect(store.list(ownerThreadID: threadA, ownerSpaceID: spaceB).isEmpty)
        #expect(throws: OhmScheduledTaskError.unauthorized(task.id)) {
            try store.update(id: task.id, ownerThreadID: threadB, ownerSpaceID: spaceA) { $0.title = "Hijack" }
        }
        #expect(throws: OhmScheduledTaskError.unauthorized(task.id)) {
            try store.delete(id: task.id, ownerThreadID: threadA, ownerSpaceID: spaceB)
        }
        await #expect(throws: OhmScheduledTaskError.unauthorized(task.id)) {
            try await store.runNow(id: task.id, ownerThreadID: threadB, ownerSpaceID: spaceB)
        }
    }

    @Test("Failed delivery does not consume a once task as succeeded")
    func failedDeliveryPreservesOnceTask() async throws {
        let url = makeTempStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent().deletingLastPathComponent()) }

        let store = OhmScheduledTaskStore(storeURL: url, delivering: { _ in false })
        let created = try store.create(
            title: "Deliver fail",
            prompt: "Must not drop",
            schedule: .once(runAt: Date().addingTimeInterval(3_600))
        )
        let status = try await store.runNow(id: created.id)
        #expect(status == .failed)
        let after = try #require(store.task(id: created.id))
        #expect(after.lastStatus == .failed)
        #expect(after.enabled)
    }

    @Test("Once schedule fires once, disables itself, and disarms timer")
    func onceScheduleDisablesAfterFiring() async throws {
        let url = makeTempStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent().deletingLastPathComponent()) }

        let firedTitles = Mutex<[String]>([])
        let store = OhmScheduledTaskStore(
            storeURL: url,
            dispatchHandler: { task in firedTitles.withLock { $0.append(task.title) } }
        )
        let created = try store.create(
            title: "One-shot",
            prompt: "Remind me",
            schedule: .once(runAt: Date().addingTimeInterval(0.08))
        )
        #expect(store.hasArmedTimer)

        // Wait up to 2s for the coalesced timer to fire.
        var fired = false
        for _ in 0..<40 {
            if firedTitles.withLock({ !$0.isEmpty }) {
                fired = true
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(fired)
        #expect(firedTitles.withLock { $0 } == ["One-shot"])

        // Give post-fire persistence a brief moment to settle.
        for _ in 0..<20 {
            if store.task(id: created.id)?.enabled == false { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let after = try #require(store.task(id: created.id))
        #expect(!after.enabled)
        #expect(after.nextRunAt == nil)
        #expect(after.lastStatus == .succeeded)
        #expect(!store.hasArmedTimer)
    }

    @Test("Dispatch gate enforces disabled, once, and gateScript invariants")
    func dispatchGateInvariants() {
        var gate = ScheduledTaskDispatchGate()

        gate.evaluate(enabled: false, isOnce: false, hasGateScript: false, gatePassed: true)
        #expect(!gate.fires)
        #expect(!gate.dispatchesLLM)
        #expect(!gate.enabledAfter)

        gate.evaluate(enabled: true, isOnce: true, hasGateScript: false, gatePassed: true)
        #expect(gate.fires)
        #expect(gate.dispatchesLLM)
        #expect(!gate.enabledAfter)

        gate.evaluate(enabled: true, isOnce: false, hasGateScript: true, gatePassed: false)
        #expect(gate.fires)
        #expect(!gate.dispatchesLLM)
        #expect(gate.enabledAfter)
    }
}
