import SwiftUI

/// A filter list as its screens show it, one of the catalog's or one the
/// person added alike.
struct OrbitFilterListEntry: Identifiable, Equatable {
    // MARK: - Types

    /// Where the list comes from, which decides what can be done with it.
    enum Origin: Equatable {
        case catalog(FilterList)
        case added(CustomFilterList)
    }

    // MARK: - Variables

    let id: UUID
    let origin: Origin
    let title: String
    let group: FilterListGroup
    let isOn: Bool
    let health: FilterListHealth
    let updatedAt: Date?
    let updatesItself: Bool
    let scope: FilterListScope

    /// The list the person added, or nil for one of the catalog's.
    var added: CustomFilterList? {
        if case .added(let list) = origin { list } else { nil }
    }

    var summary: String? {
        switch origin {
        case .catalog(let list): String(localized: list.summary)
        case .added(let list): list.summary
        }
    }

    var isRecommended: Bool {
        if case .catalog(let list) = origin { list.isRecommended && list.languages.isEmpty } else { false }
    }

    /// What its row says under its name, when something is wrong or on its way.
    var note: LocalizedStringResource? { isOn ? health.note : nil }

    // MARK: - Initializers

    init(_ state: FilterListState) {
        id = state.id
        origin = .catalog(state.list)
        title = state.list.title
        group = state.list.group
        isOn = state.isOn
        health = state.health
        updatedAt = state.updatedAt
        updatesItself = state.updatesItself
        scope = state.scope
    }

    init(_ state: CustomFilterListState) {
        id = state.list.id
        origin = .added(state.list)
        title = state.title
        group = state.list.group
        isOn = state.list.isOn
        health = state.health
        updatedAt = state.updatedAt
        updatesItself = state.updatesItself
        scope = state.scope
    }

    // MARK: - Actions - Reading

    /// The lists of `lists` that match `search`, by group, in the catalog's
    /// order with the person's own last. A language's readers find its lists by
    /// the language's name.
    static func grouped(_ lists: FilterLists, matching search: String) -> [(group: FilterListGroup, lists: [Self])] {
        let entries = (lists.lists.map(Self.init) + lists.customLists.map(Self.init)).filter { $0.matches(search) }
        return FilterListGroup.all.compactMap { group in
            let found = entries.filter { $0.group == group }
            return found.isEmpty ? nil : (group, found)
        }
    }

    private func matches(_ search: String) -> Bool {
        let search = search.trimmingCharacters(in: .whitespaces)
        guard !search.isEmpty else { return true }
        var words = [title, summary ?? "", String(localized: group.title), added?.url ?? ""]
        if case .catalog(let list) = origin {
            words += list.languages.compactMap { Locale.current.localizedString(forLanguageCode: $0) }
        }
        return words.contains { $0.localizedStandardContains(search) }
    }

    // MARK: - Actions - Changing

    @MainActor func setOn(_ isOn: Bool, in core: OhmKernel) {
        switch origin {
        case .catalog(let list): _ = try? core.send(SetFilterList(list: list, isOn: isOn))
        case .added(let list): _ = try? core.send(SetCustomFilterList(id: list.id, isOn: isOn))
        }
    }
}
