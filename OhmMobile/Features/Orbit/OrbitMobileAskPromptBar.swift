import OhmCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The words of the next prompt. It has the keyboard when the presentation says so, or, in an Ask tab, once tapped.
struct OrbitMobilePromptField: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    /// Whether the presentation decides who has the keyboard (as in the address field).
    let followsPresentation: Bool
    @FocusState private var isFocused: Bool
    @AppStorage(AskFollowUpBehavior.storageKey) private var followUpBehavior = AskFollowUpBehavior.standard

    private var isRunning: Bool { model.shownChat?.isRunning == true }
    private var prompt: String {
        if isRunning { return followUpBehavior.placeholder }
        return model.shownChat?.turns.isEmpty == false
            ? String(localized: "Follow up…") : String(localized: "Ask anything, @ for tabs")
    }

    // MARK: - Body

    var body: some View {
        TextField(
            prompt,
            text: Binding(get: { model.presentation.draft }, set: { model.send(.typedPrompt($0)) }),
            axis: .vertical
        )
        .lineLimit(1...6)
        .focused($isFocused)
        .onKeyPress(keys: [.return], phases: .down) { press in
            let isAlternate = press.modifiers == .command
            guard press.modifiers.isEmpty || isAlternate else { return .ignored }
            if !isAlternate, let tab = model.mentionedTabs.first {
                model.attachMentionedTab(tab.id)
            } else {
                model.sendPrompt(steers: isRunning && followUpBehavior.resolved(alternate: isAlternate).steers)
            }
            return .handled
        }
        .onChange(of: model.presentation.isFieldFocused, initial: true) { _, focused in
            if followsPresentation { isFocused = focused }
        }
        .onChange(of: isFocused) { _, focused in
            if followsPresentation { model.send(.focusChanged(focused)) }
        }
    }
}

/// Send, or Stop while a reply is running and nothing is typed.
struct OrbitMobilePromptButton: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    @AppStorage(AskFollowUpBehavior.storageKey) private var followUpBehavior = AskFollowUpBehavior.standard

    private var isRunning: Bool { model.shownChat?.runningTurn != nil }
    private var hasDraft: Bool { model.hasPrompt }

    // MARK: - Body

    var body: some View {
        if isRunning, !hasDraft {
            button(String(localized: "Stop"), systemImage: "stop.fill", action: model.stopReply)
        } else if hasDraft {
            let behavior = followUpBehavior
            let title = isRunning ? Self.menuTitle(behavior) : String(localized: "Send")
            button(title, systemImage: isRunning ? behavior.symbol : "arrow.up", isEnabled: model.canSendPrompt) {
                model.sendPrompt(steers: isRunning && behavior.steers)
            }
            .contextMenu {
                if isRunning {
                    Button(Self.menuTitle(behavior.alternate), systemImage: behavior.alternate.symbol) {
                        model.sendPrompt(steers: behavior.alternate.steers)
                    }
                    .labelStyle(.titleAndIcon)
                }
            }
        }
    }

    // MARK: - Actions

    private static func menuTitle(_ behavior: AskFollowUpBehavior) -> String {
        behavior == .queue ? String(localized: "Queue Follow-Up") : String(localized: "Steer Now")
    }

    private func button(
        _ title: String, systemImage: String, isEnabled: Bool = true, action: @escaping () -> Void
    ) -> some View {
        Button(title, systemImage: systemImage, action: action)
            .labelStyle(.iconOnly).font(.footnote.weight(.bold)).frame(width: 30, height: 30)
            .foregroundStyle(Color(uiColor: .systemBackground))
            .background(Color(uiColor: .label).opacity(isEnabled ? 1 : 0.3), in: .circle)
            .contentShape(.circle.inset(by: -7)).buttonStyle(.plain).disabled(!isEnabled)
    }
}

/// What the next prompt goes with: the page, the folder and Mac it runs in, the model and its effort.
struct OrbitMobilePromptOptions: View {
    // MARK: - Types

    enum OptionKind: String, CaseIterable, Identifiable, Hashable {
        case page
        case folder
        case permissions
        case model
        case effort

