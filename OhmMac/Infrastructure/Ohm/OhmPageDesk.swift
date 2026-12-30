import Foundation
import OhmAgentRuntime

/// Takes what a page asks while an agent works in it, such as a dialog or a file, so none of it comes up in front of the
/// person. A page they use themselves asks them as always.
@MainActor
final class OhmPageDesk {
    // MARK: - Types

    typealias Reply = @MainActor @Sendable (Bool, String?) -> Void

    /// What the page and the agent have for each other now.
    private enum Waiting {
        case nothing
        /// The files the agent has for the chooser its next press opens.
        case files([URL])
        case dialog(ScriptDialogQuestion, Reply)
    }

    // MARK: - Static Variables

    /// How long what a page asks still answers the agent's last action.
    private static let echo: Duration = .seconds(1)

    static let fileHint = "The page asks for a file. Use the upload action on the same ref, with `paths`."

    // MARK: - Variables

    private var waiting = Waiting.nothing
    /// What the page said or wanted since the agent last heard.
    private var notes: [String] = []
    private var activeActions: Set<UUID> = []
    private var activeTasks: [UUID: () -> Void] = [:]
    private var isClosed = false
    private var lastAction: ContinuousClock.Instant?
    /// The actions under way, each until it ends or a dialog holds it up.
    private var waits: [UUID: CheckedContinuation<Void, Never>] = [:]
    /// Waiters for the chooser to take the agent's files.
    private var fileWaits: [UUID: @MainActor () -> Void] = [:]
    /// Whether no window shows the page.
    private let isUnseen: () -> Bool

    /// The question the page waits on an answer to, which holds up everything else in it.
    var question: ScriptDialogQuestion? { if case .dialog(let question, _) = waiting { question } else { nil } }
    /// Whether the chooser took the agent's files.
    var hasFiles: Bool { if case .files = waiting { true } else { false } }

    private var isAgents: Bool {
        isUnseen() || !activeActions.isEmpty || lastAction.map { $0 + Self.echo > .now } == true
    }

    // MARK: - Initializers

    init(isUnseen: @escaping () -> Bool) { self.isUnseen = isUnseen }

    // MARK: - Actions - The agent

    /// Runs `work`, whose dialogs are the agent's. Nil when the page opened one, which `work` goes on behind,
    /// or when the desk closes while the action is running.
    func whileActing<Value: Sendable>(_ work: @escaping @MainActor () async throws -> Value) async throws -> Value? {
        guard !isClosed else { return nil }
        let id = UUID()
        activeActions.insert(id)
        let task = Task { @MainActor in
            defer {
                activeActions.remove(id)
                activeTasks.removeValue(forKey: id)
                lastAction = .now
                waits.removeValue(forKey: id)?.resume()
            }
            return try await work()
        }
        activeTasks[id] = { task.cancel() }
        try await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if task.isCancelled || !activeActions.contains(id) {
                    continuation.resume()
                } else {
                    waits[id] = continuation
                }
            }
        } onCancel: {
            task.cancel()
            Task { @MainActor [weak self] in
                self?.activeActions.remove(id)
                self?.activeTasks.removeValue(forKey: id)
                self?.waits.removeValue(forKey: id)?.resume()
            }
        }
        try Task.checkCancellation()
        guard !isClosed, question == nil else { return nil }
        return try await task.value
    }

    func note(_ text: String) { notes.append(text) }

    func give(_ files: [URL]) { waiting = .files(files) }

    func takeBackFiles() {
        guard hasFiles else { return }
        waiting = .nothing
        resumeFileWaits()
    }

    /// Waits until the page's file chooser takes the given files, `timeout` elapses, or the task is cancelled.
    func waitForFilesTaken(timeout: Duration) async {
        guard hasFiles else { return }
        let id = UUID()
        defer { fileWaits.removeValue(forKey: id) }
        _ = await timeout.awaitAnswer { (finish: @escaping @MainActor (Bool?) -> Void) in
            guard hasFiles else { return finish(true) }
            fileWaits[id] = { finish(true) }
        }
    }

    private func resumeFileWaits() {
        guard !fileWaits.isEmpty else { return }
        let waiting = fileWaits
        fileWaits = [:]
        for finish in waiting.values { finish() }
    }

    /// Answers the page's dialog. False when it shows none.
    func answer(_ accepts: Bool, text: String?) -> Bool {
        guard case .dialog(_, let reply) = waiting else { return false }
        waiting = .nothing
        lastAction = .now
        reply(accepts, text)
        return true
    }

    /// What the page said since the last time and what it asks now, for the action's result.
    var report: String {
        defer { notes = [] }
        return (notes + [question?.agentPrompt].compactMap { $0 }).joined(separator: " ")
    }

    /// The agent did something here of its own, such as leaving the page.
    func touch() { lastAction = .now }

    /// The agent leaves, so nothing of the page's waits for it and any running action is cancelled.
    func close() {
        isClosed = true
        _ = answer(false, text: nil)
        waiting = .nothing
        resumeFileWaits()
        let tasks = activeTasks
        activeTasks = [:]
        for cancel in tasks.values { cancel() }
        let pendingWaits = waits
        waits = [:]
        for wait in pendingWaits.values { wait.resume() }
    }

    // MARK: - Actions - The page

    /// Takes the page's dialog, or leaves it to the person.
    func takes(_ asked: ScriptDialogQuestion, reply: @escaping Reply) -> Bool {
        guard isAgents else { return false }
        switch asked.kind {
        case .alert:
            notes.append("The page said: “\(asked.message)”.")
            reply(true, nil)
        case .beforeUnload:
            reply(true, nil)
        case .confirm, .prompt:
            waiting = .dialog(asked, reply)
            for wait in waits.values { wait.resume() }
            waits = [:]
        }
        return true
    }

    /// The files for a chooser the page opened, none when the agent has none, or nil when the person opened it.
    func files() -> [URL]? {
        guard isAgents else { return nil }
        guard case .files(let files) = waiting else {
            notes.append(Self.fileHint)
            return []
        }
        waiting = .nothing
        resumeFileWaits()
        return files
    }
}

extension ScriptDialogQuestion {
    /// The dialog as the agent reads it, with how to answer.
    var agentPrompt: String {
        let typed =
            kind == .prompt ? ", with `text` to type\(defaultText.isEmpty ? "" : " instead of “\(defaultText)”")" : ""
        return "The page asks: “\(message)”. Answer with the action accept or dismiss\(typed)."
    }
}
