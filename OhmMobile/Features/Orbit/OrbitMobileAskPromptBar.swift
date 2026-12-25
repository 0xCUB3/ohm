import OhmCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The words of the next prompt. It has the keyboard when the presentation
/// says so, or, in an Ask tab, once the person taps it.
struct OrbitMobilePromptField: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    /// Whether the presentation decides who has the keyboard, as it does for
    /// Ask in the address field.
    let followsPresentation: Bool

    @FocusState private var isFocused: Bool
    @AppStorage(AskFollowUpBehavior.storageKey) private var followUpBehavior = AskFollowUpBehavior.standard

    private var isRunning: Bool { model.shownChat?.isRunning == true }

    private var prompt: String {
        if isRunning { return followUpBehavior.placeholder }
        return model.shownChat?.turns.isEmpty == false
            ? String(localized: "Follow up…")
            : String(localized: "Ask anything, @ for tabs")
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
            let title = isRunning ? Self.menuTitle(for: behavior) : String(localized: "Send")
            let symbol = isRunning ? behavior.symbol : "arrow.up"
            button(title, systemImage: symbol, isEnabled: model.canSendPrompt) {
                model.sendPrompt(steers: isRunning && behavior.steers)
            }
            .contextMenu {
                if isRunning {
                    Button(Self.menuTitle(for: behavior.alternate), systemImage: behavior.alternate.symbol) {
                        model.sendPrompt(steers: behavior.alternate.steers)
                    }
                    .labelStyle(.titleAndIcon)
                }
            }
        }
    }

    private static func menuTitle(for behavior: AskFollowUpBehavior) -> String {
        switch behavior {
        case .queue: String(localized: "Queue Follow-Up")
        case .steer: String(localized: "Steer Now")
        }
    }

    private func button(
        _ title: String, systemImage: String, isEnabled: Bool = true, action: @escaping () -> Void
    ) -> some View {
        Button(title, systemImage: systemImage, action: action)
            .labelStyle(.iconOnly)
            .font(.footnote.weight(.bold))
            .frame(width: 30, height: 30)
            .foregroundStyle(Color(uiColor: .systemBackground))
            .background(Color(uiColor: .label).opacity(isEnabled ? 1 : 0.3), in: .circle)
            .contentShape(.circle.inset(by: -7))
            .buttonStyle(.plain)
            .disabled(!isEnabled)
    }
}