        var id: Self { self }
    }

    private typealias ModelSelection = (provider: BrowserAskProvider, model: BrowserAskModel?, effortID: String?)

    private struct OptionOrder: RawRepresentable, Equatable {
        static let storageKey = "ohm.mobile.ask.promptOptionOrder"
        static let standard = OptionOrder(kinds: OptionKind.allCases)

        var kinds: [OptionKind]
        var rawValue: String { kinds.map(\.rawValue).joined(separator: ",") }

        init(kinds: [OptionKind]) { self.kinds = Self.normalized(kinds) }
        init?(rawValue: String) {
            self.kinds = Self.normalized(
                rawValue.split(separator: ",").compactMap {
                    OptionKind(rawValue: $0.trimmingCharacters(in: .whitespaces))
                })
        }

        mutating func move(_ source: OptionKind, to target: OptionKind) -> Bool {
            guard source != target, let from = kinds.firstIndex(of: source), let to = kinds.firstIndex(of: target)
            else { return false }
            kinds.insert(kinds.remove(at: from), at: to)
            return true
        }

        private static func normalized(_ raw: [OptionKind]) -> [OptionKind] {
            var result: [OptionKind] = []
            result.reserveCapacity(OptionKind.allCases.count)
            for kind in raw where !result.contains(kind) { result.append(kind) }
            for kind in OptionKind.allCases where !result.contains(kind) { result.append(kind) }
            return result
        }
    }

    @MainActor
    private final class OptionDragMonitor {
        var isActive = false
        var lastSwapAt: ContinuousClock.Instant?
    }

    private struct OptionDragEndObserver: UIViewRepresentable {
        let isDragging: () -> Bool
        let onEnd: () -> Void

        func makeCoordinator() -> Coordinator { Coordinator(isDragging: isDragging, onEnd: onEnd) }

        func makeUIView(context: Context) -> ObserverView {
            let view = ObserverView()
            view.onWindowChange = { [weak coordinator = context.coordinator] in coordinator?.attach(to: $0) }
            return view
        }

        func updateUIView(_ uiView: ObserverView, context: Context) {
            context.coordinator.isDragging = isDragging
            context.coordinator.onEnd = onEnd
            context.coordinator.attach(to: uiView.window)
        }

        static func dismantleUIView(_ uiView: ObserverView, coordinator: Coordinator) { coordinator.attach(to: nil) }

        final class ObserverView: UIView {
            var onWindowChange: ((UIWindow?) -> Void)?
            override func didMoveToWindow() {
                super.didMoveToWindow()
                onWindowChange?(window)
            }
        }

        final class Coordinator: NSObject, UIDropInteractionDelegate {
            var isDragging: () -> Bool
            var onEnd: () -> Void
            private weak var attachedWindow: UIWindow?
            private lazy var interaction = UIDropInteraction(delegate: self)

            init(isDragging: @escaping () -> Bool, onEnd: @escaping () -> Void) {
                self.isDragging = isDragging
                self.onEnd = onEnd
            }

            func attach(to window: UIWindow?) {
                guard attachedWindow !== window else { return }
                attachedWindow?.removeInteraction(interaction)
                attachedWindow = window
                window?.addInteraction(interaction)
            }

