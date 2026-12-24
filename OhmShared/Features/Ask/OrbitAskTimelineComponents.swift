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
        pattern: #"^(?:anthropic|openai|google)[\s/]+"#,
        options: [.caseInsensitive]
    )

    // MARK: - Variables

    let from: OrbitAskHandoffEndpoint
    let to: OrbitAskHandoffEndpoint
    var isPending = false

    var body: some View {
        Group {
            if isModelOnlyChange {
                modelChangeNote
            } else {
                handoffRow
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(isPending ? 0.78 : 1)
        .help(Text(verbatim: "\(from.label) → \(to.label)"))
    }

    private var isDeviceMove: Bool {
        from.deviceSymbol != nil || to.deviceSymbol != nil
    }

    private var isModelOnlyChange: Bool {
        !isDeviceMove && Self.normalizedID(from.providerID) == Self.normalizedID(to.providerID)
    }

    private var handoffLabel: LocalizedStringKey {
        if isDeviceMove {
            return isPending ? "Moving chat" : "Chat moved"
        }
        return isPending ? "Switching agents" : "Switched agents"
    }

    // MARK: - Actions - Transitions

    @MainActor
    static func transition(
        from prevTurn: BrowserAskTurn,
        to nextTurn: BrowserAskTurn,
        fallbackProviderID: String?,
        ask: AskSessionStore
    ) -> Self? {
        let prevPID = normalizedID(prevTurn.providerID)
        let nextPID = normalizedID(nextTurn.providerID)
        let providerChanged = prevPID != nil && nextPID != nil && prevPID != nextPID

        let prevMID = normalizedID(prevTurn.modelID)
        let nextMID = normalizedID(nextTurn.modelID)
        let modelChanged = prevMID != nil && nextMID != nil && prevMID != nextMID
        if let previous = prevTurn.host, let next = nextTurn.host, previous != next {
            let includeModel = providerChanged || modelChanged
            return Self(
                from: deviceEndpoint(previous, model: includeModel ? prevTurn.modelTitle ?? prevMID : nil, ask: ask),
                to: deviceEndpoint(next, model: includeModel ? nextTurn.modelTitle ?? nextMID : nil, ask: ask)
            )
        }
        guard providerChanged || modelChanged else { return nil }

        let resolvedPrevPID = prevTurn.providerID ?? fallbackProviderID
        let resolvedNextPID = nextTurn.providerID ?? fallbackProviderID
        return Self(
            from: endpoint(providerID: resolvedPrevPID, modelID: prevMID, modelTitle: prevTurn.modelTitle, ask: ask),
            to: endpoint(providerID: resolvedNextPID, modelID: nextMID, modelTitle: nextTurn.modelTitle, ask: ask)
        )
    }

    @MainActor
    static func pendingTransition(for thread: BrowserAskThread, ask: AskSessionStore) -> Self? {
        guard !thread.turns.isEmpty, !thread.isRunning, let lastTurn = thread.turns.last else { return nil }
        let (providerID, modelID, _) = ask.selection(of: thread)
        let provider = ask.provider(providerID, for: thread.hostDeviceID)
        let selected = BrowserAskTurn(
            id: lastTurn.id, prompt: "", providerID: providerID, modelID: modelID,
            modelTitle: provider?.models.first(where: { $0.id == modelID })?.title ?? provider?.defaultModel?.title,
            host: .init(deviceID: thread.hostDeviceID))
        var row = transition(from: lastTurn, to: selected, fallbackProviderID: providerID, ask: ask)
        row?.isPending = true
        return row
    }

    @MainActor
    private static func deviceEndpoint(_ host: BrowserAskTurn.Host, model: String?, ask: AskSessionStore)
        -> OrbitAskHandoffEndpoint
    {
        let device = ask.hosts.first { $0.id == host.deviceID }
        let name =
            device?.name ?? (host.deviceID == nil ? String(localized: "This Mac") : String(localized: "Linked Mac"))
        return OrbitAskHandoffEndpoint(
            providerID: nil,
            label: model.map { name + " · " + conciseModelLabel($0) } ?? name,
            deviceSymbol: device?.symbol ?? "desktopcomputer")
    }

    @MainActor
    private static func endpoint(providerID: String?, modelID: String?, modelTitle: String?, ask: AskSessionStore)
        -> OrbitAskHandoffEndpoint
    {
        let provider = ask.provider(providerID)
        let trimmedTitle = modelTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let matchedTitle =
            modelID.flatMap { id in provider?.models.first(where: { normalizedID($0.id) == id })?.title }
            ?? trimmedTitle.flatMap { raw in
                provider?.models.first(where: { normalizedID($0.id) == normalizedID(raw) })?.title
                    ?? (raw.isEmpty ? nil : raw)
            }
            ?? modelID
        let fallback = provider?.title ?? providerID ?? String(localized: "Model")
        return OrbitAskHandoffEndpoint(
            providerID: providerID,
            label: conciseModelLabel(matchedTitle ?? fallback)
        )
    }

    /// Strips only redundant vendor prefixes (`OpenAI `, `Google `, `Anthropic `)
    /// while preserving full family and version names (e.g. `GPT-5.2`, `Gemini 3 Pro`, `Claude Opus 5.5`).
    static func conciseModelLabel(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let regex = vendorPrefixRegex else { return trimmed }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        let stripped = regex.stringByReplacingMatches(in: trimmed, options: [], range: range, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? trimmed : stripped
    }

    private static func normalizedID(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed.lowercased()
    }

    // MARK: - Actions - Rendering

    private var handoffRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.left.arrow.right")
                .font(.orbitAsk(13, iOS: .footnote))
                .foregroundStyle(.tertiary)
                .frame(width: 20, alignment: .center)

            Text(handoffLabel)
                .font(.orbitAsk(12.5, iOS: .footnote))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            endpointChip(from)

            Image(systemName: "arrow.right")
                .font(.orbitAsk(10, iOS: .caption2))
                .foregroundStyle(.tertiary)

            endpointChip(to)

            Spacer(minLength: 0)
        }
        .frame(minHeight: 24)
        .padding(.vertical, 4)
    }

    private var modelChangeNote: some View {
        HStack(spacing: 5) {
            OrbitProviderIcon(providerID: to.providerID, size: 12)
            Text(verbatim: from.label)
                .font(.orbitAsk(12, iOS: .caption))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
            Image(systemName: "arrow.right")
                .font(.orbitAsk(9.5, iOS: .caption2))
                .foregroundStyle(.tertiary)
            Text(verbatim: to.label)
                .font(.orbitAsk(12, iOS: .caption))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .frame(minHeight: 20)
        .padding(.vertical, 2)
    }

    private func endpointChip(_ endpoint: OrbitAskHandoffEndpoint) -> some View {
        HStack(spacing: 4) {
            if let symbol = endpoint.deviceSymbol {
                Image(systemName: symbol)
                    .font(.orbitAsk(12, iOS: .caption))
                    .foregroundStyle(.tertiary)
            } else {
                OrbitProviderIcon(providerID: endpoint.providerID, size: 13)
            }
            Text(verbatim: endpoint.label)
                .font(.orbitAsk(12.5, iOS: .footnote))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

// MARK: - Steer Eyebrow

/// Quiet right-aligned indicator shown above user bubbles that steered an active turn.
struct OrbitAskSteerEyebrow: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.turn.down.right")
                .font(.orbitAsk(10, weight: .medium, iOS: .caption2))
            Text("Steer")
                .font(.orbitAsk(11, weight: .medium, iOS: .caption2))
        }
        .foregroundStyle(.secondary)
    }
}

// MARK: - Activity Shimmer & Thinking Pulse

/// Left-to-right foreground highlight shimmer for active thinking and tool rows.
struct OrbitActivityShimmer<Content: View>: View {
    // MARK: - Static Variables

    /// Where the band's middle starts and ends, in parts of its way, and how long that takes.
    fileprivate static var way: (from: CGFloat, to: CGFloat, seconds: Double) { (-0.45, 1.15, 2) }

    // MARK: - Variables

    let reduceMotion: Bool
    @ViewBuilder let content: () -> Content

    // MARK: - Body

    var body: some View {
        if reduceMotion {
            content().foregroundStyle(Color.primary.opacity(0.82))
        } else {
            content()
                .foregroundStyle(.secondary)
                .overlay {
                    let bright = content().foregroundStyle(.primary)
                    Group {
                        #if os(macOS)
                            OrbitActivityBand(content: bright)
                        #else
                            OrbitActivityBand(way: Self.way) { bright }
                        #endif
                    }
                    .accessibilityHidden(true)
                }
        }
    }

    fileprivate static func width(in room: CGFloat) -> CGFloat { max(48, room * 0.38) }
}

#if os(macOS)
    /// What the band lights up. The system moves it, so an agent that thinks for minutes takes none of the app's time.
    private struct OrbitActivityBand<Content: View>: NSViewRepresentable {
        let content: Content

        /// The content as it looks where it is, which a view of its own wouldn't know.
        struct Root: View {
            let content: Content
            let environment: EnvironmentValues

            var body: some View {
                content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .environment(\.self, environment)
            }
        }

        final class Host: NSHostingView<Root> {
            private let band = CAGradientLayer()

            override func hitTest(_ point: NSPoint) -> NSView? { nil }

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                sweep()
            }

            override func setFrameSize(_ size: NSSize) {
                let isNew = size != frame.size
                super.setFrameSize(size)
                if isNew { sweep() }
            }

            /// Starts over, as the layer forgets its animations outside a window.
            private func sweep() {
                guard window != nil, bounds.width > 0 else { return }
                wantsLayer = true
                let (width, way) = (
                    OrbitActivityShimmer<Content>.width(in: bounds.width), OrbitActivityShimmer<Content>.way
                )
                band.colors = [CGColor.clear, CGColor.black, CGColor.clear]
                (band.startPoint, band.endPoint) = (CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5))
                band.frame = CGRect(x: -width, y: 0, width: width, height: bounds.height)
                layer?.mask = band
                let move = CABasicAnimation(keyPath: "position.x")
                (move.fromValue, move.toValue) = (way.from * (bounds.width + width), way.to * (bounds.width + width))
                (move.duration, move.repeatCount) = (way.seconds, .infinity)
                band.add(move, forKey: "sweep")
            }
        }

        func makeNSView(context: Context) -> Host {
            Host(rootView: Root(content: content, environment: context.environment))
        }
        func updateNSView(_ view: Host, context: Context) {
            view.rootView = Root(content: content, environment: context.environment)
        }
    }
