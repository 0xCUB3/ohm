import OhmCore
import SwiftUI
import UIKit

/// The words of the next prompt. It has the keyboard when the presentation says so, or, in an Ask tab, once tapped.
struct OrbitMobilePromptField: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    /// Whether the presentation decides who has the keyboard (as in the address field).
    let followsPresentation: Bool
    @FocusState private var isFocused: Bool
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(AskFollowUpBehavior.storageKey) private var followUpBehavior = AskFollowUpBehavior.standard

    private var isRunning: Bool { model.shownChat?.isRunning == true }
    private var prompt: String {
        if isRunning { return followUpBehavior.placeholder }
        return model.shownChat?.turns.isEmpty == false
            ? String(localized: "Follow up…") : String(localized: "Ask anything, @ for tabs")
    }
    private var promptColor: Color {
        colorScheme == .dark ? Color(uiColor: .label).opacity(0.74) : Color(uiColor: .secondaryLabel)
    }

    // MARK: - Body

    var body: some View {
        let mentionSelection = OrbitMobileMentionSelection.state(for: model)
        TextField(
            prompt,
            text: Binding(get: { model.presentation.draft }, set: { model.send(.typedPrompt($0)) }),
            prompt: Text(verbatim: prompt).foregroundStyle(promptColor),
            axis: .vertical
        )
        .lineLimit(1...6)
        .focused($isFocused)
        .onKeyPress(keys: [.upArrow, .downArrow], phases: .down) { press in
            guard press.modifiers.isEmpty else { return .ignored }
            return mentionSelection.move(by: press.key == .upArrow ? -1 : 1, in: model) ? .handled : .ignored
        }
        .onKeyPress(keys: [.escape], phases: .down) { press in
            guard press.modifiers.isEmpty else { return .ignored }
            if mentionSelection.dismiss(for: model) { return .handled }
            if isRunning {
                model.stopReply()
                return .handled
            }
            return .ignored
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "."), phases: .down) { press in
            guard press.modifiers == .command, isRunning else { return .ignored }
            model.stopReply()
            return .handled
        }
        .onKeyPress(keys: [.return], phases: .down) { press in
            let isAlternate = press.modifiers == .command
            guard press.modifiers.isEmpty || isAlternate else { return .ignored }
            if !isAlternate, let tab = mentionSelection.activeTab(for: model) {
                model.attachMentionedTab(tab.id)
                mentionSelection.reset()
            } else {
                model.sendPrompt(steers: isRunning && followUpBehavior.resolved(alternate: isAlternate).steers)
            }
            return .handled
        }
        .onChange(of: model.presentation.draft) { _, draft in
            mentionSelection.sync(with: draft)
        }
        .onChange(of: model.presentation.isFieldFocused, initial: true) { _, focused in
            if followsPresentation { isFocused = focused }
        }
        .onChange(of: isFocused) { _, focused in
            if followsPresentation { model.send(.focusChanged(focused)) }
        }
    }
}

/// Grows with what it holds while `grows`, and is `minHeight` tall otherwise, so a saved draft never swells a closed bar.
struct OrbitMobileGrowingField: ViewModifier {
    // MARK: - Variables

    var minHeight: CGFloat = 0
    var grows = true
    /// The room the content asks for, or 0 until it was first measured.
    @State private var needed: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var height: CGFloat? {
        guard grows else { return minHeight }
        return needed > 0 ? max(minHeight, needed) : nil
    }

    // MARK: - Body

    func body(content: Content) -> some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { height in
                withAnimation(needed > 0 ? OhmMotion.resolved(OhmMotion.micro, reduceMotion: reduceMotion) : nil) {
                    needed = height
                }
            }
            .frame(height: height, alignment: .bottom)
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

    // MARK: - Variables

    let model: MobileBrowserRootModel
    /// Whether they lie in the prompt's own card, which is their ground.
    var isInCard = false
    /// Horizontal outer margin to bleed through so pills scroll cleanly edge-to-edge on compact screens.
    var edgeInset: CGFloat = 0

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var showsModels = false
    @State private var showsEfforts = false
    @State private var editedFolder: AskFolder?
    @State private var browsedMac: BrowserAskHost?
    @State private var isPairingMac = false

