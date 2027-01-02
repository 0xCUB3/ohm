import Foundation
import OhmCore

/// A folder chats already work in that a message seems to be about. Nothing goes there until the person takes it.
struct AskFolderSuggestion: Equatable {
    // MARK: - Types

    /// What tells of a folder: the message, the page beside it and what of that page goes along.
    fileprivate struct Evidence {
        let draft: String
        let links: [URL]
        /// What the page says. It can only point to a folder there is.
        let passages: [String]
    }

    fileprivate struct Candidate {
        let folder: AskFolder
        let name: String
        let webRepository: ChatRepository?
        /// The same for every checkout of one repository.
        let repository: String
        /// The lowest goes first among checkouts of one repository.
        let rank: (isElsewhere: Int, load: Double, age: Int)
    }

    /// Why a folder is suggested.
    struct Reason: Equatable, Sendable {
        // MARK: - Static Variables

        static let repository = Reason(label: String(localized: "Matches this repository")) { candidates, evidence in
            candidates.filter { candidate in
                evidence.links.contains { candidate.webRepository?.contains($0) == true }
            }
        }
        static let path = Reason(label: String(localized: "Has a file mentioned here")) { candidates, evidence in
            let found = ([evidence.draft] + evidence.passages).flatMap { text in
                candidates.flatMap { candidate in
                    (candidate.folder.path.map { paths(in: text, under: $0) } ?? []).map { (candidate, path: $0) }
                }
            }
            // One path may be in a folder and in the folder around it, and the inner one is meant.
            return Dictionary(grouping: found, by: \.path).values.flatMap { matches in
                let longest = matches.compactMap { $0.0.folder.path?.count }.max()
                return matches.map(\.0).filter { $0.folder.path?.count == longest }
            }
        }
        static let name = Reason(label: String(localized: "Named in your message")) { candidates, evidence in
            candidates.filter { candidate in
                candidate.name.count(where: \.isLetter) >= 4
                    && !ranges(of: candidate.name, in: evidence.draft, options: .caseInsensitive).isEmpty
            }
        }
        /// The surest first.
        static let all = [repository, path, name]

        // MARK: - Variables

        let label: String
        fileprivate let matches: @Sendable ([Candidate], Evidence) -> [Candidate]

        // MARK: - Actions

        static func == (lhs: Reason, rhs: Reason) -> Bool { lhs.label == rhs.label }

        /// Every path in `text` that is `root` or in it, once `..` is followed.
        private static func paths(in text: String, under root: String) -> [String] {
            ranges(of: root, in: text).compactMap { range in
                let rest = text[range.upperBound...].prefix { !$0.isWhitespace && !"\"'`<>()".contains($0) }
                let path = URL(filePath: root + rest).standardized.path
                return path == root || path.hasPrefix(root + "/") ? path : nil
            }
        }

        /// Where `text` has `words` by themselves, and not as a part of a longer word, name, path or address.
        private static func ranges(
            of words: String, in text: String, options: NSString.CompareOptions = []
        ) -> [Range<String.Index>] {
            guard text.range(of: words, options: options) != nil else { return [] }
            let pattern =
                #"(?:(?<![\w.~/@-])|(?<=file://))"# + NSRegularExpression.escapedPattern(for: words)
                + #"(?![\w-]|\.\w)"#
            var found: [Range<String.Index>] = []
            while let next = text.range(
                of: pattern, options: options.union(.regularExpression),
                range: (found.last?.upperBound ?? text.startIndex)..<text.endIndex)
            {
                found.append(next)
            }
            return found
        }
    }

    // MARK: - Variables

    let folder: AskFolder
    let reason: Reason
}

extension AskSessionStore {
    // MARK: - Static Variables

    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    // MARK: - Actions

    /// The folder to offer for composer `id`, once it is known how far agents may go there.
    func suggestedFolder(for id: UUID?, page: URL? = nil, on hostID: UUID? = nil) -> AskFolderSuggestion? {
        foundFolder(for: id, page: page, on: hostID).flatMap { shownDial(in: $0.folder) == nil ? nil : $0 }
    }

