import OhmCore
import SwiftUI

/// The bar over a page on iPhone: Back, the page's address, and one capsule for the agents and the tabs. What else a page
/// can do is in the address's menu. It tucks down to the address as the page scrolls.
struct VersoBar: View {
    // MARK: - Static Variables

    fileprivate static let spacing: CGFloat = 8
    fileprivate static let tuckedLabelScale: CGFloat = 0.78
    fileprivate static let labelInset: CGFloat = 18

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let scroll: OrbitWebViewScrollObserver
    let drag: VersoPillDrag
    /// On its side a phone has the bar along the top, where it never tucks.
    let isOnTop: Bool
    let isEditing: Bool
    /// The room under the bar, which the tucked address moves down into.
    let roomBelow: CGFloat
    let privateBrowsing: MobilePrivateBrowsingSwitch

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var width: CGFloat = 357
    @GestureState private var isHeld = false

    private var zoom: VersoTabsZoom { .of(model) }
    private var glass: Glass { OrbitMobileTokens.barGlass(for: colorScheme) }
    private var height: CGFloat {
        isOnTop ? OrbitMobileTokens.ipadFieldHeight : OrbitMobileTokens.iphoneCapsuleHeight
    }
    /// Private Browsing has no agents, and the address takes their room.
    private var showsAgents: Bool { OhmAIFeatures.shared.isEnabled && !model.browser.isPrivateBrowsing }
    /// A button in a capsule of two is narrower than one alone.
    private var buttonWidth: CGFloat { isOnTop || !showsAgents ? height : height - 10 }
    private var trailingWidth: CGFloat { buttonWidth * ((showsAgents ? 2 : 1) + (isOnTop ? 1 : 0)) }
    private var room: CGFloat { max(120, width - height - trailingWidth - 2 * Self.spacing) }
    private var pillWidth: CGFloat { isOnTop ? min(OrbitMobileTokens.landscapeFieldWidth, room) : room }
    /// As near to the middle of the bar as the wider capsule lets the address be.
    private var pillCenter: CGFloat {
        let offset = (height - trailingWidth) / 2
        return offset + min(-offset, (room - pillWidth) / 2)
    }

    // MARK: - Body

    var body: some View {
        ZStack(alignment: .bottom) {
            HStack(spacing: 0) {
                back.modifier(VersoBarSide(scroll: scroll, drag: drag, isOnTop: isOnTop))
                Spacer(minLength: 0)
                trailing.modifier(VersoBarSide(scroll: scroll, drag: drag, isOnTop: isOnTop))
            }
            pills
                .modifier(OrbitMobileFieldHandover(progress: isEditing ? 1 : 0))
                .animation(OhmMotion.resolved(OhmMotion.tabs, reduceMotion: reduceMotion), value: isEditing)
        }
        .frame(height: height, alignment: .bottom)
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
        .animation(OrbitMobileTokens.contentMotion) { $0.opacity(drag.phase == .lifted ? 0 : 1) }
        .dynamicTypeSize(OrbitMobileTokens.barTextLimit).allowsHitTesting(!isEditing)
        .accessibilityElement(children: .contain).accessibilityHidden(isEditing)
        .sensoryFeedback(.selection, trigger: model.browser.shownTab?.id) { _, _ in drag.phase == .settling }
        .onChange(of: isHeld) { if !isHeld { drag.cancel() } }.onChange(of: isOnTop) { drag.cancel() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            drag.cancel()
        }
        .onDisappear { drag.cancel() }
    }

    // MARK: - Actions - Capsules

    private var back: some View {
        let page = model.selectedPage
        return Button("Back", systemImage: "chevron.left") { page?.goBack() }
            .buttonStyle(VersoBarButtonStyle(width: height, height: height))
            .disabled(page?.live.canGoBack != true)
            .contextMenu { if let page { OrbitMobileHistoryItems(model: model, page: page, isForward: false) } }
            .glassEffect(glass, in: .capsule)
    }