    private var ask: AskSessionStore? { model.askStore }
    private var isCompact: Bool { horizontalSizeClass != .regular }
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
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: isInCard ? 0 : 8) {
                ForEach(visible) { kind in
                    optionView(for: kind, selection: resolvedSelection, permissions: permissions)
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
        .contentMargins(.horizontal, isInCard ? edgeInset : max(16, edgeInset), for: .scrollContent)
        .contentMargins(.vertical, 2, for: .scrollContent)
        .padding(.horizontal, -edgeInset)
        .padding(.vertical, -2)
        .task(id: shownMacID) { if let shownMacID { await ask?.keepRemoteProvidersFresh(for: shownMacID) } }
    }

    // MARK: - Actions - Subviews

    @ViewBuilder
    private func optionView(
        for kind: OptionKind,
        selection: ModelSelection?, permissions: AskPermissions?
    ) -> some View {
        switch kind {
        case .page:
            if let page = model.askPageContext {
                let attaches = model.presentation.conversation?.attachesPage == true
                let title = page.displayTitle.isEmpty ? String(localized: "This Page") : page.displayTitle
                let tab = page.tabID.flatMap { model.browser.shownSpace?.shownTab($0) }
                Button(
                    action: { model.setAttachesPage(!attaches) },
                    label: { pageLabel(title, tab: tab, attaches: attaches) }
                )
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
            }
        case .folder:
            if let ask {
                folderButton(ask, permissions: permissions)
            }
        case .permissions:
            if let mac = model.askMac, let permissions {
                permissionMenu(permissions, on: mac)
            }
        case .model:
            if let selection {
                modelButton(selection)
            }
        case .effort:
            if let selection, let chosen = selection.model, chosen.efforts.count > 1,
                let effort = chosen.efforts.first(where: { $0.id == selection.effortID }) ?? chosen.efforts.first
            {
                effortButton(chosen, provider: selection.provider, effort: effort)
            }
        }
    }

    private func pageLabel(_ title: String, tab: TabStateModel?, attaches: Bool) -> some View {
        Label {
            Text(verbatim: title).lineLimit(1).truncationMode(.tail).frame(maxWidth: 140)
        } icon: {
            if let tab {
                OrbitMobileTabFavicon(
                    tab: tab, favicons: model.browser.core.state.favicons, size: 15, cornerRadius: 3.5
                )
                .opacity(attaches ? 1 : 0.45)
            } else {
                Image(systemName: attaches ? "text.page.fill" : "text.page")
            }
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

    private func folderButton(_ ask: AskSessionStore, permissions: AskPermissions?) -> some View {
        let folder = model.askFolder
        let mac = model.askMac
        let localHost = ask.hosts.first(where: { $0.id == nil })
        let hostName = mac?.name ?? localHost?.name ?? String(localized: "This Device")
        let deviceLink = model.ohm?.intelligence?.deviceLink
        return Menu {
            mobileHostChoices(ask: ask, selected: folder)
                .labelStyle(.titleAndIcon)
            if model.pairedMacs.isEmpty, let deviceLink {
                Divider()
                Button("Connect to a Mac", systemImage: "desktopcomputer") {
                    isPairingMac = true
                    deviceLink.startLinking()
                }
                .labelStyle(.titleAndIcon)
            }
            if isCompact, let mac, let permissions {
                Divider()
                Section("Agent permissions") {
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
                .disabled(!mac.isReachable || ask.silence(of: mac.id) != nil)
            }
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
        .sheet(
            isPresented: Binding(
                get: { isPairingMac && deviceLink?.linking != .idle && deviceLink != nil },
                set: { if !$0 { deviceLink?.stopLinking() } })
        ) {
            if let deviceLink { BrowserDeviceLinkingView(deviceLink: deviceLink) }
        }
        .onChange(of: deviceLink?.linking == .idle) { _, isIdle in if isIdle { isPairingMac = false } }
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
                let isUnavailable =
                    host.id != selected.hostID
                    && (lockedToHost || !host.isReachable || (hasStarted && selected.hostID == nil))
                let used = recents.filter { $0.hostID == host.id }.prefix(8)
                let isElsewhere = current.path == nil || current.hostID != host.id || used.contains(current)
                let folders = isElsewhere ? Array(used) : [current] + used
                Section {
                    Group {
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
                    }
                    .disabled(isUnavailable)
                    // Seeing a Mac's screen has nothing to do with where this chat runs.
                    if host.isReachable, let id = host.id {
                        OrbitViewScreenButton(macID: id, macName: host.name)
                    }
                } header: {
                    Text(verbatim: host.isReachable ? host.name : String(localized: "\(host.name) (Offline)"))
                }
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
            if OrbitProviderArtwork.matching(providerID: selection.provider.id) != nil {
                OrbitProviderIcon(
                    providerID: selection.provider.id, fallbackSymbol: selection.provider.symbol, size: 15)
            } else {
                Image(systemName: selection.provider.symbol == "cpu" ? "terminal" : selection.provider.symbol)
                    .font(.system(size: 15 * 0.82, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 15, height: 15, alignment: .center)
                    .accessibilityHidden(true)
            }
        }
    }

    private func modelButton(_ selection: ModelSelection) -> some View {
        Button(action: { showsModels = true }, label: { modelLabel(selection) })
            .disabled(isRunning || !isTargetReachable)
            .ohmPopover(isPresented: $showsModels, arrowEdge: .bottom) {
                OrbitAskModelPicker(
                    providers: providers, selectedProviderID: selection.provider.id,
                    selectedModelID: selection.model?.id,
                    onSelect: { provider, choice in
                        model.chooseModel(
                            providerID: provider.id, modelID: choice.id,
                            effortID: ask?.effort(for: choice, of: provider.id, on: model.askMac?.id))
                    },
                    onOpenSettings: { _ in model.openSettings(section: .aiAndMemory) },
                    onOpenDevices: { model.openSettings(section: .devices) },
                    onDismiss: { showsModels = false }
                )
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

    private func effortButton(
        _ chosen: BrowserAskModel, provider: BrowserAskProvider, effort: BrowserAskEffort
    ) -> some View {
        Button {
            showsEfforts = true
        } label: {
            Label(effort.title, systemImage: effort.gauge(in: chosen.efforts))
        }
        .disabled(isRunning || !isTargetReachable)
        .ohmPopover(isPresented: $showsEfforts, arrowEdge: .bottom) {
            OrbitAskEffortPicker(
                efforts: chosen.efforts, selectedEffortID: effort.id,
                onSelect: { model.chooseModel(providerID: provider.id, modelID: chosen.id, effortID: $0.id) },
                onDismiss: { showsEfforts = false })
        }
        .accessibilityLabel(Text("Reasoning effort"))
        .accessibilityValue(Text(verbatim: effort.title))
    }

    // MARK: - Actions - Options

    private func visibleOptions(selection: ModelSelection?, permissions: AskPermissions?) -> [OptionKind] {
        let base: [OptionKind] = isCompact ? [.page, .folder, .model, .effort] : OptionKind.allCases
        return base.filter { kind in
            switch kind {
            case .page: model.askPageContext != nil
            case .folder: ask != nil
            case .permissions: permissions != nil
            case .model: selection != nil
            case .effort: (selection?.model?.efforts.count ?? 0) > 1
            }
        }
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

/// The question the shown chat waits on, above the message field, which answers it as well.
struct OrbitMobileAskQuestion: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// What the keyboard and an iPhone on its side leave of the screen.
    private var maxContentHeight: CGFloat {
        if verticalSizeClass == .compact { return 96 }
        guard model.presentation.isKeyboardShown else { return 340 }
        return horizontalSizeClass == .regular ? 220 : 176
    }

    // MARK: - Body

    var body: some View {
        if let ask = model.askStore, let question = model.pendingQuestion, let chat = model.shownChat {
            OrbitAskQuestionCard(
                request: question, delivery: ask.answerDeliveries[question.id], maxContentHeight: maxContentHeight,
                onSubmit: { ask.respondToQuestion(question.id, for: chat.id, answers: $0, submitted: true) },
                onCancel: { ask.respondToQuestion(question.id, for: chat.id, answers: [], submitted: false) }
            )
            .id(question.id)
            .transition(OhmMotion.inPlaceTransition)
        }
    }
}

/// Compact removable chips for restored files and picked elements in the mobile Ask composer draft.
struct OrbitMobileAskDraftAttachments: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    var edgeInset: CGFloat = 0

    // MARK: - Body

    var body: some View {
        if let ask = model.askStore {
            let id = model.shownChat?.id
            let elements = ask.elements(for: id)
            let files = ask.attachments(for: id)
            if !elements.isEmpty || !files.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(elements) { element in
                            chip(
                                title: element.title,
                                symbol: "chevron.left.forwardslash.chevron.right"
                            ) {
                                ask.setElements(elements.filter { $0.id != element.id }, for: id)
                            }
                        }
                        ForEach(files) { file in
                            chip(title: file.filename, symbol: file.symbolName) {
                                ask.setAttachments(files.filter { $0.id != file.id }, for: id)
                            }
                        }
                    }
                }
                .contentMargins(.horizontal, edgeInset, for: .scrollContent)
                .scrollClipDisabled()
            }
        }
    }

    // MARK: - Actions - Subviews

    private func chip(title: String, symbol: String, onRemove: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(verbatim: title)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 160)
                .fixedSize(horizontal: true, vertical: false)
            Button("Remove \(title)", systemImage: "xmark", action: onRemove)
                .labelStyle(.iconOnly)
                .font(.caption.weight(.semibold))
                .frame(width: 28, height: 34)
                .contentShape(.rect)
                .buttonStyle(.plain)
        }
        .font(.subheadline)
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .frame(minHeight: 34)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityElement(children: .contain)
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