    /// The folder that what composer `id` holds and `page`, the one beside it, are about. Nil once the person said where
    /// the chat works, and where nothing or more than one repository fits. For a chat under way it is only where
    /// a passage asked about belongs elsewhere. `hostID` is the Mac the chat would run on.
    func foundFolder(for id: UUID?, page: URL? = nil, on hostID: UUID? = nil) -> AskFolderSuggestion? {
        let chat = id.flatMap(threadMetadata)
        guard takesSuggestion(id, chat: chat) else { return nil }
        let (draft, attached) = (draft(for: id), attachedPage(for: id))
        let errors = pageErrors(for: id).flatMap { areUnlocked([$0.spaceID]) ? $0 : nil }
        let typed = Self.linkDetector?.matches(in: draft, range: NSRange(draft.startIndex..., in: draft)) ?? []
        let evidence = AskFolderSuggestion.Evidence(
            draft: draft,
            links: [page, attached?.address.flatMap(URL.init(string:))].compactMap(\.self) + typed.compactMap(\.url),
            passages: [attached?.selection].compactMap(\.self) + (errors?.details ?? []))
        guard !evidence.links.isEmpty || !evidence.passages.isEmpty || !draft.allSatisfy(\.isWhitespace) else {
            return nil
        }
        let current = chat.map { repositoryKey(of: AskFolder(hostID: $0.hostDeviceID, path: $0.workspacePath)) }
        let candidates = suggestionCandidates(on: hostID)
        for reason in AskFolderSuggestion.Reason.all {
            let found = reason.matches(candidates, evidence)
            guard let best = found.min(by: { $0.rank < $1.rank }) else { continue }
            guard best.repository != current, found.allSatisfy({ $0.repository == best.repository }) else { return nil }
            return AskFolderSuggestion(folder: best.folder, reason: reason)
        }
        return nil
    }

    /// Whether where composer `id` goes is still open, in a Space whose chats may tell of their folders.
    private func takesSuggestion(_ id: UUID?, chat: BrowserAskThread?) -> Bool {
        guard let chat else {
            return composers[id]?.destination.folder == nil && areUnlocked([id])
                && id.flatMap { isPrivateSpace?($0) } != true
        }
        guard isVisible(chat), !touchesPrivateSpace(chat) else { return false }
        if chat.hasTurns || chat.remoteSessionID != nil { return attachedPage(for: chat.id)?.selection != nil }
        return chat.workspacePath == nil && !clearedWorkspaces.contains(chat.id)
    }

    /// The folders of chats that may say where others go, on the Macs there are now. What a linked Mac said of its folders
    /// doesn't count, since it doesn't say whose Space they are of. One on this Mac waits for where its path leads, since
    /// what agents may do goes by that.
    private func suggestionCandidates(on hostID: UUID?) -> [AskFolderSuggestion.Candidate] {
        let hosts = Dictionary(
            hosts.filter { $0.isReachable && $0.access != .tabsOnly }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        let uses = folderUses(by: routingThreads)
        let unresolved = Set(uses.filter { $0.folder.hostID == nil }.compactMap(\.folder.path))
            .subtracting(resolvedPaths.keys)
        if !unresolved.isEmpty { scheduleFolderRefresh(for: Array(unresolved)) }
        let known = uses.filter { use in use.folder.hostID != nil || use.folder.path.map(unresolved.contains) == false }
        return folders(used: known, on: Set(hosts.keys)).enumerated().map { age, folder in
            AskFolderSuggestion.Candidate(
                folder: folder, name: name(of: folder), webRepository: entry(of: folder).webRepository,
                repository: repositoryKey(of: folder),
                rank: (folder.hostID == hostID ? 0 : 1, hosts[folder.hostID]?.routingScore ?? 0, age))
        }
    }

    /// Tells repositories apart by their address where there is one, so a folder inside a checkout counts as it.
    private func repositoryKey(of folder: AskFolder) -> String {
        entry(of: folder).webRepository.map { "\($0.host)/\($0.namespace)/\($0.name)".lowercased() }
            ?? folderKey(of: folder)
    }
}
