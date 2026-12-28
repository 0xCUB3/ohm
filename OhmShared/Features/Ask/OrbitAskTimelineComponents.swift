import Foundation
import SwiftUI

// MARK: - Types

struct OrbitAskHandoffEndpoint: Equatable, Sendable {
    let providerID: String?
    let label: String
    var deviceSymbol: String?
}

// MARK: - Context Handoff Row

/// Inline context handoff divider (`⇄ Context handoff [Icon] Model → [Icon] Model`).
struct OrbitAskHandoffRow: View {
    // MARK: - Static Variables

    private static let vendorPrefixRegex = try? NSRegularExpression(
        pattern: #"^(?:anthropic|openai|google)[\s/]+"#, options: [.caseInsensitive])
    private static var conciseLabelCache: [String: String] = [:]

    // MARK: - Variables

    let from: OrbitAskHandoffEndpoint
    let to: OrbitAskHandoffEndpoint
    var isPending = false

    private var isDeviceMove: Bool { from.deviceSymbol != nil || to.deviceSymbol != nil }
    private var isModelOnlyChange: Bool {
        !isDeviceMove && Self.normalizedID(from.providerID) == Self.normalizedID(to.providerID)
    }
    private var handoffLabel: LocalizedStringKey {
        isDeviceMove ? (isPending ? "Moving chat" : "Chat moved") : (isPending ? "Switching agents" : "Switched agents")
    }

    // MARK: - Body

    var body: some View {
        Group { if isModelOnlyChange { modelChangeNote } else { handoffRow } }
            .frame(maxWidth: .infinity, alignment: .leading).opacity(isPending ? 0.78 : 1)
            .help(Text(verbatim: "\(from.label) → \(to.label)"))
    }

    // MARK: - Actions - Transitions

    @MainActor
    static func transition(
        from prevTurn: BrowserAskTurn, to nextTurn: BrowserAskTurn, fallbackProviderID: String?, ask: AskSessionStore
    ) -> Self? {
        transition(
            from: prevTurn, toProviderID: nextTurn.providerID, modelID: nextTurn.modelID,
            modelTitle: nextTurn.modelTitle, host: nextTurn.host, fallbackProviderID: fallbackProviderID, ask: ask)
    }

    @MainActor
    static func pendingTransition(for thread: BrowserAskThread, ask: AskSessionStore) -> Self? {
        guard !thread.turns.isEmpty, !thread.isRunning, let lastTurn = thread.turns.last else { return nil }
        let (providerID, modelID, _) = ask.selection(of: thread)
        let provider = ask.provider(providerID, for: thread.hostDeviceID)
        let modelTitle = provider?.models.first(where: { $0.id == modelID })?.title ?? provider?.defaultModel?.title
        var row = transition(
            from: lastTurn, toProviderID: providerID, modelID: modelID, modelTitle: modelTitle,
            host: .init(deviceID: thread.hostDeviceID), fallbackProviderID: providerID, ask: ask)
        row?.isPending = true
        return row
    }

    @MainActor
    private static func transition(
        from prevTurn: BrowserAskTurn, toProviderID: String?, modelID: String?, modelTitle: String?,
        host: BrowserAskTurn.Host?, fallbackProviderID: String?, ask: AskSessionStore
    ) -> Self? {
        let (prevPID, nextPID) = (normalizedID(prevTurn.providerID), normalizedID(toProviderID))
        let (prevMID, nextMID) = (normalizedID(prevTurn.modelID), normalizedID(modelID))
        let providerChanged = prevPID != nil && nextPID != nil && prevPID != nextPID
        let modelChanged = prevMID != nil && nextMID != nil && prevMID != nextMID
        if let previous = prevTurn.host, let next = host, previous != next {
            let showModel = providerChanged || modelChanged
            return Self(
                from: deviceEndpoint(previous, model: showModel ? prevTurn.modelTitle ?? prevMID : nil, ask: ask),
                to: deviceEndpoint(next, model: showModel ? modelTitle ?? nextMID : nil, ask: ask))
        }
        guard providerChanged || modelChanged else { return nil }
        return Self(
            from: endpoint(
                providerID: prevTurn.providerID ?? fallbackProviderID, modelID: prevMID,
                modelTitle: prevTurn.modelTitle,
                ask: ask),
            to: endpoint(
                providerID: toProviderID ?? fallbackProviderID, modelID: nextMID, modelTitle: modelTitle, ask: ask))
    }

    @MainActor
    private static func deviceEndpoint(
        _ host: BrowserAskTurn.Host, model: String?, ask: AskSessionStore
    ) -> OrbitAskHandoffEndpoint {
        let device = ask.hosts.first { $0.id == host.deviceID }
        let name = device?.name ?? String(localized: host.deviceID == nil ? "This Mac" : "Linked Mac")
        return .init(
            providerID: nil, label: model.map { "\(name) · \(conciseModelLabel($0))" } ?? name,
            deviceSymbol: device?.symbol ?? "desktopcomputer")
    }

    @MainActor
    private static func endpoint(
        providerID: String?, modelID: String?, modelTitle: String?, ask: AskSessionStore
    ) -> OrbitAskHandoffEndpoint {
        let provider = ask.provider(providerID)
        let trimmed = modelTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let match =
            modelID.flatMap { id in provider?.models.first(where: { normalizedID($0.id) == id })?.title }
            ?? trimmed.flatMap { raw in
                provider?.models.first(where: { normalizedID($0.id) == normalizedID(raw) })?.title
                    ?? (raw.isEmpty ? nil : raw)
            } ?? modelID
        return .init(
            providerID: providerID,
            label: conciseModelLabel(match ?? provider?.title ?? providerID ?? String(localized: "Model")))
    }

    /// Strips redundant vendor prefixes while keeping family and version names.
    static func conciseModelLabel(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let regex = vendorPrefixRegex else { return trimmed }
        if let cached = conciseLabelCache[trimmed] { return cached }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        let stripped = regex.stringByReplacingMatches(in: trimmed, options: [], range: range, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let result = stripped.isEmpty ? trimmed : stripped
        if conciseLabelCache.count >= 64 { conciseLabelCache.removeAll(keepingCapacity: true) }
        conciseLabelCache[trimmed] = result
        return result
    }

    private static func normalizedID(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed.lowercased()
    }

    // MARK: - Actions - Rendering

    private var handoffRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.left.arrow.right").font(.orbitAsk(13, iOS: .footnote))
                .foregroundStyle(.tertiary).frame(width: 20, alignment: .center)
            Text(handoffLabel).font(.orbitAsk(12.5, iOS: .footnote)).foregroundStyle(.secondary).lineLimit(1)
            endpointChip(from)
            arrow(size: 10)
            endpointChip(to)
            Spacer(minLength: 0)
        }
        .frame(minHeight: 24).padding(.vertical, 4)
    }

