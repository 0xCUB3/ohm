import Foundation
import OhmCore

/// What the steps of every chat ran and changed, each in a file of its own. The chats are saved whole every time, and
/// are small only without it; it is read when the person opens a step.
actor AskStepWorkArchive {
    // MARK: - Variables

    private let folder: URL

    // MARK: - Initializers

    init(folder: URL) {
        self.folder = folder
    }

    // MARK: - Actions

    func read(_ id: UUID) -> AgentStepWork? { file(id).read() }

    func write(_ work: AgentStepWork, as id: UUID) { file(id).write(work) }

    func remove(_ ids: Set<UUID>) {
        for id in ids { try? FileManager.default.removeItem(at: file(id).url) }
    }

    private func file(_ id: UUID) -> OhmLocalArchive<AgentStepWork> {
        OhmLocalArchive(url: folder.appending(path: "\(id.uuidString).json"))
    }
}