            func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
                isDragging()
            }
            func dropInteraction(
                _ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession
            ) -> UIDropProposal { UIDropProposal(operation: .cancel) }
            func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: UIDropSession) { onEnd() }
        }
    }

    private struct OptionDropDelegate: DropDelegate {
        let target: OptionKind?
        @Binding var draggedOption: OptionKind?
        let move: (OptionKind, OptionKind) -> Void
        let end: () -> Void

        func validateDrop(info: DropInfo) -> Bool {
            draggedOption != nil && info.hasItemsConforming(to: [.utf8PlainText])
        }
        func dropEntered(info: DropInfo) {
            if let source = draggedOption, let target, source != target { move(source, target) }
        }
        func dropUpdated(info: DropInfo) -> DropProposal? {
            DropProposal(operation: draggedOption != nil ? .move : .cancel)
        }
        func performDrop(info: DropInfo) -> Bool {
            let accepted = validateDrop(info: info)
            end()
            return accepted
        }
    }

    // MARK: - Variables

    let model: MobileBrowserRootModel
    /// Whether they lie in the prompt's own card, which is their ground.
    var isInCard = false
    /// Horizontal outer margin to bleed through so pills scroll cleanly edge-to-edge on compact screens.
    var edgeInset: CGFloat = 0

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(OptionOrder.storageKey) private var optionOrder = OptionOrder.standard
    @State private var showsModels = false
    @State private var editedFolder: AskFolder?
    @State private var browsedMac: BrowserAskHost?
    @State private var draggedOption: OptionKind?
    @State private var dragMonitor = OptionDragMonitor()

    private var ask: AskSessionStore? { model.askStore }
    private var isRunning: Bool { model.shownChat?.isRunning == true }
    /// The Mac whose models show, while the app is in front.
    private var shownMacID: UUID? { scenePhase == .active ? model.askMac?.id : nil }
    private var isTargetReachable: Bool { model.askMac?.isReachable ?? model.canAskLocally }
    private var providers: [BrowserAskProvider] {
        if let mac = model.askMac { return ask?.providers(for: mac.id) ?? [] }
        return model.canAskLocally ? (ask?.providers(for: nil) ?? []) : []
    }

    /// The provider and model the next prompt runs on.
    private var selection: ModelSelection? {
        guard let ask else { return nil }
        let (id, modelID, effortID) = model.shownChat.map(ask.selection) ?? ask.defaultSelection(for: model.askFolder)
        guard
            let provider = ask.provider(id, for: model.askMac?.id)
                ?? providers.first(where: \.isReady) ?? providers.first
        else { return nil }
        let chosen = provider.models.first { $0.id == modelID } ?? provider.defaultModel
        return (provider, chosen, effortID ?? chosen?.defaultEffortID)
    }

    // MARK: - Body

    var body: some View {
        let resolvedSelection = selection
        let permissions = model.askMac.flatMap { ask?.settingsSnapshot(for: $0.id)?.permissions }
        let visible = visibleOptions(selection: resolvedSelection, permissions: permissions)
        let macID = model.askMac?.id
        let isRefreshing = macID.map { ask?.refreshingRemoteHosts.contains($0) == true } ?? false
        let silence = macID.flatMap { ask?.silence(of: $0) }
        observingDragEnd(
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: isInCard ? 0 : 8) {
                    ForEach(Array(visible.enumerated()), id: \.element) { index, kind in
                        optionView(
                            for: kind, index: index, count: visible.count,
                            selection: resolvedSelection, permissions: permissions)
                    }
                    if resolvedSelection == nil, isRefreshing, silence == nil { ProgressView().controlSize(.small) }
                    if let macID, let silence {
                        Button(silence, systemImage: "arrow.clockwise") {
                            Task { await ask?.refreshRemoteProviders(for: macID, forceRefresh: true) }
                        }
                        .disabled(isRefreshing)
                    }
                }
                .font(.subheadline)
                .buttonStyle(OrbitMobilePromptOptionStyle(isPlain: isInCard))
                .menuStyle(.button)
            }
            .contentMargins(.horizontal, edgeInset, for: .scrollContent)
            .contentMargins(.vertical, 2, for: .scrollContent)
            .padding(.horizontal, -edgeInset)
            .padding(.vertical, -2)
            .sensoryFeedback(.selection, trigger: optionOrder.kinds) { old, new in old != new }
            .onDrop(
                of: [.utf8PlainText],
                delegate: OptionDropDelegate(
                    target: nil, draggedOption: $draggedOption, move: { moveOption($0, to: $1) }, end: endDrag))
        )
        .onChange(of: scenePhase) { _, phase in if phase != .active { endDrag() } }
        .task(id: shownMacID) { if let shownMacID { await ask?.keepRemoteProvidersFresh(for: shownMacID) } }
    }

    // MARK: - Actions - Subviews

    @ViewBuilder
    private func optionView(
        for kind: OptionKind, index: Int, count: Int,
        selection: ModelSelection?, permissions: AskPermissions?
    ) -> some View {
        let canLeft = index > 0
        let canRight = index < count - 1
        switch kind {
        case .page:
            if let page = model.askPageContext {
                let attaches = model.presentation.conversation?.attachesPage == true
                let title = page.displayTitle.isEmpty ? String(localized: "This Page") : page.displayTitle
                let label = pageLabel(title, attaches: attaches)
                optionPill(
                    kind, left: canLeft, right: canRight,
                    control: {
                        Button(action: { model.setAttachesPage(!attaches) }, label: { label })
                            .contextMenu {
                                Group {
                                    Button(
                                        attaches ? "Detach Page" : "Attach Page",
                                        systemImage: attaches ? "text.page.slash" : "text.page"
                                    ) { model.setAttachesPage(!attaches) }
                                    if let tabID = page.tabID,
                                        model.browser.shownSpace?.shownTab(tabID)?.surface == .webPage
                                    {
                                        Button("View Page", systemImage: "safari") {
                                            model.returnToWebTab(tabID)
                                        }
                                    }
                                }
                                .labelStyle(.titleAndIcon)
                            }
                            .accessibilityLabel(Text(verbatim: title))
                            .accessibilityValue(attaches ? Text("Attached") : Text("Not attached"))
                    },
                    preview: { label }
                )
            }
        case .folder:
            if let ask {
                optionPill(
                    kind, left: canLeft, right: canRight,
                    control: { folderButton(ask) }, preview: { folderLabel(ask) })
            }
        case .permissions:
            if let mac = model.askMac, let permissions {
                optionPill(
                    kind, left: canLeft, right: canRight,
                    control: { permissionMenu(permissions, on: mac) },
                    preview: { Label(permissions.dial.title, systemImage: permissions.dial.symbolName) })
            }
        case .model:
            if let selection {
                optionPill(
                    kind, left: canLeft, right: canRight,
                    control: { modelMenu(selection) }, preview: { modelLabel(selection) })
            }
        case .effort:
            if let selection, let chosen = selection.model, chosen.efforts.count > 1,
                let effort = chosen.efforts.first(where: { $0.id == selection.effortID }) ?? chosen.efforts.first
            {
                optionPill(
                    kind, left: canLeft, right: canRight,
                    control: { effortMenu(chosen, provider: selection.provider, effort: effort) },
                    preview: { Label(effort.title, systemImage: "gauge.with.dots.needle.50percent") })
            }
        }
    }

    private func pageLabel(_ title: String, attaches: Bool) -> some View {
        Label {
            Text(verbatim: title).lineLimit(1).truncationMode(.tail).frame(maxWidth: 140)
        } icon: {
            Image(systemName: attaches ? "text.page.fill" : "text.page")
        }
        .foregroundStyle(attaches ? .primary : .secondary)
    }

    private func folderLabel(_ ask: AskSessionStore) -> some View {
        let folder = model.askFolder
        let mac = model.askMac
        let localHost = ask.hosts.first(where: { $0.id == nil })
        let hostName = mac?.name ?? localHost?.name ?? String(localized: "This Device")
        let hostSymbol = mac?.isReachable == false ? "wifi.slash" : mac?.symbol ?? localHost?.symbol ?? "iphone"
        let hasPath = folder.path != nil
        let isCompact = horizontalSizeClass != .regular
        return Label {
            HStack(spacing: 6) {
                if hasPath {
                    Text(verbatim: ask.name(of: folder))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: isCompact ? 110 : nil, alignment: .leading)
                }
                Text(verbatim: hostName)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: isCompact && hasPath ? 110 : nil, alignment: .leading)
                    .foregroundStyle(hasPath ? .secondary : .primary)
            }
        } icon: {
            Image(systemName: !hasPath || mac?.isReachable == false ? hostSymbol : "folder")
        }
    }

    private func folderButton(_ ask: AskSessionStore) -> some View {
        let folder = model.askFolder
        let mac = model.askMac
        let localHost = ask.hosts.first(where: { $0.id == nil })
        let hostName = mac?.name ?? localHost?.name ?? String(localized: "This Device")
        return Menu {
            mobileHostChoices(ask: ask, selected: folder)
                .labelStyle(.titleAndIcon)
            if mac != nil, folder.path != nil {
                Divider()
                Button("Folder Settings…", systemImage: "gearshape") { editedFolder = folder }
                    .labelStyle(.titleAndIcon)
            }
        } label: {
            folderLabel(ask)
        }
        .sheet(item: $editedFolder) { OrbitAskFolderSettings($0, ask: ask) }
        .sheet(item: $browsedMac) { OrbitAskFolderBrowser(ask: ask, mac: $0, onChoose: model.chooseFolder) }
        .accessibilityLabel(Text("Folder"))
        .accessibilityValue(
            Text(
                verbatim: [folder.path == nil ? nil : folder.name, hostName].compactMap(\.self).joined(separator: ", "))
        )
    }

    @ViewBuilder
    private func mobileHostChoices(ask: AskSessionStore, selected: AskFolder) -> some View {
        let hosts = ask.hosts
        let recents = ask.recentFolders(on: Set(hosts.map(\.id)))
        let current = ask.resolved(selected)
        let movable = model.shownChat.map { ask.macs(toMove: $0.id) } ?? []
        let hasStarted = model.shownChat.map { !$0.turns.isEmpty || $0.remoteSessionID != nil } ?? false
        let lockedToHost = isRunning && model.shownChat?.lifecycleState != .unreachable
        ForEach(hosts) { host in
            if host.id == nil {
                Section {
                    Toggle(
                        isOn: Binding(
                            get: { current.hostID == nil },
                            set: { _ in model.chooseFolder(AskFolder(hostID: nil)) })
                    ) {
                        Label(host.name, systemImage: host.symbol)
                    }
                }
                .disabled((lockedToHost || hasStarted) && selected.hostID != nil)
            } else {
                let used = recents.filter { $0.hostID == host.id }.prefix(8)
                let isElsewhere = current.path == nil || current.hostID != host.id || used.contains(current)
                let folders = isElsewhere ? Array(used) : [current] + used
                Section {
                    if host.id != current.hostID, current.path != nil, let chatID = model.shownChat?.id,
                        movable.contains(host)
                    {
                        Button("Move “\(ask.name(of: current))” Here", systemImage: "arrow.left.arrow.right") {
                            ask.move(chatID, to: host)
                        }
                    }
                    ForEach(folders) { item in
                        Toggle(
                            isOn: Binding(
                                get: { item == current },
                                set: { _ in model.chooseFolder(item) })
                        ) {
                            Text(verbatim: ask.name(of: item))
                            if folders.count(where: { ask.name(of: $0) == ask.name(of: item) }) > 1 {
                                Text(verbatim: item.place)
                            }
                            OrbitAskFolderIcon(entry: ask.entry(of: item))
                        }
                    }
                    Toggle(
                        isOn: Binding(
                            get: { AskFolder(hostID: host.id) == current },
                            set: { _ in model.chooseFolder(AskFolder(hostID: host.id)) })
                    ) {
                        Label(ask.name(of: AskFolder(hostID: host.id)), systemImage: "circle.slash")
                    }
                    Button("Choose Other…", systemImage: "folder.badge.plus") { browsedMac = host }
                } header: {
                    Text(verbatim: host.isReachable ? host.name : String(localized: "\(host.name) (Offline)"))
                }
                .disabled(
                    host.id != selected.hostID
                        && (lockedToHost || !host.isReachable || (hasStarted && selected.hostID == nil)))
            }
        }
    }

    /// How far agents go on their own on the Mac that answers (that Mac's own setting across all its chats).
    private func permissionMenu(_ permissions: AskPermissions, on mac: BrowserLinkedDevice) -> some View {
        Menu {
            Section(mac.name) {
                Picker(
                    "Agent permissions",
                    selection: Binding(get: { permissions.dial }, set: { model.setPermissions($0, on: mac) })
                ) {
                    ForEach(TrustDialMode.allCases, id: \.self) {
                        Label($0.title, systemImage: $0.symbolName).tag($0)
                    }
                }
                .pickerStyle(.inline).labelsHidden()
            }
            .labelStyle(.titleAndIcon)
        } label: {
            Label(permissions.dial.title, systemImage: permissions.dial.symbolName)
        }
        .disabled(!mac.isReachable || ask?.silence(of: mac.id) != nil)
        .accessibilityLabel(Text("Agent permissions"))
        .accessibilityValue(Text(verbatim: permissions.dial.title))
    }

    private func modelLabel(_ selection: ModelSelection) -> some View {
        Label {
            Text(verbatim: selection.model?.title ?? selection.provider.title)
        } icon: {
            OrbitProviderIcon(providerID: selection.provider.id, fallbackSymbol: selection.provider.symbol, size: 15)
        }
    }

    private func modelMenu(_ selection: ModelSelection) -> some View {
        Button(action: { showsModels = true }, label: { modelLabel(selection) })
            .disabled(isRunning || !isTargetReachable)
            .popover(isPresented: $showsModels) {
                OrbitAskModelPicker(
                    providers: providers, selectedProviderID: selection.provider.id,
                    selectedModelID: selection.model?.id
                ) { provider, choice in
                    let kept = model.shownChat?.effortID.flatMap { id in choice.efforts.first { $0.id == id } }
                    model.chooseModel(
                        providerID: provider.id, modelID: choice.id, effortID: kept?.id ?? choice.defaultEffortID)
                }
                .presentationCompactAdaptation(.popover)
                .task {
                    if let macID = model.askMac?.id {
                        await ask?.refreshRemoteProviders(for: macID)
                    } else if model.canAskLocally {
                        await ask?.refreshProviders()
                    }
                }
            }
            .accessibilityLabel(Text("Model"))
            .accessibilityValue(Text(verbatim: selection.model?.title ?? selection.provider.title))
    }

    private func effortMenu(
        _ chosen: BrowserAskModel, provider: BrowserAskProvider, effort: BrowserAskEffort
    ) -> some View {
        Menu {
            ForEach(chosen.efforts) { level in
                Button(
                    level.title,
                    systemImage: level.id == effort.id ? "checkmark" : "gauge.with.dots.needle.50percent"
                ) {
                    model.chooseModel(providerID: provider.id, modelID: chosen.id, effortID: level.id)
                }
            }
            .labelStyle(.titleAndIcon)
        } label: {
            Label(effort.title, systemImage: "gauge.with.dots.needle.50percent")
        }
        .disabled(isRunning || !isTargetReachable)
        .accessibilityLabel(Text("Reasoning effort"))
        .accessibilityValue(Text(verbatim: effort.title))
    }

    // MARK: - Actions - Reordering

    private func visibleOptions(selection: ModelSelection?, permissions: AskPermissions?) -> [OptionKind] {
        optionOrder.kinds.filter { kind in
            switch kind {
            case .page: model.askPageContext != nil
            case .folder: ask != nil
            case .permissions: permissions != nil
            case .model: selection != nil
            case .effort: (selection?.model?.efforts.count ?? 0) > 1
            }
        }
    }

    private func optionPill<Control: View, Preview: View>(
        _ kind: OptionKind, left canMoveLeft: Bool, right canMoveRight: Bool,
        @ViewBuilder control: () -> Control,
        @ViewBuilder preview: () -> Preview
    ) -> some View {
        clearingDragOnEnd(
            control()
                .opacity(draggedOption == kind ? 0.35 : 1)
                .contentShape(.dragPreview, .capsule)
                .draggable(beginDrag(kind)) {
                    preview().font(.subheadline).labelIconToTitleSpacing(6).lineLimit(1)
                        .padding(.horizontal, 12).frame(minHeight: 34)
                        .glassEffect(.regular, in: .capsule).contentShape(.dragPreview, .capsule)
                }
                .onDrop(
                    of: [.utf8PlainText],
                    delegate: OptionDropDelegate(
                        target: kind, draggedOption: $draggedOption,
                        move: { moveOption($0, to: $1) }, end: endDrag))
        )
        .optionalReorderAction("Move Left", enabled: canMoveLeft) { moveOption(kind, offset: -1) }
        .optionalReorderAction("Move Right", enabled: canMoveRight) { moveOption(kind, offset: 1) }
    }

    @ViewBuilder
    private func observingDragEnd<Content: View>(_ content: Content) -> some View {
        if #available(iOS 27.0, *) {
            content
        } else {
            content.background(
                OptionDragEndObserver(isDragging: { dragMonitor.isActive }, onEnd: endDrag).allowsHitTesting(false))
        }
    }

    @ViewBuilder
    private func clearingDragOnEnd<Content: View>(_ content: Content) -> some View {
        if #available(iOS 27.0, *) {
            content.onDragSessionUpdated { session in
                switch session.phase {
                case .ended, .dataTransferCompleted: endDrag()
                default: break
                }
            }
        } else {
            content
        }
    }

    private func beginDrag(_ kind: OptionKind) -> String {
        dragMonitor.isActive = true
        dragMonitor.lastSwapAt = nil
        draggedOption = kind
        return kind.rawValue
    }

    private func endDrag() {
        dragMonitor.isActive = false
        dragMonitor.lastSwapAt = nil
        draggedOption = nil
    }

    private func moveOption(_ kind: OptionKind, offset: Int) {
        let permissions = model.askMac.flatMap { ask?.settingsSnapshot(for: $0.id)?.permissions }
        let visible = visibleOptions(selection: selection, permissions: permissions)
        guard let from = visible.firstIndex(of: kind), visible.indices.contains(from + offset) else { return }
        moveOption(kind, to: visible[from + offset], respectsCooldown: false)
    }

    private func moveOption(_ source: OptionKind, to target: OptionKind, respectsCooldown: Bool = true) {
        let now = ContinuousClock.now
        if respectsCooldown, let last = dragMonitor.lastSwapAt, now - last < .milliseconds(180) { return }
        withAnimation(OhmMotion.resolved(OhmMotion.tabs, reduceMotion: reduceMotion)) {
            if optionOrder.move(source, to: target), respectsCooldown { dragMonitor.lastSwapAt = now }
        }
    }
}