    private var modelChangeNote: some View {
        HStack(spacing: 5) {
            OrbitProviderIcon(providerID: to.providerID, size: 12)
            Text(verbatim: from.label).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
            arrow(size: 9.5)
            Text(verbatim: to.label).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .font(.orbitAsk(12, iOS: .caption)).frame(minHeight: 20).padding(.vertical, 2)
    }

    private func arrow(size: CGFloat) -> some View {
        Image(systemName: "arrow.right").font(.orbitAsk(size, iOS: .caption2)).foregroundStyle(.tertiary)
    }

    private func endpointChip(_ endpoint: OrbitAskHandoffEndpoint) -> some View {
        HStack(spacing: 4) {
            if let symbol = endpoint.deviceSymbol {
                Image(systemName: symbol).font(.orbitAsk(12, iOS: .caption)).foregroundStyle(.tertiary)
            } else {
                OrbitProviderIcon(providerID: endpoint.providerID, size: 13)
            }
            Text(verbatim: endpoint.label).font(.orbitAsk(12.5, iOS: .footnote))
                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
    }
}

// MARK: - Event Divider

/// Something that happened to the chat itself, such as a compaction or a wake, between two full-width hairlines.
struct OrbitAskEventDivider: View {
    // MARK: - Variables

    let label: String
    var symbol: String?
    var isActive = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // MARK: - Body

    var body: some View {
        HStack(spacing: 8) {
            line
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).imageScale(.small) }
                if isActive {
                    OrbitActivityShimmer(reduceMotion: reduceMotion) { Text(verbatim: label) }
                } else {
                    Text(verbatim: label)
                }
            }
            .font(.orbitAsk(11, weight: .medium, iOS: .caption2))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .layoutPriority(1)
            line
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Actions - Subviews

    private var line: some View {
        VStack { Divider() }.frame(minWidth: 16).accessibilityHidden(true)
    }
}

// MARK: - Activity Shimmer & Thinking Pulse

/// Left-to-right foreground highlight shimmer for active thinking and tool rows.
struct OrbitActivityShimmer<Content: View>: View {
    // MARK: - Variables

