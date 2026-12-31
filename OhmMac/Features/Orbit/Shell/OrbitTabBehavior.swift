import SwiftUI

/// What every tab does, however it is drawn: a row, a split's pane, a pin or the address pill. It drags, opens its
/// menu, closes under a middle click, and says and offers the same to VoiceOver.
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
            .draggable(
                OrbitTabDragTracker.shared.beginDrag(
                    BrowserTabDragItem(tabID: tab.id, spaceID: space.id, profileID: space.profileID))
            )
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