    private var trailing: some View {
        HStack(spacing: 0) {
            if showsAgents { VersoAgentsButton(model: model) }
            if isOnTop {
                Button("New Tab", systemImage: "plus", action: model.openNewTabAndSearch)
                    .disabled(model.selectedSpaceIsLocked)
            }
            Button("Tab Overview", systemImage: "square.on.square") { zoom.open() }
                .accessibilityValue(Text(model.webTabs.count, format: .number))
                .contextMenu { VersoTabsMenu(model: model, privateBrowsing: privateBrowsing) }
        }
        .buttonStyle(VersoBarButtonStyle(width: buttonWidth, height: height))
        .glassEffect(glass, in: .capsule).accessibilityElement(children: .contain)
    }

    private var pills: some View {
        ZStack(alignment: .bottom) {
            ForEach(drag.slots(in: model)) { slot in
                VersoPill(
                    model: model, slot: slot, scroll: scroll, drag: drag, isOnTop: isOnTop, width: pillWidth,
                    height: height, center: pillCenter, roomBelow: roomBelow
                )
                .transition(.identity)
            }
        }
        .highPriorityGesture(swipe).accessibilityElement(children: .contain)
    }

    // MARK: - Actions - Drag

    /// Measured from the window, as the address moves with the finger.
    private var swipe: some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .updating($isHeld) { _, isHeld, _ in isHeld = true }
            .onChanged { if canDrag { drag.move(by: $0.translation, canLift: !isOnTop, in: model) } }
            .onEnded { value in
                guard canDrag else { return drag.cancel() }
                if let frame = drag.end(velocity: value.velocity, in: model) {
                    zoom.open(from: frame, velocity: value.velocity)
                }
            }
    }

    private var canDrag: Bool {
        model.isSceneActive && UIApplication.shared.applicationState == .active && !model.selectedSpaceIsLocked
            && (isOnTop || scroll.effectiveTuck < 0.5)
    }
}

// MARK: - Parts

private struct VersoBarButtonStyle: ButtonStyle {
    let width: CGFloat
    let height: CGFloat
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly).font(.title3.weight(.medium))
            .opacity(!isEnabled ? 0.28 : configuration.isPressed ? 0.55 : 1)
            .frame(width: width, height: height).contentShape(.rect)
    }
}

/// What lies beside the address, and makes way as it tucks or slides.
private struct VersoBarSide: ViewModifier {
    let scroll: OrbitWebViewScrollObserver
    let drag: VersoPillDrag
    let isOnTop: Bool

    func body(content: Content) -> some View {
        let tuck = isOnTop ? 0 : scroll.effectiveTuck
        let isSliding = drag.phase == .sliding
        content
            .scaleEffect(1 - 0.4 * tuck).offset(y: 20 * tuck).opacity(Double(1 - min(1, tuck * 1.5)))
            .animation(OhmMotion.tabs) { $0.scaleEffect(isSliding ? 0.8 : 1).opacity(isSliding ? 0 : 1) }
            .allowsHitTesting(tuck < 0.5 && !isSliding).accessibilityHidden(tuck >= 0.5)
    }
}

/// ✦: filled where the page has a chat of its own, and in the color of what most needs the person.
private struct VersoAgentsButton: View {
    let model: MobileBrowserRootModel

    var body: some View {
        let state = model.offersAgents ? model.askStore?.shellStatusSummaries().first?.lifecycleState : nil
        let isFilled = model.pageRunID != nil
        Button {
            model.go(.agents)
        } label: {
            VersoStar().fill(isFilled ? AnyShapeStyle(.foreground) : AnyShapeStyle(.clear))
                .stroke(.foreground, style: StrokeStyle(lineWidth: 1.8, lineJoin: .round))
                .frame(width: 19, height: 19)
                .foregroundStyle(state.map { AnyShapeStyle(color(of: $0)) } ?? AnyShapeStyle(.primary))
        }
        .disabled(!model.offersAgents)
        .contextMenu {
            ForEach(model.pairedMacs.filter(\.isReachable)) { mac in
                OrbitViewScreenButton(macID: mac.id, macName: mac.name, namesMac: true).labelStyle(.titleAndIcon)
            }
        }
        .accessibilityLabel(isFilled ? Text("Chat About This Page") : Text("Agents"))
        .accessibilityValue(Text(verbatim: state?.title ?? ""))
    }