    let reduceMotion: Bool
    @ViewBuilder let content: () -> Content

    // MARK: - Body

    var body: some View {
        if reduceMotion {
            content().foregroundStyle(Color.primary.opacity(0.82))
        } else {
            content().foregroundStyle(.secondary).overlay {
                OrbitActivityBand(content: content().foregroundStyle(.primary)).accessibilityHidden(true)
            }
        }
    }
}

/// Shared Core Animation sweep backing both AppKit and UIKit shimmer hosts.
private struct OrbitActivityBandRoot<Content: View>: View {
    let content: Content
    let environment: EnvironmentValues

    var body: some View {
        content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).environment(\.self, environment)
    }

    static func sweep(band: CAGradientLayer, on layer: CALayer?, size: CGSize, keepOnCompletion: Bool) {
        guard size.width > 0 else { return }
        if band.colors == nil {
            let clear = CGColor(gray: 0, alpha: 0)
            let opaque = CGColor(gray: 0, alpha: 1)
            band.colors = [clear, opaque, clear]
            (band.startPoint, band.endPoint) = (CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5))
        }
        let width = max(48, size.width * 0.38)
        band.frame = CGRect(x: -width, y: 0, width: width, height: size.height)
        if layer?.mask !== band { layer?.mask = band }
        let move = CABasicAnimation(keyPath: "position.x")
        (move.fromValue, move.toValue) = (-0.45 * (size.width + width), 1.15 * (size.width + width))
        (move.duration, move.repeatCount) = (2, .infinity)
        if keepOnCompletion { move.isRemovedOnCompletion = false }
        band.add(move, forKey: "sweep")
    }
}

#if os(macOS)
    private struct OrbitActivityBand<Content: View>: NSViewRepresentable {
        let content: Content

        final class Host: NSHostingView<OrbitActivityBandRoot<Content>> {
            private let band = CAGradientLayer()
            override func hitTest(_ point: NSPoint) -> NSView? { nil }
            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                NotificationCenter.default.removeObserver(
                    self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
                guard let window else {
                    band.removeAnimation(forKey: "sweep")
                    return
                }
                NotificationCenter.default.addObserver(
                    self, selector: #selector(occlusionChanged), name: NSWindow.didChangeOcclusionStateNotification,
                    object: window)
                sweep()
            }
            override func setFrameSize(_ size: NSSize) {
                let isNew = size != frame.size
                super.setFrameSize(size)
                if isNew { sweep() }
            }
            @objc private func occlusionChanged() { sweep() }
            private func sweep() {
                guard let window, window.occlusionState.contains(.visible), !window.isMiniaturized, bounds.width > 0
                else {
                    band.removeAnimation(forKey: "sweep")
                    return
                }
                guard band.animation(forKey: "sweep") == nil || band.frame.height != bounds.height else { return }
                wantsLayer = true
                OrbitActivityBandRoot<Content>.sweep(band: band, on: layer, size: bounds.size, keepOnCompletion: false)
            }
        }

        func makeNSView(context: Context) -> Host {
            Host(rootView: OrbitActivityBandRoot(content: content, environment: context.environment))
        }
        func updateNSView(_ view: Host, context: Context) {
            view.rootView = OrbitActivityBandRoot(content: content, environment: context.environment)
        }
    }
