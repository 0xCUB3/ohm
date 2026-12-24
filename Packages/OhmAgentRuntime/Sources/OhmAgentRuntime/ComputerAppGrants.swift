import Foundation
import OhmCore
import Synchronization

/// What the person answered about each app: always and never, kept until they change it, and for one chat, kept as
/// long as Ohm runs.
public final class ComputerAppGrants: Sendable {
    // MARK: - Types

    public enum Answer: String, Sendable, Codable {
        case always, never
    }

    public enum Decision: Sendable, Equatable {
        case allow, ask, refuse
    }

    /// An app and what was answered about it.
    public struct Entry: Sendable, Codable, Identifiable {
        public let app: ComputerApp
        public let answer: Answer
        public var id: String { app.bundleID }

        public init(app: ComputerApp, answer: Answer) {
            self.app = app
            self.answer = answer
        }
    }

    private struct ChatApp: Hashable {
        let chatID: UUID
        let bundleID: String
    }

    // MARK: - Static Variables

    public static let saved = ComputerAppGrants(suiteName: nil)

    public static let key = "ohm.ask.computerApps"

    // MARK: - Variables

    private let suiteName: String?
    private let chats = Mutex<Set<ChatApp>>([])

    private var defaults: UserDefaults { suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    /// Every kept answer, by app name.
    public var entries: [Entry] {
        let kept = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
        return kept.sorted { $0.app.name.localizedStandardCompare($1.app.name) == .orderedAscending }
    }

    // MARK: - Initializers

    public init(suiteName: String?) { self.suiteName = suiteName }

    // MARK: - Actions

    /// Whether what `question` asks may go on, waits for the person or is refused.
    public func decision(for question: ComputerQuestion, hasFullAccess: Bool) -> Decision {
        let id = question.app.bundleID.lowercased()
        let answer = entries.first { $0.id.lowercased() == id }?.answer
        var gate = ComputerAppGate()
        gate.propose(
            isNever: answer == .never, isAlways: answer == .always,
            isAllowedInChat: chats.withLock { $0.contains(ChatApp(chatID: question.chatID, bundleID: id)) },
            hasFullAccess: hasFullAccess, needsPermission: question.subject != .use)
        return gate.allows ? .allow : gate.asks ? .ask : .refuse
    }

    /// Keeps the person's yes to `question` for its chat.
    public func allowInChat(_ question: ComputerQuestion) {
        _ = chats.withLock {
            $0.insert(ChatApp(chatID: question.chatID, bundleID: question.app.bundleID.lowercased()))
        }
    }

    // MARK: - Mutators

    /// Keeps `answer` for `app`, or forgets the one it had.
    public func set(_ answer: Answer?, for app: ComputerApp) {
        let id = app.bundleID.lowercased()
        let others = entries.filter { $0.id.lowercased() != id }
        let kept = others + (answer.map { [Entry(app: app, answer: $0)] } ?? [])
        defaults.set(try? JSONEncoder().encode(kept), forKey: Self.key)
        if answer == .never { chats.withLock { $0 = $0.filter { $0.bundleID != id } } }
    }
}