/// What the next prompt goes with: the page, the folder and Mac it runs in, the
/// model and its effort.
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

    private struct OptionOrder: RawRepresentable, Equatable {
        static let storageKey = "ohm.mobile.ask.promptOptionOrder"
        static let standard = OptionOrder(kinds: OptionKind.allCases)

        var kinds: [OptionKind]

        var rawValue: String { kinds.map(\.rawValue).joined(separator: ",") }

        init(kinds: [OptionKind]) {
            self.kinds = Self.normalized(kinds)
        }

        init?(rawValue: String) {
            let decoded =
                rawValue
                .split(separator: ",")
                .compactMap { OptionKind(rawValue: String($0.trimmingCharacters(in: .whitespaces))) }
            self.kinds = Self.normalized(decoded)
        }

        mutating func move(_ source: OptionKind, to target: OptionKind) {
            guard source != target,
                let from = kinds.firstIndex(of: source),
                let to = kinds.firstIndex(of: target)
            else { return }
            kinds.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        }

        private static func normalized(_ raw: [OptionKind]) -> [OptionKind] {
            var seen: Set<OptionKind> = []
            var result = raw.filter { seen.insert($0).inserted }
            result.append(contentsOf: OptionKind.allCases.filter { !seen.contains($0) })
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

        func makeCoordinator() -> Coordinator {
            Coordinator(isDragging: isDragging, onEnd: onEnd)
        }

        func makeUIView(context: Context) -> ObserverView {
            let view = ObserverView()
            view.onWindowChange = { [weak coordinator = context.coordinator] window in
                coordinator?.attach(to: window)
            }
            return view
        }

        func updateUIView(_ uiView: ObserverView, context: Context) {
            context.coordinator.isDragging = isDragging
            context.coordinator.onEnd = onEnd
            context.coordinator.attach(to: uiView.window)
        }

        static func dismantleUIView(_ uiView: ObserverView, coordinator: Coordinator) {
            coordinator.attach(to: nil)
        }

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
            ) -> UIDropProposal {
                UIDropProposal(operation: .cancel)
            }

            func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: UIDropSession) {
                onEnd()
            }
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
            guard let source = draggedOption, let target, source != target else { return }
            move(source, target)
        }

        func dropUpdated(info: DropInfo) -> DropProposal? {
            DropProposal(operation: draggedOption != nil ? .move : .cancel)
        }

        func performDrop(info: DropInfo) -> Bool {
            let accepted = draggedOption != nil && info.hasItemsConforming(to: [.utf8PlainText])
            end()
            return accepted
        }
    }

    // MARK: - Variables

    let model: MobileBrowserRootModel
    /// Whether they lie in the prompt's own card, which is their ground.
    var isInCard = false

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

    private var providers: [BrowserAskProvider] {
        model.askMac.flatMap { ask?.providers(for: $0.id) } ?? []
    }

    /// The provider and model the next prompt runs on.
    private var selection: (provider: BrowserAskProvider, model: BrowserAskModel?, effortID: String?)? {
        guard let ask else { return nil }
        let (id, modelID, effortID) =
            model.shownChat.map(ask.selection) ?? ask.defaultSelection(for: model.askFolder)
        guard
            let provider = ask.provider(id, for: model.askMac?.id)
                ?? providers.first(where: \.isReady) ?? providers.first
        else { return nil }
        let chosen = provider.models.first { $0.id == modelID } ?? provider.defaultModel
        return (provider, chosen, effortID ?? chosen?.defaultEffortID)
    }

    private var visibleOptions: [OptionKind] {
        optionOrder.kinds.filter { isAvailable($0) }
    }

    // MARK: - Body

    var body: some View {
        observingDragEnd(
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: isInCard ? 0 : 8) {
                    ForEach(visibleOptions) { kind in
                        optionView(for: kind)
                    }
                    if selection == nil, let macID = model.askMac?.id,
                        ask?.refreshingRemoteHosts.contains(macID) == true,
                        ask?.silence(of: macID) == nil
                    {
                        ProgressView().controlSize(.small)
                    }
                    if let macID = model.askMac?.id, let silence = ask?.silence(of: macID) {
                        Button(silence, systemImage: "arrow.clockwise") {
                            Task { await ask?.refreshRemoteProviders(for: macID, forceRefresh: true) }
                        }
                        .disabled(ask?.refreshingRemoteHosts.contains(macID) == true)
                    }
                }
                .font(.subheadline)
                .buttonStyle(OrbitMobilePromptOptionStyle(isPlain: isInCard))
                .menuStyle(.button)
            }
            .scrollClipDisabled(true)
            .sensoryFeedback(.selection, trigger: optionOrder.kinds) { old, new in old != new }
            .onDrop(
                of: [.utf8PlainText],
                delegate: OptionDropDelegate(
                    target: nil,
                    draggedOption: $draggedOption,
                    move: { moveOption($0, to: $1) },
                    end: endDrag)
            )
        )
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { endDrag() }
        }
        .task(id: shownMacID) {
            if let shownMacID { await ask?.keepRemoteProvidersFresh(for: shownMacID) }
        }
    }

    // MARK: - Actions - Subviews

    @ViewBuilder
    private func optionView(for kind: OptionKind) -> some View {
        switch kind {
        case .page:
            if let page = model.askPageContext {
                optionPill(.page) {
                    pageToggle(page)
                } preview: {
                    pageLabel(page)
                }
            }
        case .folder:
            if let ask {
                optionPill(.folder) {
                    folderButton(ask)
                } preview: {
                    folderLabel(ask)
                }
            }
        case .permissions:
            if let mac = model.askMac, let permissions = ask?.settingsSnapshot(for: mac.id)?.permissions {
                optionPill(.permissions) {
                    permissionMenu(permissions, on: mac)
                } preview: {
                    Label(permissions.dial.title, systemImage: permissions.dial.symbolName)
                }
            }
        case .model:
            if let selection {
                optionPill(.model) {
                    modelMenu(selection)
                } preview: {
                    modelLabel(selection)
                }
            }
        case .effort:
            if let selection, let chosen = selection.model, chosen.efforts.count > 1 {
                let effort = chosen.efforts.first { $0.id == selection.effortID } ?? chosen.efforts.first
                optionPill(.effort) {
                    effortMenu(chosen, provider: selection.provider, effortID: selection.effortID)
                } preview: {
                    Label(effort?.title ?? "", systemImage: "gauge.with.dots.needle.50percent")
                }
            }
        }
    }

    private func pageLabel(_ page: BrowserAskPageContext) -> some View {
        let attaches = model.presentation.conversation?.attachesPage == true
        let title = page.displayTitle.isEmpty ? String(localized: "This Page") : page.displayTitle
        return Label {
            Text(verbatim: title).lineLimit(1).truncationMode(.tail).frame(maxWidth: 140)
        } icon: {
            Image(systemName: attaches ? "text.page.fill" : "text.page")
        }
        .foregroundStyle(attaches ? .primary : .secondary)
    }

    private func pageToggle(_ page: BrowserAskPageContext) -> some View {
        let attaches = model.presentation.conversation?.attachesPage == true
        let title = page.displayTitle.isEmpty ? String(localized: "This Page") : page.displayTitle
        return Button {
            model.setAttachesPage(!attaches)
        } label: {
            pageLabel(page)
        }
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(attaches ? Text("Attached") : Text("Not attached"))
    }

    private func folderLabel(_ ask: AskSessionStore) -> some View {
        let folder = model.askFolder
        let mac = model.askMac
        let macSymbol = mac?.isReachable == false ? "wifi.slash" : mac?.symbol ?? "desktopcomputer"
        return Label {
            HStack(spacing: 6) {
                if folder.path != nil { Text(verbatim: ask.name(of: folder)) }
                Text(verbatim: mac?.name ?? String(localized: "Mac"))
                    .foregroundStyle(folder.path == nil ? .primary : .secondary)
            }
        } icon: {
            Image(systemName: folder.path == nil || mac?.isReachable == false ? macSymbol : "folder")
        }
    }

    private func folderButton(_ ask: AskSessionStore) -> some View {
        let folder = model.askFolder
        let mac = model.askMac
        return Menu {
            OrbitAskFolderChoices(
                ask: ask, selected: folder,
                isRunning: isRunning && model.shownChat?.lifecycleState != .unreachable, onSelect: model.chooseFolder,
                chatID: model.shownChat?.id,
                onChooseOther: { browsedMac = $0 }
            )
            .labelStyle(.titleAndIcon)
            if folder.path != nil {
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
        .accessibilityValue(Text(verbatim: [folder.name, mac?.name].compactMap(\.self).joined(separator: ", ")))
    }

    /// How far agents go on their own on the Mac that answers, which is that
    /// Mac's own setting and holds for every chat it runs.
    private func permissionMenu(_ permissions: AskPermissions, on mac: BrowserLinkedDevice) -> some View {
        Menu {
            Section(mac.name) {
                Picker(
                    "Agent permissions",
                    selection: Binding(get: { permissions.dial }, set: { model.setPermissions($0, on: mac) })
                ) {
                    ForEach(TrustDialMode.allCases, id: \.self) { mode in
                        Label(mode.title, systemImage: mode.symbolName).tag(mode)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            .labelStyle(.titleAndIcon)
        } label: {
            Label(permissions.dial.title, systemImage: permissions.dial.symbolName)
        }
        .disabled(!mac.isReachable || ask?.silence(of: mac.id) != nil)
        .accessibilityLabel(Text("Agent permissions"))
        .accessibilityValue(Text(verbatim: permissions.dial.title))
    }

    private func modelLabel(
        _ selection: (provider: BrowserAskProvider, model: BrowserAskModel?, effortID: String?)
    ) -> some View {
        Label {
            Text(verbatim: selection.model?.title ?? selection.provider.title)
        } icon: {
            OrbitProviderIcon(
                providerID: selection.provider.id, fallbackSymbol: selection.provider.symbol, size: 15)
        }
    }

    private func modelMenu(
        _ selection: (provider: BrowserAskProvider, model: BrowserAskModel?, effortID: String?)
    ) -> some View {
        Button {
            showsModels = true
        } label: {
            modelLabel(selection)
        }
        .disabled(isRunning || model.askMac?.isReachable != true)
        .popover(isPresented: $showsModels) {
            OrbitAskModelPicker(
                providers: providers, selectedProviderID: selection.provider.id, selectedModelID: selection.model?.id
            ) { provider, choice in
                let kept = model.shownChat?.effortID.flatMap { id in choice.efforts.first { $0.id == id } }
                model.chooseModel(
                    providerID: provider.id, modelID: choice.id, effortID: kept?.id ?? choice.defaultEffortID)
            }
            .presentationCompactAdaptation(.popover)
            .task { if let macID = model.askMac?.id { await ask?.refreshRemoteProviders(for: macID) } }
        }
        .accessibilityLabel(Text("Model"))
        .accessibilityValue(Text(verbatim: selection.model?.title ?? selection.provider.title))
    }

    private func effortMenu(
        _ chosen: BrowserAskModel, provider: BrowserAskProvider, effortID: String?
    ) -> some View {
        let effort = chosen.efforts.first { $0.id == effortID } ?? chosen.efforts.first
        return Menu {
            ForEach(chosen.efforts) { level in
                Button(
                    level.title,
                    systemImage: level.id == effort?.id ? "checkmark" : "gauge.with.dots.needle.50percent"
                ) {
                    model.chooseModel(providerID: provider.id, modelID: chosen.id, effortID: level.id)
                }
            }
            .labelStyle(.titleAndIcon)
        } label: {
            Label(effort?.title ?? "", systemImage: "gauge.with.dots.needle.50percent")
        }
        .disabled(isRunning || model.askMac?.isReachable != true)
        .accessibilityLabel(Text("Reasoning effort"))
        .accessibilityValue(Text(verbatim: effort?.title ?? ""))
    }

    // MARK: - Actions - Reordering

    private func isAvailable(_ kind: OptionKind) -> Bool {
        switch kind {
        case .page: model.askPageContext != nil
        case .folder: ask != nil
        case .permissions:
            model.askMac.flatMap { ask?.settingsSnapshot(for: $0.id)?.permissions } != nil
        case .model: selection != nil
        case .effort: (selection?.model?.efforts.count ?? 0) > 1
        }
    }

    private func optionPill<Control: View, Preview: View>(
        _ kind: OptionKind,
        @ViewBuilder control: () -> Control,
        @ViewBuilder preview: () -> Preview
    ) -> some View {
        let visible = visibleOptions
        let index = visible.firstIndex(of: kind)
        let canMoveLeft = (index ?? 0) > 0
        let canMoveRight = index.map { $0 < visible.count - 1 } ?? false
        return accessibilityReorderActions(
            clearingDragOnEnd(
                control()
                    .opacity(draggedOption == kind ? 0.35 : 1)
                    .contentShape(.dragPreview, .capsule)
                    .draggable(beginDrag(kind)) {
                        preview()
                            .font(.subheadline)
                            .labelIconToTitleSpacing(6)
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 34)
                            .glassEffect(.regular, in: .capsule)
                            .contentShape(.dragPreview, .capsule)
                    }
                    .onDrop(
                        of: [.utf8PlainText],
                        delegate: OptionDropDelegate(
                            target: kind,
                            draggedOption: $draggedOption,
                            move: { moveOption($0, to: $1) },
                            end: endDrag
                        )
                    )
            ),
            kind: kind,
            canMoveLeft: canMoveLeft,
            canMoveRight: canMoveRight
        )
    }

    @ViewBuilder
    private func accessibilityReorderActions<Content: View>(
        _ content: Content,
        kind: OptionKind,
        canMoveLeft: Bool,
        canMoveRight: Bool
    ) -> some View {
        if canMoveLeft && canMoveRight {
            content
                .accessibilityAction(named: Text("Move Left")) { moveOption(kind, offset: -1) }
                .accessibilityAction(named: Text("Move Right")) { moveOption(kind, offset: 1) }
        } else if canMoveLeft {
            content.accessibilityAction(named: Text("Move Left")) { moveOption(kind, offset: -1) }
        } else if canMoveRight {
            content.accessibilityAction(named: Text("Move Right")) { moveOption(kind, offset: 1) }
        } else {
            content
        }
    }

    @ViewBuilder
    private func observingDragEnd<Content: View>(_ content: Content) -> some View {
        if #available(iOS 27.0, *) {
            content
        } else {
            content.background(
                OptionDragEndObserver(isDragging: { dragMonitor.isActive }, onEnd: endDrag)
                    .allowsHitTesting(false)
            )
        }
    }

    @ViewBuilder
    private func clearingDragOnEnd<Content: View>(_ content: Content) -> some View {
        if #available(iOS 27.0, *) {
            content.onDragSessionUpdated { session in
                switch session.phase {
                case .ended, .dataTransferCompleted:
                    endDrag()
                default:
                    break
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
        let visible = visibleOptions
        guard let from = visible.firstIndex(of: kind),
            visible.indices.contains(from + offset)
        else { return }
        moveOption(kind, to: visible[from + offset], respectsCooldown: false)
    }

    private func moveOption(_ source: OptionKind, to target: OptionKind, respectsCooldown: Bool = true) {
        let now = ContinuousClock.now
        if respectsCooldown, let lastSwapAt = dragMonitor.lastSwapAt, now - lastSwapAt < .milliseconds(180) {
            return
        }
        guard source != target,
            let from = optionOrder.kinds.firstIndex(of: source),
            let to = optionOrder.kinds.firstIndex(of: target),
            from != to
        else { return }
        if respectsCooldown { dragMonitor.lastSwapAt = now }
        withAnimation(OhmMotion.resolved(OhmMotion.tabs, reduceMotion: reduceMotion)) {
            optionOrder.move(source, to: target)
        }
    }
}

/// A small capsule that reads as part of the bar it sits in.
private struct OrbitMobilePromptOptionStyle: ButtonStyle {
    let isPlain: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelIconToTitleSpacing(6)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(minHeight: 34)
            .contentShape(.capsule)
            .opacity(isEnabled ? 1 : 0.4)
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
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Retry") { retry(mac.id) }
                    .disabled(isRetrying)
            }
            .font(.footnote)
            .padding(.horizontal, 4)
        }
    }

    private func retry(_ macID: UUID) {
        guard let ask = model.askStore else { return }
        isRetrying = true
        Task {
            _ = await ask.fetchProviderSettings(scope: .linkedMac(macID), forceRefresh: true)
            isRetrying = false
        }
    }
}
