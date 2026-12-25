import Foundation
import Observation

/// What one open window shows, as the read model keeps it: each field of the
/// core's `WindowState` observed on its own, and the tabs it shows as a set
/// observed tab by tab, so a sidebar row reads only whether its own tab is
/// shown and showing another tab redraws two rows and no list. Written by
/// hand for those slots; `CoreReadModelTests` fails when `WindowState` gains
/// a field this model does not carry. Each value is stored before it is
/// announced; see `BrowserStoreFirstObservable`.
@MainActor
@Observable
final class WindowStateModel: ObservedModel, Identifiable {
    // MARK: - Types

    /// Each retained Space observes its own presentation, so changing a tab
    /// never invalidates the content trees of neighboring Spaces.
    @MainActor
    private struct SpacePresentation {
        let tab = ObservedSlot()
        let cards = ObservedSlot()
    }

    // MARK: - Variables

    let id: UUID
    private(set) var workspaceID: UUID {
        get { observed(\.workspaceIDStorage, as: \.workspaceID) }
        set { publish(newValue, into: \.workspaceIDStorage, as: \.workspaceID) }
    }
    @ObservationIgnored private var workspaceIDStorage: UUID
    private(set) var shownSpaceID: UUID {
        get { observed(\.shownSpaceIDStorage, as: \.shownSpaceID) }
        set { publish(newValue, into: \.shownSpaceIDStorage, as: \.shownSpaceID) }
    }
    @ObservationIgnored private var shownSpaceIDStorage: UUID
    /// The tab the window shows in each Space it has shown. Reading it
    /// observes every Space's; a row reads `shownTabIDs` instead.
    private(set) var shownTabs: [ShownTab] {
        get { observed(\.shownTabsStorage, as: \.shownTabs) }
        set { publish(newValue, into: \.shownTabsStorage, as: \.shownTabs) }
    }
    @ObservationIgnored private var shownTabsStorage: [ShownTab]
    private(set) var splitColumnShares: [SplitColumnShares] {
        get { observed(\.splitColumnSharesStorage, as: \.splitColumnShares) }
        set { publish(newValue, into: \.splitColumnSharesStorage, as: \.splitColumnShares) }
    }
    @ObservationIgnored private var splitColumnSharesStorage: [SplitColumnShares]
    /// The tabs the window's content shows side by side in each Space where
    /// it shows a tab. A view reads one Space's through `cards(in:)`.
    private(set) var cards: [ShownCards] {
        get { observed(\.cardsStorage, as: \.cards) }
        set { publish(newValue, into: \.cardsStorage, as: \.cards) }
    }
    @ObservationIgnored private var cardsStorage: [ShownCards]
    @ObservationIgnored private var tabsBySpace: [UUID: ShownTab]
    @ObservationIgnored private var cardsBySpace: [UUID: ShownCards]
    @ObservationIgnored private var spacePresentations: [UUID: SpacePresentation] = [:]
    /// The tabs the window shows, one per Space it has shown, each observed
    /// on its own. A tab lives in one Space, so a row of any Space's sidebar
    /// is shown exactly when its tab is here.
    let shownTabIDs: ObservedSet<UUID>
    /// The commands the window cannot run now, each observed on its own, so a
    /// menu item redraws only when its own command changes.
    let unavailableCommands: ObservedSet<ShortcutCommand>

    var value: WindowState {
        WindowState(
            id: id, workspaceID: workspaceID, shownSpaceID: shownSpaceID, shownTabs: shownTabs,
            splitColumnShares: splitColumnShares, cards: cards,
            unavailableCommands: ShortcutCommand.all.filter(unavailableCommands.members.contains))
    }

    // MARK: - Initializers

    init(_ value: WindowState) {
        id = value.id
        workspaceIDStorage = value.workspaceID
        shownSpaceIDStorage = value.shownSpaceID
        shownTabsStorage = value.shownTabs
        splitColumnSharesStorage = value.splitColumnShares
        cardsStorage = value.cards
        tabsBySpace = Self.index(value.shownTabs, by: \.spaceID)
        cardsBySpace = Self.index(value.cards, by: \.spaceID)
        shownTabIDs = ObservedSet(Set(value.shownTabs.compactMap(\.tabID)))
        unavailableCommands = ObservedSet(Set(value.unavailableCommands))
    }

    // MARK: - Actions - Reading

    /// The tabs the window's content shows side by side in the Space, or nil
    /// where it shows no tab.
    func cards(in spaceID: UUID) -> ShownCards? {
        presentation(in: spaceID).cards.read()
        return cardsBySpace[spaceID]
    }

    /// The tab shown in one Space, observed independently of every other
    /// Space, split arrangement, and command availability.
    func shownTabID(in spaceID: UUID) -> UUID? {
        presentation(in: spaceID).tab.read()
        return tabsBySpace[spaceID]?.tabID
    }

    private func presentation(in spaceID: UUID) -> SpacePresentation {
        if let held = spacePresentations[spaceID] { return held }
        let presentation = SpacePresentation()
        spacePresentations[spaceID] = presentation
        return presentation
    }

    private static func index<Value>(_ values: [Value], by key: KeyPath<Value, UUID>) -> [UUID: Value] {
        Dictionary(values.lazy.map { ($0[keyPath: key], $0) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: - Actions - Changes

    /// Takes the window's next value, announcing only the fields that differ
    /// and the tabs that are shown or no longer shown.
    func update(_ value: WindowState) {
        precondition(value.id == id, "A WindowStateModel takes only its own WindowState's values.")
        // Install both indexes before notifying any reader. A callback for
        // one Space can synchronously read the new selection in another.
        let previousTabs = tabsBySpace
        let previousCards = cardsBySpace
        let tabsChanged = shownTabsStorage != value.shownTabs
        let cardsChanged = cardsStorage != value.cards
        if tabsChanged { tabsBySpace = Self.index(value.shownTabs, by: \.spaceID) }
        if cardsChanged { cardsBySpace = Self.index(value.cards, by: \.spaceID) }
        workspaceID = value.workspaceID
        shownSpaceID = value.shownSpaceID
        if tabsChanged {
            shownTabs = value.shownTabs
            shownTabIDs.replace(with: Set(value.shownTabs.lazy.compactMap(\.tabID)))
        }
        splitColumnShares = value.splitColumnShares
        if cardsChanged { cards = value.cards }
        unavailableCommands.replace(with: Set(value.unavailableCommands))
        guard tabsChanged || cardsChanged else { return }
        for (id, presentation) in spacePresentations {
            if tabsChanged, previousTabs[id]?.tabID != tabsBySpace[id]?.tabID { presentation.tab.announce() }
            if cardsChanged, previousCards[id] != cardsBySpace[id] { presentation.cards.announce() }
        }
    }
}

extension WindowStateModel: BrowserStoreFirstObservable {}