extension View {
    @ViewBuilder
    fileprivate func optionalReorderAction(
        _ title: LocalizedStringKey, enabled: Bool, perform: @escaping () -> Void
    ) -> some View {
        if enabled { accessibilityAction(named: Text(title), perform) } else { self }
    }
}

/// A small capsule that reads as part of the bar it sits in.
private struct OrbitMobilePromptOptionStyle: ButtonStyle {
    let isPlain: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelIconToTitleSpacing(6).lineLimit(1).padding(.horizontal, 12).frame(minHeight: 34)
            .contentShape(.capsule).opacity(isEnabled ? 1 : 0.4)
            .background(.fill.tertiary.opacity(isPlain && configuration.isPressed ? 1 : 0), in: .capsule)
            .glassEffect(isPlain ? .identity : .regular.interactive(isEnabled), in: .capsule)
            .hoverEffect(.highlight, isEnabled: isPlain)
    }
}

/// Says a Mac is out of reach, and that nothing typed is lost.
struct OrbitMobileAskOfflineNotice: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    @State private var isRetrying = false

    // MARK: - Body

    var body: some View {
        if let mac = model.askMac, !mac.isReachable {
            HStack(spacing: 8) {
                Text("\(mac.name) is offline. Your draft is saved.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                Button("Retry") { retry(mac.id) }.disabled(isRetrying)
            }
            .font(.footnote).padding(.horizontal, 4)
        }
    }

    // MARK: - Actions

    private func retry(_ macID: UUID) {
        guard let ask = model.askStore else { return }
        isRetrying = true
        Task {
            _ = await ask.fetchProviderSettings(scope: .linkedMac(macID), forceRefresh: true)
            isRetrying = false
        }
    }
}