#else
    private struct OrbitActivityBand<Content: View>: UIViewRepresentable {
        let content: Content

        final class Host: UIView {
            private let hosting: UIHostingController<OrbitActivityBandRoot<Content>>
            private let band = CAGradientLayer()
            private var lastWidth: CGFloat = 0

            init(rootView: OrbitActivityBandRoot<Content>) {
                hosting = UIHostingController(rootView: rootView)
                hosting.safeAreaRegions = []
                super.init(frame: .zero)
                isUserInteractionEnabled = false
                backgroundColor = .clear
                hosting.view.backgroundColor = .clear
                hosting.view.isUserInteractionEnabled = false
                addSubview(hosting.view)
            }

            @available(*, unavailable)
            required init?(coder: NSCoder) { nil }

            func update(_ rootView: OrbitActivityBandRoot<Content>) { hosting.rootView = rootView }

            override func didMoveToWindow() {
                super.didMoveToWindow()
                if window != nil { sweep() } else { band.removeAnimation(forKey: "sweep") }
            }

            override func layoutSubviews() {
                super.layoutSubviews()
                hosting.view.frame = bounds
                if bounds.width != lastWidth || band.frame.height != bounds.height {
                    lastWidth = bounds.width
                    sweep()
                }
            }

            private func sweep() {
                guard window != nil else { return }
                OrbitActivityBandRoot<Content>.sweep(band: band, on: layer, size: bounds.size, keepOnCompletion: true)
            }
        }

        func makeUIView(context: Context) -> Host {
            Host(rootView: OrbitActivityBandRoot(content: content, environment: context.environment))
        }
        func updateUIView(_ view: Host, context: Context) {
            view.update(OrbitActivityBandRoot(content: content, environment: context.environment))
        }
    }
#endif

// MARK: - User Bubble Width Layout

/// Caps a single trailing-aligned bubble to a fraction of row width without stretching short messages.
struct OrbitAskUserBubbleWidthLayout: Layout {
    private let fraction: CGFloat = 0.8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let childSize = subview.sizeThatFits(
            ProposedViewSize(width: proposal.width.map { max(0, $0 * fraction) }, height: proposal.height))
        return CGSize(width: proposal.width ?? childSize.width, height: childSize.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        let childSize = subview.sizeThatFits(ProposedViewSize(width: max(0, bounds.width * fraction), height: nil))
        subview.place(
            at: CGPoint(x: bounds.maxX - childSize.width, y: bounds.minY), anchor: .topLeading,
            proposal: ProposedViewSize(width: childSize.width, height: childSize.height))
    }
}

// MARK: - Queued Follow-Ups Strip

/// Messages waiting behind the running turn, draggable to reorder and dimmed while paused.
struct OrbitAskQueuedFollowUpsStrip: View {
    // MARK: - Static Variables

    private static let spacing: CGFloat = 6

    // MARK: - Variables

    let ask: AskSessionStore
    let threadID: UUID
    let canInteract: () -> Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var heights: [UUID: CGFloat] = [:]
    @State private var dragged: (id: UUID, offset: CGFloat)?

    // MARK: - Body