#else
    private struct OrbitActivityBand<Content: View>: View {
        let way: (from: CGFloat, to: CGFloat, seconds: Double)
        @ViewBuilder let content: Content

        @State private var isThere = false

        var body: some View {
            content
                .mask {
                    GeometryReader { room in
                        let width = OrbitActivityShimmer<Content>.width(in: room.size.width)
                        LinearGradient(colors: [.clear, .white, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: width)
                            .offset(x: (isThere ? way.to : way.from) * (room.size.width + width) - width * 0.5)
                    }
                }
                .onAppear {
                    withAnimation(.linear(duration: way.seconds).repeatForever(autoreverses: false)) { isThere = true }
                }
        }
    }
#endif

// MARK: - User Bubble Width Layout

/// Caps a single trailing-aligned bubble to a fraction of the available row width
/// without stretching shorter messages.
struct OrbitAskUserBubbleWidthLayout: Layout {
    // MARK: - Variables

    private let fraction: CGFloat = 0.8

    // MARK: - Actions - Layout

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let maxWidth = proposal.width.map { max(0, $0 * fraction) }
        let childSize = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: proposal.height))
        return CGSize(width: proposal.width ?? childSize.width, height: childSize.height)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard let subview = subviews.first else { return }
        let maxWidth = max(0, bounds.width * fraction)
        let childSize = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
        subview.place(
            at: CGPoint(x: bounds.maxX - childSize.width, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: childSize.width, height: childSize.height)
        )
    }
}

