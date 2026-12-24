import SwiftUI
import UniformTypeIdentifiers

/// Picks up a tab that is held and then moved, as Safari's tabs are. The tab
/// takes the place of each one it passes over, and is where it belongs before
/// the finger lets go. A hold that doesn't move still opens the tab's menu.
struct OrbitMobileTabReorder: ViewModifier {
    // MARK: - Variables

    let tab: TabStateModel
    let browser: BrowserStore
    @Binding var heldID: UUID?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var tabs: [TabStateModel] { browser.shownSpace.map(OrbitUnboxedTabListView.openTabs) ?? [] }

    // MARK: - Body

    func body(content: Content) -> some View {
        content
            .onDrag {
                heldID = tab.id
                let provider = NSItemProvider()
                guard let space = browser.shownSpace else { return provider }
                provider.register(BrowserTabDragItem(tabID: tab.id, spaceID: space.id, profileID: space.profileID))
                return provider
            }
            .onDrop(of: [.json], delegate: Drop(passed: takePlace, ended: { heldID = nil }))
            // Only the held tab looks at them all. Each one doing so is a lot of looking.
            .sensoryFeedback(.selection, trigger: heldID == tab.id ? tabs.map(\.id) : []) { old, new in
                !old.isEmpty && !new.isEmpty
            }
    }

    // MARK: - Actions

    private func takePlace() {
        guard let heldID, heldID != tab.id, let space = browser.shownSpace,
            let from = tabs.firstIndex(where: { $0.id == heldID }),
            let to = tabs.firstIndex(where: { $0.id == tab.id })
        else { return }
        let next = from < to ? tabs.dropFirst(to + 1).first?.id : tab.id
        withAnimation(reduceMotion ? nil : OrbitMobileTokens.tabMotion) {
            _ = browser.moveTab(
                heldID, matching: BrowserSpaceRuntimeAssignment(space: space), to: tab.placement, before: next)
        }
    }

    // MARK: - Types

    private struct Drop: DropDelegate {
        let passed: () -> Void
        let ended: () -> Void

        func dropEntered(info: DropInfo) { passed() }

        func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

        func performDrop(info: DropInfo) -> Bool {
            ended()
            return true
        }
    }
}
