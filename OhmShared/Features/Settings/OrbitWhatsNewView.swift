import SwiftUI

// MARK: - Types

/// One highlight of this release.
private struct WhatsNewCard: Identifiable {
    // MARK: - Static Variables

    private static let new: LocalizedStringResource = "New"
    private static let improved: LocalizedStringResource = "Improved"

    private static let macOnly: [WhatsNewCard] = [
        WhatsNewCard(
            symbol: "sidebar.leading", badge: improved, title: "A Sidebar That Peeks",
            summary: "Hide the sidebar, then rest the pointer at the window’s edge to bring it back over the page."),
        WhatsNewCard(
            symbol: "macwindow.on.rectangle", badge: improved, title: "Translucent Start Page",
            summary: "The Start Page and Private Browsing let what’s behind the window show through."),
    ]

    private static let everywhere: [WhatsNewCard] = [
        WhatsNewCard(
            symbol: "bubble.left.and.bubble.right", badge: new, title: "Side Chats and Auto-Resume",
            summary: "Type /btw to ask on the side. Interrupted chats on your Mac pick up where they left off.",
            needsAI: true),
        WhatsNewCard(
            symbol: "apple.intelligence", badge: new, title: "Agents on Your Device",
            summary: "Chat with Apple Intelligence without an account or API key. The chat stays on this device.",
            needsAI: true),
        WhatsNewCard(
            symbol: "key.horizontal", badge: new, title: "Bring Your Passwords",
            summary: "Import them from Apple Passwords or a CSV file."),
        WhatsNewCard(
            symbol: "macbook.and.iphone", badge: new, title: "Your Mac’s Screen, Anywhere",
            summary: "View your Mac’s desktop, a window, or a tab from your other devices."),
        WhatsNewCard(
            symbol: "bookmark", badge: improved, title: "Handoff Keeps Your Place",
            summary: "Continue a page or video on another Apple device right where you left off."),
        WhatsNewCard(
            symbol: "exclamationmark.bubble", badge: new, title: "Report a Problem",
            summary: "Write a short report in Ohm, and see everything in it before you share it."),
    ]

    // MARK: - Variables

    let symbol: String
    let badge: LocalizedStringResource
    let title: LocalizedStringResource
    let summary: LocalizedStringResource
    var needsAI = false

    var id: String { symbol }

    // MARK: - Actions - Access

    /// The highlights this device has, without Ask's where AI features are off.
    static func offered(showsAI: Bool) -> [WhatsNewCard] {
        #if os(macOS)
            let cards = macOnly + everywhere
        #else
            let cards = everywhere
        #endif
        return cards.filter { showsAI || !$0.needsAI }
    }
}

/// Lays a card out by how far behind the front one it is, or below zero, how far it has left to the side.
private struct WhatsNewCardPlacement: ViewModifier, Animatable {
    // MARK: - Static Variables

    static let visibleDepth: CGFloat = 3
    static let peek: CGFloat = 11

    // MARK: - Variables

    var depth: CGFloat
    let forward: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    nonisolated var animatableData: CGFloat {
        get { depth }
        set { depth = newValue }
    }

    private var behind: CGFloat { max(depth, 0) }
    private var gone: CGFloat { min(depth, 0) }

    /// A card leaving stays solid until it has cleared most of the one below.
    private var opacity: CGFloat { max(0, min(1, (1 + gone) * 3, Self.visibleDepth + 1 - behind)) }

    // MARK: - Body

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        content
            .background(OrbitGround.raised(for: colorScheme), in: shape)
            .overlay { shape.fill(.black.opacity(0.07 * behind)) }
            .overlay { shape.strokeBorder(.separator, lineWidth: 0.5) }
            .clipShape(shape)
            .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
            .scaleEffect(1 - 0.05 * behind, anchor: .top)
            .offset(x: gone * OrbitWhatsNewView.cardSize.width * 1.1 * forward, y: -Self.peek * behind)
            .opacity(opacity)
    }
}

/// A deck of what this release brings, with the cards still to come stacked behind the one in front.
struct OrbitWhatsNewView: View {
    // MARK: - Static Variables

    #if os(macOS)
        /// What a window needs to show the deck with room around it.
        static let windowHeight = cardSize.height + stackHeight + 80
    #else
        static let sheetHeight = cardSize.height + stackHeight + 120
    #endif