// MARK: - Queued Follow-Ups Strip

/// The messages waiting behind the running turn, first to go first. They drag into another order as reminders do,
/// and wait dimmed for Resume once the person stops.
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
        let isPaused = ask.thread(threadID)?.isQueuePaused == true
        if canInteract(), !items.isEmpty {
            VStack(alignment: .trailing, spacing: Self.spacing) {
                if isPaused {
                    HStack(spacing: 8) {
                        Text("Queue paused").foregroundStyle(.secondary)
                        Button("Resume", systemImage: "play.fill") {
                            if canInteract() { ask.resumeQueue(in: threadID) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(ask.sendBlocker(in: ask.thread(threadID)) != nil)
                    }
                    .font(.subheadline)
                }
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    QueuedFollowUpRow(
                        item: item, ask: ask, threadID: threadID, canInteract: canInteract, isFirst: index == 0,
                        moveUp: index > 0 ? { move(item.id, to: items[index - 1].id) } : nil,
                        moveDown: index < items.count - 1 ? { move(item.id, to: items[index + 1].id) } : nil
                    )
                    .opacity(isPaused ? 0.55 : 1)
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.height
                    } action: {
                        heights[item.id] = $0
                    }
                    .offset(y: offset(of: index, in: items))
                    .zIndex(dragged?.id == item.id ? 1 : 0)
                    .gesture(reorder(item.id, in: items), including: items.count > 1 ? .all : .subviews)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .id(threadID)
        }
    }

    // MARK: - Actions - Reordering

    private func reorder(_ id: UUID, in items: [QueuedAskFollowUp]) -> some Gesture {
        let drag = DragGesture(minimumDistance: 4, coordinateSpace: .global)
        #if os(iOS)
            return LongPressGesture(minimumDuration: 0.25).sequenced(before: drag)
                .onChanged { if case .second(_, let value?) = $0 { follow(value.translation.height, id) } }
                .onEnded { _ in drop(in: items) }
        #else
            return drag.onChanged { follow($0.translation.height, id) }.onEnded { _ in drop(in: items) }
        #endif
    }

    private func follow(_ offset: CGFloat, _ id: UUID) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { dragged = (id, offset) }
    }

    private func drop(in items: [QueuedAskFollowUp]) {
        guard let dragged, let place = landing(in: items) else {
            self.dragged = nil
            return
        }
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
            if canInteract() { ask.moveQueuedFollowUp(dragged.id, to: items[place.to].id, in: threadID) }
            self.dragged = nil
        }
    }

    private func move(_ id: UUID, to targetID: UUID) {
        guard canInteract() else { return }
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
            ask.moveQueuedFollowUp(id, to: targetID, in: threadID)
        }
    }

    /// Where the dragged message comes from and lands: past every neighbor it covers half of.
    private func landing(in items: [QueuedAskFollowUp]) -> (from: Int, to: Int)? {
        guard let dragged, let from = items.firstIndex(where: { $0.id == dragged.id }) else { return nil }
        var to = from
        var left = abs(dragged.offset)
        let step = dragged.offset < 0 ? -1 : 1
        while items.indices.contains(to + step) {
            let room = (heights[items[to + step].id] ?? 0) + Self.spacing
            guard left > room / 2 else { break }
            left -= room
            to += step
        }
        return (from, to)
    }

    private func offset(of index: Int, in items: [QueuedAskFollowUp]) -> CGFloat {
        guard let dragged, let place = landing(in: items) else { return 0 }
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
    let moveUp: (() -> Void)?
    let moveDown: (() -> Void)?
    @State private var edit: String?
    @FocusState private var isEditing: Bool

    // MARK: - Body

    var body: some View {
        OrbitAskUserBubbleWidthLayout {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 2) {
                    Label("Queued", systemImage: "arrow.turn.down.right")
                        .font(.orbitAsk(11, weight: .medium, iOS: .caption2))
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                    Spacer(minLength: 12)
                    if edit == nil { actions }
                }

                ForEach(item.page?.names ?? [], id: \.self) { contextLabel($0, symbol: "doc.text") }
                ForEach(item.page?.quotes ?? []) { contextLabel($0.label, symbol: "text.quote") }
                ForEach(item.attachments) { contextLabel($0.filename, symbol: $0.symbolName) }

                if edit != nil {
                    TextField(
                        "Edit follow-up", text: Binding(get: { edit ?? "" }, set: { edit = $0 }), axis: .vertical
                    )
                    .textFieldStyle(.plain)
                    .font(.orbitAsk(14, iOS: .subheadline))
                    .lineLimit(1...5)
                    .focused($isEditing)
                    .onAppear { isEditing = true }
                    .onSubmit(save)
                    #if os(macOS)
                        .onExitCommand { edit = nil }
                    #endif
                    HStack {
                        Spacer(minLength: 0)
                        Button("Cancel") { edit = nil }
                        Button("Save", action: save)
                            .disabled(
                                item.page?.quotes == nil
                                    && (edit ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .controlSize(.small)
                } else if !item.prompt.isEmpty {
                    Text(verbatim: item.prompt)
                        .font(.orbitAsk(14, iOS: .subheadline))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)
            .background(
                .fill.quaternary,
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .contentShape(Rectangle())
            .contextMenu {
                if edit == nil {
                    Group {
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

    private func save() {
        guard let edit, canInteract(), ask.editQueuedFollowUp(item.id, in: threadID, prompt: edit) else { return }
        self.edit = nil
    }

    private func sendNow() {
        guard canInteract(), ask.sendBlocker(in: ask.thread(threadID)) == nil else { return }
        _ = ask.sendQueuedFollowUp(item.id, in: threadID)
    }

    // MARK: - Subviews

    /// Each a click away, as nothing here is worth opening a menu for.
    @ViewBuilder
    private var actions: some View {
        let isBlocked = ask.sendBlocker(in: ask.thread(threadID)) != nil
        let isRunning = ask.thread(threadID)?.isRunning == true
        Button(action: sendNow) {
            HStack(spacing: 4) {
                Text("Send Now")
                #if os(macOS)
                    if isFirst {
                        Text(verbatim: "⌃↩")
                            .foregroundStyle(.secondary)
                    }
                #endif
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .fixedSize()
        .disabled(isBlocked)
        .keyboardShortcut(isFirst ? KeyboardShortcut(.return, modifiers: .control) : nil)
        .background {
            if isFirst, !isBlocked {
                Button("", action: sendNow)
                    .keyboardShortcut(.return, modifiers: [.command, .shift])
                    .opacity(0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .help(
            isFirst
                ? (isRunning
                    ? "Send now and redirect the reply (⌃↩ or ⌘⇧↩)"
                    : "Send now (⌃↩ or ⌘⇧↩)")
                : (isRunning ? "Send now and redirect the reply" : "Send now")
        )
        iconButton("Edit", symbol: "pencil") { edit = item.prompt }
        iconButton("Remove", symbol: "xmark") { ask.removeQueuedFollowUp(item.id, in: threadID) }
    }

    private func iconButton(_ title: LocalizedStringKey, symbol: String, action: @escaping () -> Void) -> some View {
        #if os(iOS)
            let size: CGFloat = 36
        #else
            let size: CGFloat = 24
        #endif
        return Button {
            if canInteract() { action() }
        } label: {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .frame(width: size, height: size)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(title)
    }

    private func contextLabel(_ title: String, symbol: String) -> some View {
        Label {
            Text(verbatim: title).lineLimit(1).truncationMode(.middle)
        } icon: {
            Image(systemName: symbol).foregroundStyle(.tertiary)
        }
        .font(.orbitAsk(11.5, iOS: .caption))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(.quaternary, in: Capsule())
    }
}

extension Font {
    /// Ask's quieter text: a size on the Mac, and a text style that follows the person's on iPhone and iPad.
    static func orbitAsk(
        _ size: CGFloat,
        weight: Weight = .regular,
        design: Design = .default,
        iOS textStyle: TextStyle
    ) -> Font {
        #if os(iOS)
            let base = Font.system(textStyle, design: design)
            return weight == .regular ? base : base.weight(weight)
        #else
            return .system(size: size, weight: weight, design: design)
        #endif
    }
}