    var body: some View {
        let items = ask.visibleQueuedFollowUps(in: threadID)
        if canInteract(), !items.isEmpty {
            let thread = ask.thread(threadID)
            let isPaused = thread?.isQueuePaused == true
            let isBlocked = ask.sendBlocker(in: thread) != nil
            let isRunning = thread?.isRunning == true
            let place = landing(in: items)
            VStack(alignment: .trailing, spacing: Self.spacing) {
                if isPaused {
                    HStack(spacing: 8) {
                        Text("Queue paused").foregroundStyle(.secondary)
                        Button("Resume", systemImage: "play.fill") {
                            if canInteract() { ask.resumeQueue(in: threadID) }
                        }
                        .buttonStyle(.bordered).controlSize(.small).disabled(isBlocked)
                    }
                    .font(.subheadline)
                }
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    QueuedFollowUpRow(
                        item: item, ask: ask, threadID: threadID, canInteract: canInteract,
                        isFirst: index == 0, isBlocked: isBlocked, isRunning: isRunning,
                        moveUp: index > 0 ? { move(item.id, to: items[index - 1].id) } : nil,
                        moveDown: index < items.count - 1 ? { move(item.id, to: items[index + 1].id) } : nil
                    )
                    .opacity(isPaused ? 0.55 : 1)
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.height
                    } action: {
                        heights[item.id] = $0
                    }
                    .offset(y: offset(of: index, place: place))
                    .zIndex(dragged?.id == item.id ? 1 : 0)
                    .gesture(reorder(item.id, in: items), including: items.count > 1 ? .all : .subviews)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing).id(threadID)
        }
    }

    // MARK: - Actions - Reordering

    private func animate(_ body: () -> Void) { withAnimation(reduceMotion ? nil : .snappy(duration: 0.2), body) }

    private func reorder(_ id: UUID, in items: [QueuedAskFollowUp]) -> some Gesture {
        let drag = DragGesture(minimumDistance: 4, coordinateSpace: .global)
        #if os(iOS)
            return LongPressGesture(minimumDuration: 0.25).sequenced(before: drag)
                .onChanged {
                    if case .second(_, let value?) = $0 { animate { dragged = (id, value.translation.height) } }
                }
                .onEnded { _ in drop(in: items) }
        #else
            return drag.onChanged { value in animate { dragged = (id, value.translation.height) } }
                .onEnded { _ in drop(in: items) }
        #endif
    }

    private func drop(in items: [QueuedAskFollowUp]) {
        guard let dragged, let place = landing(in: items) else {
            self.dragged = nil
            return
        }
        animate {
            if canInteract() { ask.moveQueuedFollowUp(dragged.id, to: items[place.to].id, in: threadID) }
            self.dragged = nil
        }
    }

    private func move(_ id: UUID, to targetID: UUID) {
        if canInteract() { animate { ask.moveQueuedFollowUp(id, to: targetID, in: threadID) } }
    }

    private func landing(in items: [QueuedAskFollowUp]) -> (from: Int, to: Int)? {
        guard let dragged, let from = items.firstIndex(where: { $0.id == dragged.id }) else { return nil }
        var (to, left) = (from, abs(dragged.offset))
        let step = dragged.offset < 0 ? -1 : 1
        while items.indices.contains(to + step) {
            let room = (heights[items[to + step].id] ?? 0) + Self.spacing
            guard left > room / 2 else { break }
            left -= room
            to += step
        }
        return (from, to)
    }

    private func offset(of index: Int, place: (from: Int, to: Int)?) -> CGFloat {
        guard let dragged, let place else { return 0 }
        if index == place.from { return dragged.offset }
        let room = (heights[dragged.id] ?? 0) + Self.spacing
        if index > place.from, index <= place.to { return -room }
        return index < place.from && index >= place.to ? room : 0
    }
}

private struct QueuedFollowUpRow: View {
    // MARK: - Variables

    let item: QueuedAskFollowUp
    let ask: AskSessionStore
    let threadID: UUID
    let canInteract: () -> Bool
    let isFirst: Bool
    let isBlocked: Bool
    let isRunning: Bool
    let moveUp: (() -> Void)?
    let moveDown: (() -> Void)?
    @State private var edit: String?
    @State private var isHovered = false
    @FocusState private var isEditing: Bool

    // MARK: - Body