    fileprivate static let cardSize = CGSize(width: 340, height: 392)
    /// What the cards behind take above the front one.
    private static let stackHeight = WhatsNewCardPlacement.visibleDepth * WhatsNewCardPlacement.peek

    private static let margin: CGFloat = 20
    private static let controlsHeight: CGFloat = 64

    // MARK: - Variables

    let onDone: () -> Void

    @State private var cards = WhatsNewCard.offered(showsAI: OhmAIFeatures.shared.isEnabled)
    @State private var index = 0
    #if os(macOS)
        @State private var swipe: CGFloat = 0
        @State private var scrollMonitor: Any?
    #else
        @GestureState private var swipe: CGFloat = 0
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection

    private var isLast: Bool { index == cards.count - 1 }
    private var forward: CGFloat { layoutDirection == .rightToLeft ? -1 : 1 }

    /// The card in front, and between two while a swipe moves them. It gives a little past either end.
    private var position: CGFloat {
        let raw = CGFloat(index) - min(max(swipe * forward / Self.cardSize.width, -1), 1)
        let clamped = min(max(raw, 0), CGFloat(cards.count - 1))
        return clamped + (raw - clamped) / 4
    }

    // MARK: - Body

    var body: some View {
        ZStack(alignment: .bottom) {
            ForEach(Array(cards.enumerated()), id: \.element.id) { offset, card in
                face(of: card)
                    .accessibilityHidden(offset != index)
                    .modifier(WhatsNewCardPlacement(depth: CGFloat(offset) - position, forward: forward))
                    .zIndex(Double(-offset))
            }
            controls.zIndex(1)
        }
        .animation(swipe == 0 ? OhmMotion.resolved(OhmMotion.morph, reduceMotion: reduceMotion) : nil, value: position)
        .frame(maxWidth: Self.cardSize.width, maxHeight: Self.cardSize.height)
        .padding(.top, Self.stackHeight)
        .contentShape(.rect)
        .background { keys }
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape, onDone)
        #if os(macOS)
            .onAppear(perform: watchTrackpad)
            .onDisappear(perform: stopWatchingTrackpad)
        #else
            .simultaneousGesture(
                DragGesture()
                    .updating($swipe) { value, swipe, _ in swipe = Self.horizontal(value.translation) }
                    .onEnded { settle(Self.horizontal($0.predictedEndTranslation)) })
        #endif
    }

    private var controls: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                ForEach(cards.indices, id: \.self) { dot in
                    Circle()
                        .fill(dot == index ? AnyShapeStyle(.primary) : AnyShapeStyle(.quaternary))
                        .frame(width: 6, height: 6)
                }
            }
            .accessibilityElement()
            .accessibilityAddTraits(.isStaticText)
            .accessibilityLabel(Text("\(index + 1) of \(cards.count)"))
            Spacer()
            Button("Back", systemImage: "chevron.backward") { step(by: -1) }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.circle)
                .opacity(index == 0 ? 0 : 1)
                .disabled(index == 0)
                .accessibilityHidden(index == 0)
            Button(action: advance) {
                if isLast {
                    Text("Done")
                } else {
                    HStack(spacing: 4) {
                        Text("Next")
                        Image(systemName: "chevron.forward").imageScale(.small).foregroundStyle(.secondary)
                    }
                }
            }
            .buttonBorderShape(.capsule)
        }
        .buttonStyle(.bordered)
        #if os(macOS)
            .controlSize(.large)
        #endif
        .tint(.primary)
        .fontWeight(.medium)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .padding(.horizontal, Self.margin)
        .frame(height: Self.controlsHeight)
    }

    /// The deck's keys, on buttons of their own since one key each is all a visible button takes.
    private var keys: some View {
        Group {
            Button("Next", action: advance).keyboardShortcut(.return, modifiers: [])
            Button("Next") { step(by: forward > 0 ? 1 : -1) }.keyboardShortcut(.rightArrow, modifiers: [])
            Button("Back") { step(by: forward > 0 ? -1 : 1) }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("Done", action: onDone).keyboardShortcut(.escape, modifiers: [])
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: - Actions - Drawing

    private func face(of card: WhatsNewCard) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: card.symbol)
                .accessibilityHidden(true)
                .font(.system(size: 68, weight: .light))
                .symbolRenderingMode(.hierarchical)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.quinary, in: .rect)
            VStack(alignment: .leading, spacing: 6) {
                Text(card.badge)
                    .font(.caption.weight(.semibold)).textCase(.uppercase).kerning(0.5)
                    .foregroundStyle(.secondary)
                Text(card.title).font(.title2.bold())
                Text(card.summary).font(.body).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding([.top, .horizontal], Self.margin)
            .padding(.bottom, Self.controlsHeight)
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: - Actions - Paging

    private func advance() {
        if isLast { onDone() } else { step(by: 1) }
    }

    private func step(by change: Int) {
        let next = min(max(index + change, 0), cards.count - 1)
        guard next != index else { return }
        index = next
        AccessibilityNotification.Announcement(String(localized: cards[next].title)).post()
    }

    /// Ends a swipe of `distance` on the card it brought to the front.
    private func settle(_ distance: CGFloat) {
        guard abs(distance) > Self.cardSize.width / 4 else { return }
        step(by: distance * forward < 0 ? 1 : -1)
    }

    #if os(macOS)
        // MARK: - Actions - Trackpad

        private func watchTrackpad() {
            scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
                MainActor.assumeIsolated { follow(event) }
                return event
            }
        }

        private func stopWatchingTrackpad() {
            scrollMonitor.map(NSEvent.removeMonitor)
            scrollMonitor = nil
        }

        private func follow(_ event: NSEvent) {
            guard event.window?.isKeyWindow == true else { return }
            if event.phase == .changed, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
                swipe += event.scrollingDeltaX
            } else if event.phase == .ended || event.phase == .cancelled {
                settle(swipe)
                swipe = 0
            }
        }
    #else
        // MARK: - Actions - Search

        /// Whether Settings lists the deck for `query`.
        static func matchesSearch(_ query: String) -> Bool {
            let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
            return query.isEmpty
                || [String(localized: "What’s New"), "What's New", "release notes", "updates"]
                    .contains { $0.localizedStandardContains(query) }
        }

        // MARK: - Actions - Touch

        /// How far a drag went sideways, or nothing for one that pulls the sheet.
        private static func horizontal(_ translation: CGSize) -> CGFloat {
            abs(translation.width) > abs(translation.height) ? translation.width : 0
        }
    #endif
}

