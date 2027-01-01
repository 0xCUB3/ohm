import SwiftUI

/// What every tab does, however it is drawn: a row, a split's pane, a pin or the address pill. In the sidebar it drags,
/// as `OrbitTabPress` does in a strip, and everywhere it opens its menu, closes under a middle click, and says and offers the same to VoiceOver.
struct OrbitTabBehavior<Accessories: View, FieldItems: View>: ViewModifier {
    // MARK: - Variables

    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    let isSelected: Bool
    /// Whether the tabs lie beside each other in the toolbar or its strip, rather than in the sidebar.
    let isInStrip: Bool
    /// Whether it goes by the tab's name. The address pill goes by the field's.
    var isNamed = true
    /// The buttons over the tab, which its menu and its middle click reach too.
    @ViewBuilder let accessories: (OrbitTabAudioButton?) -> Accessories
    /// What the address field adds to the tab's menu.
    @ViewBuilder let fieldItems: () -> FieldItems

    @Environment(OrbitTabCloseHold.self) private var closeHold: OrbitTabCloseHold?

    private var assignment: BrowserTabRuntimeAssignment {
        BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
    }

    // MARK: - Body

    func body(content: Content) -> some View {
        let audio = OrbitTabAudioButton(pages: model.pages, matching: assignment)
        named(content)
            .accessibilityActions {
                if let audio { Button(audio.title, action: audio.action) }
                Button("Close Tab", action: close)
            }
            .modifier(OrbitSidebarTabDrag(tab: isInStrip ? nil : tab, space: space, model: model))
            .overlay { accessories(audio) }
            .contextMenu {
                Group {
                    OrbitTabContextMenuContent(tab: tab, space: space, model: model, isInStrip: isInStrip)
                    fieldItems()
                    if isInStrip {
                        Divider()
                        BrowserToolbarMenuItems()
                    }
                }
                .labelStyle(.titleAndIcon)
            }
            .orbitMiddleClick(isEnabled: tab.placement != .pinned) {
                OrbitTabActions.close(tab: tab, in: space, model: model, closeHold: closeHold)
            }
    }

    @ViewBuilder
    private func named(_ content: Content) -> some View {
        if isNamed {
            let state = model.browser.core.state
            let title = tab.listedTitle(in: state)
            let badge = state.engineBadge(forTab: tab.id)
            content
                .help(OrbitTabActions.tooltip(title: title, engineBadge: badge))
                .accessibilityLabel(OrbitTabActions.accessibilityLabel(title: title, engineBadge: badge))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
        } else {
            content
        }
    }

    // MARK: - Actions

    private func close() { OrbitTabActions.close(tab: tab, in: space, model: model) }
}

extension OrbitTabBehavior where FieldItems == EmptyView {
    init(
        tab: TabStateModel, space: SpaceModel, model: BrowserRootModel, isSelected: Bool, isInStrip: Bool,
        @ViewBuilder accessories: @escaping (OrbitTabAudioButton?) -> Accessories
    ) {
        self.init(
            tab: tab, space: space, model: model, isSelected: isSelected, isInStrip: isInStrip,
            accessories: accessories, fieldItems: { EmptyView() })
    }
}

/// Hands a tab of the sidebar to a drag of the system's. A strip's tab follows the pointer itself.
private struct OrbitSidebarTabDrag: ViewModifier {
    // MARK: - Variables

    let tab: TabStateModel?
    let space: SpaceModel
    let model: BrowserRootModel
    @Environment(\.isEnabled) private var isEnabled
    @State private var previousTabID: UUID?

    // MARK: - Body

    func body(content: Content) -> some View {
        if let tab, isEnabled {
            let item = BrowserTabDragItem(
                tabID: tab.id, spaceID: space.id, profileID: space.profileID, windowID: model.windowID)
            content
                .overlay {
                    OrbitTabPressArea(sidebarRelease: { previousTabID = nil }) { _ in press(tab) }
                        .accessibilityHidden(true)
                }
                .draggable(beginDrag(item))
        } else {
            content
        }
    }

    // MARK: - Actions

    private func press(_ tab: TabStateModel) {
        let selectedID = model.browser.shownTab?.id
        guard !model.selectedSpaceIsLocked, selectedID != tab.id else {
            previousTabID = nil
            return
        }
        previousTabID = selectedID
        OrbitTabActions.select(tab: tab, model: model)
    }

    private func beginDrag(_ item: BrowserTabDragItem) -> BrowserTabDragItem {
        defer { previousTabID = nil }
        return OrbitTabDragTracker.shared.beginDrag(item, restoring: previousTabID, in: model)
    }
}
