import Foundation

@testable import Ohm

/// Background jobs that a test starts by hand, and what the store ended of them.
@MainActor
final class TestPendingWork {
    // MARK: - Variables

    var jobs: [UUID: [AskPendingBackgroundTask]] = [:]
    private(set) var cancelledIDs: [String] = []

    // MARK: - Initializers

    init(in store: AskSessionStore) {
        store.registerPendingWorkProvider(
            AskSessionStore.PendingWorkProvider(
                id: "test-jobs",
                tasks: { self.jobs[$0] ?? [] },
                cancelTask: { self.cancel($0) { [taskID = $1] in $0.id == taskID } },
                cancelAll: { _ = self.cancel($0) { _ in true } }))
    }

    // MARK: - Actions

    private func cancel(_ threadID: UUID, where matches: (AskPendingBackgroundTask) -> Bool) -> Bool {
        let ended = (jobs[threadID] ?? []).filter(matches).map(\.id)
        jobs[threadID]?.removeAll(where: matches)
        cancelledIDs += ended
        return !ended.isEmpty
    }
}