// MARK: - Presentation

/// Shows the deck over the blurred Settings window on the Mac, and in a sheet on iPhone and iPad.
private struct OrbitWhatsNewPresentation: ViewModifier {
    #if !os(macOS)
        /// The ground of a page, not of a sheet, which the system lifts in the dark to the very color of the cards.
        private static let ground = Color(
            uiColor: UIColor {
                OrbitMobileTokens.canvas.resolvedColor(
                    with: $0.modifyingTraits { $0.userInterfaceLevel = .base })
            })
    #endif

    @Binding var isPresented: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        #if os(macOS)
            content
                .disabled(isPresented)
                .accessibilityHidden(isPresented)
                .blur(radius: isPresented ? 10 : 0)
                .overlay {
                    ZStack {
                        if isPresented {
                            Button {
                                isPresented = false
                            } label: {
                                // The toolbar above isn't dimmed, so this begins softly under it.
                                Color.black.opacity(0.18).orbitScrollEdgeFade(top: 40, bottom: 0)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .focusable(false)
                            .accessibilityHidden(true)
                            .transition(.opacity)
                            OrbitWhatsNewView { isPresented = false }
                                .accessibilityAddTraits(.isModal)
                                .transition(OhmMotion.inPlaceTransition)
                        }
                    }
                }
                .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: isPresented)
        #else
            content.sheet(isPresented: $isPresented) {
                NavigationStack {
                    OrbitWhatsNewView { isPresented = false }
                        .padding(.horizontal, 24)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .navigationTitle("What’s New").navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(role: .close) { isPresented = false }
                                    .tint(.primary)
                            }
                        }
                }
                .presentationDetents([.height(OrbitWhatsNewView.sheetHeight), .large])
                // On glass, the cards' text would fade into it.
                .presentationBackground(Self.ground)
            }
        #endif
    }
}

extension View {
    func orbitWhatsNew(isPresented: Binding<Bool>) -> some View {
        modifier(OrbitWhatsNewPresentation(isPresented: isPresented))
    }
}