    /// Amber or red for what waits on the person or failed, and blue for what goes on or is unread.
    private func color(of state: BrowserAskLifecycleState) -> Color {
        let tone: OhmStatusTone = state.tone == .warning ? .warning : state.tone == .danger ? .danger : .info
        return tone.color
    }
}

private struct VersoStar: Shape {
    func path(in rect: CGRect) -> Path {
        let (middle, bend) = (CGPoint(x: rect.midX, y: rect.midY), rect.width * 0.1)
        let tips = [(0.0, -1.0), (1.0, 0.0), (0.0, 1.0), (-1.0, 0.0)]
        return Path { path in
            path.move(to: CGPoint(x: middle.x, y: rect.minY))
            for (from, to) in zip(tips, tips.dropFirst() + tips.prefix(1)) {
                path.addQuadCurve(
                    to: CGPoint(x: middle.x + to.0 * rect.width / 2, y: middle.y + to.1 * rect.height / 2),
                    control: CGPoint(x: middle.x + (from.0 + to.0) * bend, y: middle.y + (from.1 + to.1) * bend))
            }
        }
    }
}

/// One tab's address. The shown one's tucks, and opens the field and the page's menu.
private struct VersoPill: View {
    let model: MobileBrowserRootModel
    let slot: VersoPillDrag.Slot
    let scroll: OrbitWebViewScrollObserver
    let drag: VersoPillDrag
    let isOnTop: Bool
    let width: CGFloat
    let height: CGFloat
    let center: CGFloat
    let roomBelow: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @State private var nameWidth: CGFloat = 90
    private var isShown: Bool { slot.side == 0 }

    var body: some View {
        let tuck = isOnTop ? 0 : scroll.effectiveTuck
        let tuckedWidth = nameWidth * VersoBar.tuckedLabelScale + 2 * VersoBar.labelInset
        Button(action: act) {
            VersoAddress(model: model, slot: slot)
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { nameWidth = $0 }
                // The name keeps its room as the bar tucks, so it is never cut short on the way.
                .frame(width: max(0, width - 2 * VersoBar.labelInset))
                .scaleEffect(1 + (VersoBar.tuckedLabelScale - 1) * tuck)
                .frame(
                    width: width + (tuckedWidth - width) * tuck,
                    height: height + (OrbitMobileTokens.iphoneTuckedHeight - height) * tuck
                )
                .contentShape(.capsule.inset(by: -8 * tuck))
        }
        .buttonStyle(.plain).contextMenu { if isShown, tuck < 0.5 { VersoPageMenu(model: model) } }
        .accessibilityHint(tuck < 0.5 ? Text("Opens search") : Text("Shows navigation bar"))
        .accessibilityActions {
            Button("Previous Tab") { _ = model.showNeighbor(-1, in: model.webTabs) }
            Button("Next Tab") { _ = model.showNeighbor(1, in: model.webTabs) }
        }
        .overlay(alignment: .bottom) {
            if isShown, tuck == 0, let page = model.selectedPage { OrbitMobileLoadingProgress(page: page, height: 2.5) }
        }
        .clipShape(.capsule).glassEffect(OrbitMobileTokens.barGlass(for: colorScheme), in: .capsule)
        .background { if isShown { VersoAnchor { model.barField = $0 }.background { MobileExtensionAnchor() } } }
        .offset(
            x: (slot.side + drag.travel) * (width + VersoBar.spacing) + center * (1 - tuck),
            y: min(OrbitMobileTokens.iphoneTuckedDrop, roomBelow) * tuck
        )
        .animation(OhmMotion.tabs) { $0.opacity(isShown || drag.phase == .sliding ? 1 : 0) }
        .accessibilityHidden(!isShown)
    }

