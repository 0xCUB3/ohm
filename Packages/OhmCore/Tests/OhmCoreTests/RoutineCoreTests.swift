import Foundation
import Testing
@testable import OhmCore

@Suite("Living Routines Core")
struct RoutineCoreTests {
    @Test("RoutinePromptParser detects natural-language schedules and ignores normal questions")
    func parserDetectsSchedules() {
        let morning = RoutinePromptParser.detect(in: "Every morning at 8:30am summarize top AI threads on HN")
        #expect(morning?.schedule == .daily(hour: 8, minute: 30))
        #expect(morning?.prompt == "summarize top AI threads on HN")

        let weekday = RoutinePromptParser.detect(in: "Every weekday at 9am check open PR reviews")
        #expect(weekday?.schedule == .weekdays(hour: 9, minute: 0))

        let change = RoutinePromptParser.detect(in: "Whenever this page changes under $450 alert me")
        #expect(change?.schedule.requiresChangeGate == true)
        #expect(change?.schedule.changeCondition == "under $450")

        let slash = RoutinePromptParser.detect(in: "/routine check stripe status")
        #expect(slash?.prompt == "check stripe status")

        #expect(RoutinePromptParser.detect(in: "What is the retry limit on this page?") == nil)
    }

    @Test("RoutineSchedule computes next fire date and returns nil for manual/on-open")
    func scheduleNextFireDate() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(RoutineSchedule.manual.nextFireDate(after: now, lastRunAt: nil) == nil)
        #expect(RoutineSchedule.onBrowserOpen.nextFireDate(after: now, lastRunAt: nil) == nil)
        let hourly = RoutineSchedule.hourly.nextFireDate(after: now, lastRunAt: nil)
        #expect(hourly != nil && hourly! > now)
        let daily = RoutineSchedule.daily(hour: 8, minute: 0).nextFireDate(after: now, lastRunAt: nil)
        #expect(daily != nil && daily! > now)
    }

    @Test("BrowserStore enforces Private Space isolation, 3-failure auto-pause, Command Bar search, and SQLite persistence")
    @MainActor
    func storeRoutinesLifecycleAndPersistence() throws {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-routines-test-\(UUID().uuidString).sqlite").path
        defer {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: path + suffix)
            }
        }

        let store = BrowserStore.sample(storage: try OhmStorage(path: path))
        let regularSpaceID = store.activeSpaceID
        let privateSpace = store.ensurePrivateSpace()

        // Private Space routine is structurally refused.
        let blocked = OhmRoutine(title: "Secret", prompt: "Check vault", spaceID: privateSpace.id)
        #expect(store.upsertRoutine(blocked) == nil)
        #expect(store.routines.isEmpty)

        // Regular Space routine succeeds and ranks in ⌘L Command Bar.
        let morning = OhmRoutine(
            title: "Morning Brief",
            prompt: "Summarize overnight releases",
            spaceID: regularSpaceID,
            targetURLs: ["https://news.ycombinator.com", "file:///etc/passwd"],
            schedule: .daily(hour: 8, minute: 0)
        )
        #expect(morning.targetURLs == ["https://news.ycombinator.com"])
        let saved = store.upsertRoutine(morning)
        #expect(saved != nil)

        let results = store.rankCommandBar(query: "Morning Brief")
        #expect(results.contains(where: { $0.id == "routine-\(morning.id.uuidString)" }))

        // 3 consecutive failures trigger auto-pause circuit breaker.
        store.recordRoutineOutcome(id: morning.id, status: .failed, summary: "Timeout 1", changed: false, durationMs: 500)
        #expect(store.routines.first?.isEnabled == true)
        store.recordRoutineOutcome(id: morning.id, status: .failed, summary: "Timeout 2", changed: false, durationMs: 500)
        #expect(store.routines.first?.isEnabled == true)
        store.recordRoutineOutcome(id: morning.id, status: .failed, summary: "Timeout 3", changed: false, durationMs: 500)
        #expect(store.routines.first?.isEnabled == false)
        #expect(store.routines.first?.lastStatus == .pausedAfterFailures)

        // Re-enabling clears failure counter.
        store.toggleRoutine(id: morning.id, enabled: true)
        #expect(store.routines.first?.consecutiveFailures == 0)
        #expect(store.routines.first?.isEnabled == true)

        // Round-trips cleanly through SQLite snapshot.
        try store.saveState()
        let restored = BrowserStore.sample(storage: try OhmStorage(path: path))
        #expect(try restored.loadState())
        #expect(restored.routines.count == 1)
        #expect(restored.routines.first?.title == "Morning Brief")
    }
}
