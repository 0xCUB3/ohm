import AppKit
import SwiftUI

// MARK: - Held ⌃Tab Recent-Tab Switcher

/// State for the held `⌃Tab` switcher: the window's recent tabs as the core orders them, which one
/// is chosen, and whether the strip shows yet (a quick tap switches without ever flashing it).
@Observable
@MainActor
final class OrbitQuickTabSwitcherController {
    // MARK: - Static Variables

    private static let revealDelay: Duration = .milliseconds(140)

    // MARK: - Variables

    private(set) var items: [RecentTabItem] = []
    private(set) var selectedIndex = 0
    private(set) var isActive = false
    private(set) var isVisible = false
    @ObservationIgnored private var revealTask: Task<Void, Never>?

    // MARK: - Actions - Switching

    /// Starts a held switch on the tab after the shown one (or the oldest, backward).
    /// Answers false when there is no other tab to switch to.
    func begin(with items: [RecentTabItem], backward: Bool) -> Bool {
        guard items.count > 1 else { return false }
        self.items = items
        selectedIndex = backward ? items.count - 1 : 1
        isActive = true
        revealTask?.cancel()
        revealTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.revealDelay)
            guard !Task.isCancelled, let self, self.isActive else { return }
            self.isVisible = true
        }
        return true
    }

    /// Moves the choice one stop on each further press of Tab while Control stays held.
    func advance(backward: Bool) {
        guard isActive, !items.isEmpty else { return }
        selectedIndex = (selectedIndex + (backward ? items.count - 1 : 1)) % items.count
        revealTask?.cancel()
        isVisible = true
    }

    /// Ends the switch and answers the chosen tab, or nil when the shown one stays.
    func commit() -> RecentTabItem? {
        defer { cancel() }
        guard isActive, selectedIndex != 0, items.indices.contains(selectedIndex) else { return nil }
        return items[selectedIndex]
    }

    func cancel() {
        revealTask?.cancel()
        revealTask = nil
        isActive = false
        isVisible = false
        items = []
        selectedIndex = 0
    }
}

/// Compact frosted strip of the window's recent tabs, newest first, shown while `⌃Tab` is held.
struct OrbitQuickTabSwitcherOverlay: View {
    let model: BrowserRootModel
    let controller: OrbitQuickTabSwitcherController

    @Environment(\.colorScheme) private var colorScheme

    private static let tileWidth: CGFloat = 132
    private static let tileSpacing: CGFloat = 4
    private static let maxStripWidth: CGFloat = 760

    private var stripWidth: CGFloat {
        let count = CGFloat(controller.items.count)
        return min(Self.maxStripWidth, count * Self.tileWidth + max(0, count - 1) * Self.tileSpacing + 16)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Self.tileSpacing) {
                    ForEach(Array(controller.items.enumerated()), id: \.offset) { index, item in
                        tile(for: item, isSelected: index == controller.selectedIndex)
                            .id(index)
                    }
                }
                .padding(8)
            }
            .frame(width: stripWidth)
            .onChange(of: controller.selectedIndex, initial: true) { _, index in
                proxy.scrollTo(index, anchor: .center)
            }
        }
        .orbitGlassSurface(
            in: RoundedRectangle(cornerRadius: OrbitTokens.peekCornerRadius, style: .continuous)
        )
        .orbitHairlineRim(cornerRadius: OrbitTokens.peekCornerRadius)
        .orbitElevatedShadow(colorScheme: colorScheme, prominence: .commandBar)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("orbit-quick-tab-switcher")
        .accessibilityLabel("Recent tabs")
    }

    @ViewBuilder
    private func tile(for item: RecentTabItem, isSelected: Bool) -> some View {
        let tab = model.browser.spaceModel(item.spaceID)?.shownTab(item.focusedTabID)
        let title: String = {
            let resolved = tab?.shownTitle(in: model.browser.core.state) ?? ""
            return resolved.isEmpty ? String(localized: "Untitled") : resolved
        }()
        let shape = RoundedRectangle(cornerRadius: OrbitTokens.tabCornerRadius, style: .continuous)

        VStack(spacing: 6) {
            ZStack(alignment: .bottomTrailing) {
                if let tab {
                    OrbitTabFaviconView(
                        tab: tab, favicons: model.browser.core.state.favicons, size: 22, cornerRadius: 5)
                } else {
                    Image(systemName: "globe")
                        .font(.system(size: 16))
                        .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))
                        .frame(width: 22, height: 22)
                }
                if item.tabIDs.count > 1 {
                    Image(systemName: "rectangle.split.2x1.fill")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))
                        .offset(x: 6, y: 4)
                }
            }
            .frame(height: 24)

            Text(verbatim: title)
                .font(.system(size: 11.5, weight: isSelected ? .medium : .regular))
                .foregroundStyle(
                    isSelected ? OrbitTokens.primaryInk(for: colorScheme) : OrbitTokens.secondaryInk(for: colorScheme)
                )
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 9)
        .frame(width: Self.tileWidth)
        .background {
            if isSelected {
                shape.fill(OrbitTokens.activeTabFill(for: colorScheme))
                    .overlay { shape.strokeBorder(OrbitTokens.activeTabRim(for: colorScheme), lineWidth: 0.5) }
            }
        }
        .contentShape(shape)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