    private func act() {
        if !isOnTop, scroll.effectiveTuck >= 0.5 {
            scroll.rest(isCollapsed: false)
        } else if model.selectedSpaceIsLocked {
            Task { await model.unlockSelectedSpace() }
        } else {
            model.editAddress()
        }
    }
}

private struct VersoAddress: View {
    let model: MobileBrowserRootModel
    let slot: VersoPillDrag.Slot

    private var title: String {
        if slot.side == 0 { return model.addressTitle }
        return slot.tab.map(model.addressTitle(for:)) ?? String(localized: "New Tab")
    }

    var body: some View {
        let isPlaceholder = slot.tab.map(OrbitMobileTokens.isStartSurface) ?? true
        HStack(spacing: 6) {
            if model.selectedSpaceIsLocked {
                Image(systemName: "lock.fill").font(.footnote.weight(.medium))
            } else if model.browser.isPrivateBrowsing {
                Image(systemName: "hand.raised.fill").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
            Text(verbatim: title).font(isPlaceholder ? .subheadline : .body.weight(.medium))
                .foregroundStyle(isPlaceholder ? .secondary : .primary)
                .lineLimit(1).truncationMode(isPlaceholder ? .tail : .middle).minimumScaleFactor(0.84)
        }
    }
}

// MARK: - Menus

/// Everything a page can do that has no button: Forward, Reload, its extensions, and the menu its card has.
private struct VersoPageMenu: View {
    let model: MobileBrowserRootModel

    var body: some View {
        Group {
            Section {
                if let page = model.selectedPage {
                    if page.live.canGoForward {
                        Button("Forward", systemImage: "chevron.right") { page.goForward() }
                    }
                    Button(
                        page.live.isLoading ? "Stop" : "Reload",
                        systemImage: page.live.isLoading ? "xmark" : "arrow.clockwise", action: page.reloadOrStop)
                }
                if !model.selectedSpaceIsLocked, UIPasteboard.general.hasStrings || UIPasteboard.general.hasURLs {
                    Button("Paste and Go", systemImage: "doc.on.clipboard") {
                        let board = UIPasteboard.general
                        guard let text = board.string ?? board.url?.absoluteString else { return }
                        model.open(text, inNewTab: !model.opensInShownTab)
                    }
                }
            }
            if model.selectedPage != nil { OrbitMobileExtensionsMenuSection(model: model) }
            if !model.selectedSpaceIsLocked, let tab = model.browser.shownTab {
                OrbitMobileTabMenu(tab: tab, model: model)
            }
        }
        .labelStyle(.titleAndIcon)
    }
}

private struct VersoTabsMenu: View {
    let model: MobileBrowserRootModel
    let privateBrowsing: MobilePrivateBrowsingSwitch

    var body: some View {
        Group {
            Button("New Tab", systemImage: "plus", action: model.openNewTabAndSearch)
                .disabled(model.selectedSpaceIsLocked)
            OrbitMobileRecentlyClosedMenu(model: model)
            OrbitMobilePrivateBrowsingButton(
                isPrivate: model.browser.isPrivateBrowsing, toggle: privateBrowsing.toggle)
            Button("Close All Tabs", systemImage: "xmark", role: .destructive, action: model.closeAllTabs)
                .disabled(model.selectedSpaceIsLocked)
            if !model.browser.spaceModels.isEmpty { Section("Spaces") { OrbitSpacePicker(model: model) } }
        }
        .labelStyle(.titleAndIcon)
    }
}

/// Hands over the view that stands where it is put, for UIKit to measure.
struct VersoAnchor: UIViewRepresentable {
    let attach: (UIView) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { attach(view) }
}
