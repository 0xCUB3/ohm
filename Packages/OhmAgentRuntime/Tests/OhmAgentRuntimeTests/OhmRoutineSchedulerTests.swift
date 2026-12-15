import Foundation
import Testing
import OhmCore
@testable import OhmAgentRuntime

/// Thread-safe mutable box for injected clocks, counters, and recorded calls.
private final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func get() -> T { lock.withLock { value } }
    func set(_ newValue: T) { lock.withLock { value = newValue } }
    func mutate(_ body: (inout T) -> Void) { lock.withLock { body(&value) } }
}

private struct TransientError: LocalizedError {
    var errorDescription: String? { "Registration page timed out" }
}

@MainActor
@Suite("OhmRoutineScheduler")
struct OhmRoutineSchedulerTests {
    private static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        return c
    }()

    private static func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: s))!
    }

    private struct Harness {
        let scheduler: OhmRoutineScheduler
        let now: Box<Date>
        let calls: Box<[OhmRoutine]>
        let sleeps: Box<[Duration]>
        let alerts: Box<[OhmRoutineAlert]>
        let tools: Box<Set<String>>
        let url: URL
    }

    /// `failures` = number of leading executor calls that throw.
    private static func harness(
        start: Date,
        failures: Int = 0,
        tools: Set<String> = ["web_fetch", "browser_click"],
        url: URL = FileManager.default.temporaryDirectory.appending(path: "ohm-routines-\(UUID().uuidString)/routines.json")
    ) -> Harness {
        let now = Box(start)
        let calls = Box<[OhmRoutine]>([])
        let sleeps = Box<[Duration]>([])
        let alerts = Box<[OhmRoutineAlert]>([])
        let toolBox = Box(tools)
        let scheduler = OhmRoutineScheduler(
            storeURL: url,
            clock: { now.get() },
            sleep: { d in sleeps.mutate { $0.append(d) } },
            calendar: calendar,
            unattendedTools: { toolBox.get() },
            executor: { routine in
                var count = 0
                calls.mutate { $0.append(routine); count = $0.count }
                if count <= failures { throw TransientError() }
                return OhmRoutineRunResult(summary: "Done #\(count)")
            },
            onAlert: { alert in alerts.mutate { $0.append(alert) } }
        )
        return Harness(scheduler: scheduler, now: now, calls: calls, sleeps: sleeps, alerts: alerts, tools: toolBox, url: url)
    }

    @Test("Exact-time one-shot fires at fireAt, retries transient failures with short backoff, then finishes")
    func oneShotFiresAndRetries() async throws {
        let start = Self.date(2026, 12, 15, 7, 59, 30)
        let fireAt = Self.date(2026, 12, 15, 8, 0)
        let h = Self.harness(start: start, failures: 2)
        let added = try h.scheduler.add(OhmRoutine(
            title: "PE registration", prompt: "Register for PE section 3", spaceID: UUID(),
            schedule: .once(fireAt: fireAt), maxRetries: 3, retryBackoffSeconds: 0.5
        ))
        #expect(added.nextFireAt == fireAt)

        await h.scheduler.runDue()
        #expect(h.calls.get().isEmpty, "Must not fire before 8:00:00")

        h.now.set(fireAt)
        await h.scheduler.runDue()
        #expect(h.calls.get().count == 3)
        #expect(h.sleeps.get() == [.milliseconds(500), .milliseconds(1000)])

        let done = try #require(h.scheduler.routine(id: added.id))
        #expect(done.lastStatus == .succeeded)
        #expect(done.isEnabled == false && done.nextFireAt == nil)
        #expect(h.alerts.get().isEmpty)

        h.now.set(fireAt.addingTimeInterval(3600))
        await h.scheduler.runDue()
        #expect(h.calls.get().count == 3, "One-shot never fires twice")
    }

    @Test("Cron expressions compute the next fire date accurately")
    func cronNextFireDate() throws {
        let cal = Self.calendar
        let daily5pm = try #require(CronExpression("0 17 * * *"))
        #expect(daily5pm.nextDate(after: Self.date(2026, 12, 14, 16, 59), calendar: cal) == Self.date(2026, 12, 14, 17, 0))
        #expect(daily5pm.nextDate(after: Self.date(2026, 12, 14, 17, 0), calendar: cal) == Self.date(2026, 12, 15, 17, 0))

        // Friday 2026-12-18 17:50 → Monday 09:00.
        let workHours = try #require(CronExpression("*/15 9-17 * * MON-FRI"))
        #expect(workHours.nextDate(after: Self.date(2026, 12, 18, 17, 50), calendar: cal) == Self.date(2026, 12, 21, 9, 0))
        #expect(workHours.nextDate(after: Self.date(2026, 12, 21, 9, 7), calendar: cal) == Self.date(2026, 12, 21, 9, 15))

        // Day-of-month OR day-of-week when both are restricted; 7 means Sunday.
        let either = try #require(CronExpression("0 8 1 * 7"))
        #expect(either.nextDate(after: Self.date(2026, 12, 14, 12, 0), calendar: cal) == Self.date(2026, 12, 20, 8, 0))
        #expect(either.nextDate(after: Self.date(2026, 12, 27, 9, 0), calendar: cal) == Self.date(2027, 1, 1, 8, 0))

        // Leap day and year rollover.
        let leap = try #require(CronExpression("30 6 29 FEB *"))
        #expect(leap.nextDate(after: Self.date(2026, 12, 14, 0, 0), calendar: cal) == Self.date(2028, 2, 29, 6, 30))

        #expect(CronExpression("61 * * * *") == nil)
        #expect(CronExpression("* * *") == nil)
        #expect(CronExpression("*/0 * * * *") == nil)
        #expect(CronExpression("0 0 31 2 *")?.nextDate(after: Self.date(2026, 1, 1, 0, 0), calendar: cal) == nil)

        // Scheduler wiring: next fire stored on add and advanced after a run.
        let h = Self.harness(start: Self.date(2026, 12, 14, 12, 0))
        let r = try h.scheduler.add(OhmRoutine(title: "Digest", prompt: "Daily digest", spaceID: UUID(), schedule: .cron("0 17 * * *")))
        #expect(r.nextFireAt == Self.date(2026, 12, 14, 17, 0))
        #expect(throws: OhmRoutineSchedulerError.invalidCron("0 0 31 2 *")) {
            try h.scheduler.add(OhmRoutine(title: "Never", prompt: "x", spaceID: UUID(), schedule: .cron("0 0 31 2 *")))
        }
    }

    @Test("Routine keeps firing after its originating thread is archived or deleted")
    func survivesThreadArchive() async throws {
        let h = Self.harness(start: Self.date(2026, 12, 14, 16, 0))
        let threadID = UUID()
        let liveThreads = Box<Set<UUID>>([threadID])
        let r = try h.scheduler.add(OhmRoutine(
            title: "Refund check", prompt: "Check refund status", spaceID: UUID(), threadID: threadID,
            schedule: .cron("0 17 * * *")
        ))

        h.now.set(Self.date(2026, 12, 14, 17, 0))
        await h.scheduler.runDue()
        #expect(h.calls.get().count == 1)

        // The thread is archived and deleted; nothing in the scheduler depends on it.
        liveThreads.set([])
        h.now.set(Self.date(2026, 12, 15, 17, 0, 5))
        await h.scheduler.runDue()
        #expect(h.calls.get().count == 2)
        #expect(h.calls.get().last?.threadID == threadID, "Executor still learns the origin thread so it can re-home delivery")
        #expect(!liveThreads.get().contains(threadID))

        // A fresh scheduler from disk (relaunch) still has it enabled and scheduled.
        let reloaded = OhmRoutineScheduler(storeURL: h.url, clock: { h.now.get() }, calendar: Self.calendar,
                                           executor: { _ in OhmRoutineRunResult(summary: "") })
        try reloaded.load()
        let persisted = try #require(reloaded.routine(id: r.id))
        #expect(persisted.isEnabled)
        #expect(persisted.nextFireAt == Self.date(2026, 12, 16, 17, 0))
    }

    @Test("Loud alerts fire on terminal failure, circuit-breaker pause, and missing unattended tools")
    func loudAlerts() async throws {
        let h = Self.harness(start: Self.date(2026, 12, 14, 7, 0), failures: .max)
        let oneShot = try h.scheduler.add(OhmRoutine(
            title: "Class registration", prompt: "Register", spaceID: UUID(),
            schedule: .once(fireAt: Self.date(2026, 12, 14, 8, 0)), maxRetries: 2, retryBackoffSeconds: 1
        ))
        h.now.set(Self.date(2026, 12, 14, 8, 0))
        #expect(await h.scheduler.runNow(id: oneShot.id) == .failed)
        #expect(h.calls.get().count == 3)
        let failed = try #require(h.alerts.get().last)
        #expect(failed.kind == .failedAfterRetries(attempts: 3))
        #expect(failed.routineID == oneShot.id)
        #expect(failed.message.contains("Registration page timed out"))
        #expect(h.scheduler.routine(id: oneShot.id)?.isEnabled == false)

        // Recurring: third consecutive failure pauses the routine loudly.
        let hourly = try h.scheduler.add(OhmRoutine(title: "Watch", prompt: "Watch prices", spaceID: UUID(),
                                                    schedule: .hourly, maxRetries: 0))
        for _ in 0..<3 { await h.scheduler.runNow(id: hourly.id) }
        #expect(h.alerts.get().suffix(3).map(\.kind) == [
            .failedAfterRetries(attempts: 1), .failedAfterRetries(attempts: 1), .pausedAfterFailures,
        ])
        let paused = try #require(h.scheduler.routine(id: hourly.id))
        #expect(paused.isEnabled == false && paused.lastStatus == .pausedAfterFailures && paused.nextFireAt == nil)
        #expect(await h.scheduler.runNow(id: hourly.id) == nil, "Paused routines never execute")

        // Pre-flight: refused at creation, and paused with an alert if a tool disappears later.
        #expect(throws: OhmRoutineSchedulerError.toolsUnavailable(["gmail_send"])) {
            try h.scheduler.add(OhmRoutine(title: "Mail", prompt: "Email me", spaceID: UUID(), requiredTools: ["gmail_send"]))
        }
        let clicker = try h.scheduler.add(OhmRoutine(title: "Clicker", prompt: "Click submit", spaceID: UUID(),
                                                     schedule: .hourly, requiredTools: ["browser_click"]))
        h.tools.set(["web_fetch"])
        let before = h.calls.get().count
        #expect(await h.scheduler.runNow(id: clicker.id) == nil)
        #expect(h.calls.get().count == before)
        #expect(h.alerts.get().last?.kind == .toolsUnavailable(["browser_click"]))
        #expect(h.scheduler.routine(id: clicker.id)?.isEnabled == false)

        // Resume clears the breaker and schedules from now (no burst of missed runs).
        h.tools.set(["web_fetch", "browser_click"])
        h.scheduler.resume(id: hourly.id)
        let resumed = try #require(h.scheduler.routine(id: hourly.id))
        #expect(resumed.isEnabled && resumed.consecutiveFailures == 0 && resumed.lastStatus == .idle)
        #expect(resumed.nextFireAt.map { $0 > h.now.get() } == true)
    }

    @Test("Persistence round-trips to disk and tolerates routines saved before scheduler fields existed")
    func persistenceRoundTrip() throws {
        let h = Self.harness(start: Self.date(2026, 12, 14, 9, 0))
        let a = try h.scheduler.add(OhmRoutine(title: "Digest", prompt: "5 PM digest", spaceID: UUID(),
                                               schedule: .cron("0 17 * * *"), requiredTools: ["web_fetch"]))
        let b = try h.scheduler.add(OhmRoutine(title: "Follow up", prompt: "Check refund", spaceID: UUID(),
                                               schedule: .once(fireAt: Self.date(2026, 12, 19, 10, 0)),
                                               maxRetries: 4, retryBackoffSeconds: 0.25))
        h.scheduler.pause(id: a.id)
        let c = try h.scheduler.add(OhmRoutine(title: "Gone", prompt: "Delete me", spaceID: UUID()))
        h.scheduler.delete(id: c.id)

        let reloaded = OhmRoutineScheduler(storeURL: h.url, clock: { h.now.get() }, calendar: Self.calendar,
                                           executor: { _ in OhmRoutineRunResult(summary: "") })
        try reloaded.load()
        #expect(reloaded.routines == h.scheduler.routines)
        #expect(reloaded.routines.map(\.id) == [b.id, a.id])
        #expect(reloaded.routine(id: a.id)?.isEnabled == false)
        #expect(reloaded.routine(id: b.id)?.maxRetries == 4)
        #expect(reloaded.list().first?.id == b.id)

        // Legacy JSON (no requiredTools/maxRetries/nextFireAt) decodes with defaults.
        var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode([a])) as! [[String: Any]]
        for key in ["requiredTools", "maxRetries", "retryBackoffSeconds", "nextFireAt"] { legacy[0].removeValue(forKey: key) }
        let decoded = try JSONDecoder().decode([OhmRoutine].self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(decoded.first?.requiredTools == [] && decoded.first?.maxRetries == 2)

        // Corrupt file: moved aside, alerted, rethrown — never silently overwritten.
        try Data("not json".utf8).write(to: h.url)
        let alerts = Box<[OhmRoutineAlert]>([])
        let broken = OhmRoutineScheduler(storeURL: h.url, executor: { _ in OhmRoutineRunResult(summary: "") },
                                         onAlert: { a in alerts.mutate { $0.append(a) } })
        #expect(throws: (any Error).self) { try broken.load() }
        #expect(alerts.get().first?.kind == .persistenceFailed)
        #expect(FileManager.default.fileExists(atPath: h.url.appendingPathExtension("corrupt").path))
        try? FileManager.default.removeItem(at: h.url.deletingLastPathComponent())
    }

    @Test("start() fires a one-shot on time with the real clock and stop() halts the loop")
    func liveLoopFiresOnTime() async throws {
        let fired = AsyncStream<Date>.makeStream()
        let scheduler = OhmRoutineScheduler(
            storeURL: FileManager.default.temporaryDirectory.appending(path: "ohm-routines-\(UUID().uuidString).json"),
            executor: { _ in
                fired.continuation.yield(Date())
                return OhmRoutineRunResult(summary: "ok")
            }
        )
        scheduler.start()
        // Added after start: the State-0 nap must be woken by the mutation.
        let fireAt = Date().addingTimeInterval(0.2)
        try scheduler.add(OhmRoutine(title: "Soon", prompt: "Fire soon", spaceID: UUID(), schedule: .once(fireAt: fireAt)))

        let timeout = Task { try await Task.sleep(for: .seconds(5)); fired.continuation.finish() }
        var iterator = fired.stream.makeAsyncIterator()
        let firedAt = try #require(await iterator.next())
        timeout.cancel()
        #expect(firedAt >= fireAt)
        #expect(firedAt.timeIntervalSince(fireAt) < 1.0)
        scheduler.stop()
        #expect(scheduler.isStarted == false)
    }
}