    var body: some View {
        OrbitAskUserBubbleWidthLayout {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(item.page?.names ?? [], id: \.self) { contextLabel($0, symbol: "doc.text") }
                ForEach(item.page?.quotes ?? []) { contextLabel($0.label, symbol: "text.quote") }
                ForEach(item.attachments) { contextLabel($0.filename, symbol: $0.symbolName) }
                if edit != nil {
                    TextField("Edit follow-up", text: Binding(get: { edit ?? "" }, set: { edit = $0 }), axis: .vertical)
                        .textFieldStyle(.plain).font(.orbitAsk(14, iOS: .subheadline)).lineLimit(1...5)
                        .focused($isEditing).onAppear { isEditing = true }.onSubmit(save)
                        #if os(macOS)
                            .onExitCommand { edit = nil }
                        #endif
                    HStack {
                        Spacer(minLength: 0)
                        Button("Cancel") { edit = nil }
                        Button("Save", action: save).disabled(
                            item.page?.quotes == nil && item.attachments.isEmpty
                                && (edit ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .controlSize(.small)
                } else if !item.prompt.isEmpty {
                    Text(verbatim: item.prompt).font(.orbitAsk(14, iOS: .subheadline))
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if edit == nil { HStack(spacing: 2) { actions } }
            }
            .padding(12)
            .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .contextMenu {
                if edit == nil {
                    Group {
                        Button("Edit", systemImage: "pencil", action: startEditing)
                        Button("Remove", systemImage: "xmark", action: remove)
                        if moveUp != nil || moveDown != nil { Divider() }
                        if let moveUp { Button("Move Up", systemImage: "arrow.up", action: moveUp) }
                        if let moveDown { Button("Move Down", systemImage: "arrow.down", action: moveDown) }
                    }
                    .labelStyle(.titleAndIcon)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    // MARK: - Actions

    private func startEditing() { if canInteract() { edit = item.prompt } }

    private func remove() { if canInteract() { ask.removeQueuedFollowUp(item.id, in: threadID) } }

    private func save() {
        if let edit, canInteract(), ask.editQueuedFollowUp(item.id, in: threadID, prompt: edit) { self.edit = nil }
    }

    private func sendNow() {
        if canInteract(), ask.sendBlocker(in: ask.thread(threadID)) == nil {
            _ = ask.sendQueuedFollowUp(item.id, in: threadID)
        }
    }

    // MARK: - Actions - Subviews

    @ViewBuilder
    private var actions: some View {
        Button(action: sendNow) {
            HStack(spacing: 4) {
                Text("Send Now")
                #if os(macOS)
                    if isFirst { Text(verbatim: "⌃↩").foregroundStyle(.secondary) }
                #endif
            }
        }
        .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small).fixedSize().disabled(isBlocked)
        .keyboardShortcut(isFirst ? KeyboardShortcut(.return, modifiers: .control) : nil)
        .background {
            if isFirst, !isBlocked {
                Button("", action: sendNow).keyboardShortcut(.return, modifiers: [.command, .shift])
                    .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .help(
            isFirst
                ? (isRunning ? "Send now and redirect the reply (⌃↩ or ⌘⇧↩)" : "Send now (⌃↩ or ⌘⇧↩)")
                : (isRunning ? "Send now and redirect the reply" : "Send now"))
        Group {
            iconButton("Edit", symbol: "pencil", action: startEditing)
            iconButton("Remove", symbol: "xmark", action: remove)
        }
        .orbitAskShownOnHover(isHovered)
    }

    private func iconButton(_ title: LocalizedStringKey, symbol: String, action: @escaping () -> Void) -> some View {
        #if os(iOS)
            let size: CGFloat = 36
        #else
            let size: CGFloat = 24
        #endif
        return Button(action: action) {
            Label(title, systemImage: symbol).labelStyle(.iconOnly).frame(width: size, height: size)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless).help(title)
    }

    private func contextLabel(_ title: String, symbol: String) -> some View {
        Label {
            Text(verbatim: title).lineLimit(1).truncationMode(.middle)
        } icon: {
            Image(systemName: symbol).foregroundStyle(.tertiary)
        }
        .font(.orbitAsk(11.5, iOS: .caption)).foregroundStyle(.secondary)
        .padding(.horizontal, 8).padding(.vertical, 3).background(.quaternary, in: Capsule())
    }
}

// MARK: - Hover

extension View {
    /// Shows a message's or card's buttons on the Mac only while the pointer is over it, keeping their place.
    /// VoiceOver finds them either way, and touch always shows them.
    func orbitAskShownOnHover(_ isHovered: Bool) -> some View {
        #if os(macOS)
            opacity(isHovered ? 1 : 0.001).animation(OhmMotion.hoverFade, value: isHovered)
        #else
            self
        #endif
    }
}

// MARK: - Font

extension Font {
    /// Ask's quieter text: a fixed size on Mac, and a Dynamic Type text style on iOS and iPadOS.
    static func orbitAsk(
        _ size: CGFloat, weight: Weight = .regular, design: Design = .default, iOS textStyle: TextStyle
    ) -> Font {
        #if os(iOS)
            let base = Font.system(textStyle, design: design)
            return weight == .regular ? base : base.weight(weight)
        #else
            return .system(size: size, weight: weight, design: design)
        #endif
    }
}
