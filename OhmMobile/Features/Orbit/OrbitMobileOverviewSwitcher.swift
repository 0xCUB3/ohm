import SwiftUI

/// Private Browsing and every Space in one capsule, as Safari has its tab
/// groups. A tap goes to one, and a drag along it to the next.
struct OrbitMobileOverviewSwitcher: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    var side: BrowserPresentation.Side = .tabs
    var height: CGFloat = 44

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @Namespace private var selection
    @State private var editedSpace: SpaceSheet.Subject?

    /// Every place but a Space on its way out.
    private var places: [MobileTabsPlace] {
        model.places.filter { place in
            if case .space(let id) = place { !model.browser.isDeleting(id) } else { true }
        }
    }

    private var motion: Animation? { reduceMotion ? nil : OrbitMobileTokens.tabMotion }

    // MARK: - Body

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row.simultaneousGesture(step)
            ScrollViewReader { scroll in
                ScrollView(.horizontal, showsIndicators: false) { row }
                    .onChange(of: model.place, initial: true) { _, place in
                        withAnimation(motion) { scroll.scrollTo(place, anchor: .center) }
                    }
            }
        }
        .frame(height: height)
        .clipShape(.capsule)
        .glassEffect(.regular, in: .capsule)
        .sensoryFeedback(.selection, trigger: model.place)
        .sheet(item: $editedSpace) { SpaceSheet($0, browser: model.browser, access: model.spaceAccess) }
    }

    // MARK: - Actions - Places

    private var row: some View {
        HStack(spacing: 0) {
            ForEach(places, id: \.self) { place in
                let isSelected = place == model.place
                Button {
                    model.go(to: place)
                } label: {
                    label(for: place, isSelected: isSelected)
                        .font(.subheadline.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(
                            isSelected ? Color.primary : Color.primary.opacity(colorScheme == .dark ? 0.78 : 0.70)
                        )
                        .lineLimit(1)
                        .padding(.horizontal, 14)
                        .frame(height: height)
                        .background {
                            if isSelected {
                                Capsule().fill(.fill.secondary).padding(.vertical, 4)
                                    .matchedGeometryEffect(id: "selection", in: selection)
                            }
                        }
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .contextMenu { menu(for: place).labelStyle(.titleAndIcon) }
            }
        }
        .padding(.horizontal, 4)
        // Only the switcher's own: the tabs move by themselves, and Private Browsing takes the window's place at once.
        .animation(motion, value: model.place)
    }

    @ViewBuilder
    private func label(for place: MobileTabsPlace, isSelected: Bool) -> some View {
        switch place {
        case .privateBrowsing:
            Text("Private").accessibilityLabel(Text("Private Browsing"))
        case .space(let id):
            if let space = model.space(id) {
                let isLocked = model.spaceAccess.isLocked(space)
                let count =
                    side == .tabs && isSelected && !isLocked
                    ? OrbitUnboxedTabListView.openTabs(in: space).count : 0
                HStack(spacing: 5) {
                    if isLocked { Image(systemName: "lock.fill").font(.caption) }
                    Text(verbatim: space.settings.name)
                    if count > 0 {
                        Text(verbatim: "\(count)")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(Color.primary.opacity(0.74))
                            .monospacedDigit()
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                    count > 0
                        ? (count == 1
                            ? Text("\(space.settings.name), 1 tab")
                            : Text("\(space.settings.name), \(count) tabs"))
                        : Text(verbatim: space.settings.name)
                )
            }
        }
    }

    @ViewBuilder
    private func menu(for place: MobileTabsPlace) -> some View {
        // A Space is made and edited in its own browser, not in the private one.
        if !model.browser.isPrivateBrowsing, case .space(let id) = place, let space = model.space(id) {
            if !model.spaceAccess.isLocked(space) {
                Button("Edit Space…", systemImage: "pencil") { editedSpace = .edit(id) }
            }
            if model.spaceAccess.canLock(space) {
                OrbitLockSpaceButton(space: space, access: model.spaceAccess)
            }
            Button("New Space…", systemImage: "plus") { editedSpace = .new }
        }
    }

    private var step: some Gesture {
        DragGesture(minimumDistance: 12).onEnded { value in
            let sign: CGFloat = layoutDirection == .rightToLeft ? -1 : 1
            let headed = (value.translation.width + value.velocity.width * 0.12) * sign
            guard abs(value.translation.width) > abs(value.translation.height) * 1.2, abs(headed) > 36 else { return }
            model.step(by: headed < 0 ? 1 : -1)
        }
    }
}
