import OhmCore
import SwiftUI
import UIKit

/// The words of the next prompt. It takes the keyboard once tapped, or when the presentation asks it to.
struct OrbitMobilePromptField: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    var onFocusTap: (() -> Void)?
    @State private var isFocused = false
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(AskFollowUpBehavior.storageKey) private var followUpBehavior = AskFollowUpBehavior.standard

    private var isRunning: Bool { model.shownChatSummary?.isRunning == true }
    private var prompt: String {
        if isRunning { return followUpBehavior.placeholder }
        return model.shownChatSummary?.hasTurns == true
            ? String(localized: "Follow up…") : String(localized: "Ask anything, @ for tabs")
    }
    private var promptColor: UIColor {
        UIColor.label.withAlphaComponent(colorScheme == .dark ? 0.76 : 0.64)
    }

    // MARK: - Body

    var body: some View {
        let mentionSelection = OrbitMobileMentionSelection.state(for: model)
        let importer = OrbitMobileAskAttachmentImporter.state(for: model)
        OrbitMobilePromptEditor(
            text: Binding(get: { model.askDraft }, set: { model.send(.typedPrompt($0)) }),
            placeholder: prompt,
            placeholderColor: promptColor,
            isFocused: $isFocused,
            maxLines: 6,
            onSubmit: { isAlternate in
                if !isAlternate, let tab = mentionSelection.activeTab(for: model) {
                    model.attachMentionedTab(tab.id)
                    mentionSelection.reset()
                } else {
                    model.sendPrompt(steers: isRunning && followUpBehavior.resolved(alternate: isAlternate).steers)
                }
            },
            onMoveSelection: { delta in
                mentionSelection.move(by: delta, in: model)
            },
            onEscape: {
                if mentionSelection.dismiss(for: model) { return true }
                if isRunning {
                    model.stopReply()
                    return true
                }
                return false
            },
            onStop: {
                guard isRunning else { return false }
                model.stopReply()
                return true
            },
            onImportProviders: { providers in
                importer.importProviders(providers, in: model)
            },
            onFocusTap: onFocusTap
        )
        .onChange(of: model.askDraft) { _, draft in
            mentionSelection.sync(with: draft)
        }
        .onChange(of: model.presentation.promptWantsFocus && !isFocused, initial: true) { _, wants in
            if wants { isFocused = true }
        }
        .onChange(of: model.presentation.promptWantsFocus && isFocused, initial: true) { _, hasIt in
            if hasIt { model.send(.promptWantsFocus(false)) }
        }
    }
}

/// Grows with what it holds.
struct OrbitMobileGrowingField: ViewModifier {
    var minHeight: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .frame(minHeight: minHeight, alignment: .bottom)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Send, or Stop while a reply is running and nothing is typed.
struct OrbitMobilePromptButton: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    @AppStorage(AskFollowUpBehavior.storageKey) private var followUpBehavior = AskFollowUpBehavior.standard

    private var isRunning: Bool { model.shownChatSummary?.isRunning == true }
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
    @State private var showsFolderPicker = false
    @State private var showsModels = false
    @State private var showsEfforts = false
    @State private var editedFolder: AskFolder?
    @State private var browsedMac: BrowserAskHost?
    @State private var isPairingMac = false

    private var ask: AskSessionStore? { model.askStore }
    private var isCompact: Bool { horizontalSizeClass != .regular }
    private var isRunning: Bool { model.shownChatSummary?.isRunning == true }
    /// The Mac whose models show, while the app is in front.
    private var shownMacID: UUID? { scenePhase == .active ? model.askMac?.id : nil }
    private var isTargetReachable: Bool { model.askTargetIsReachable }
    // MARK: - Body

    var body: some View {
        let resolvedSelection = model.askSelection
        let permissions = model.askMac.flatMap { ask?.settingsSnapshot(for: $0.id)?.permissions }
        let visible = visibleOptions(selection: resolvedSelection, permissions: permissions)
        let macID = model.askMac?.id
        let isRefreshing = macID.map { ask?.refreshingRemoteHosts.contains($0) == true } ?? false
        let silence = macID.flatMap { ask?.silence(of: $0) }
        ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: isInCard ? 0 : 8) {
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
                let attaches = model.attachesPage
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
                                model.selectTab(tabID)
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
        let summary = model.shownChatSummary
        let hasStarted = summary.map { $0.hasTurns || $0.remoteSessionID != nil } ?? false
        let lockedToHost = isRunning && summary?.lifecycleState != .unreachable
        return Button {
            showsFolderPicker = true
        } label: {
            folderLabel(ask)
        }
        .ohmPopover(isPresented: $showsFolderPicker, arrowEdge: .bottom) {
            VStack(spacing: 0) {
                OrbitAskFolderPicker(
                    ask: ask, selected: folder, isRunning: lockedToHost, onSelect: model.chooseFolder,
                    chatID: summary?.id, locksLocalHostSwitch: hasStarted, showsViewScreen: true,
                    onChooseOther: { browsedMac = $0 },
                    onEditFolder: { editedFolder = $0 },
                    onConnectMac: model.pairedMacs.isEmpty && deviceLink != nil
                        ? {
                            isPairingMac = true
                            deviceLink?.startLinking()
                        } : nil,
                    onDismiss: { showsFolderPicker = false })
                if isCompact, let mac, let permissions {
                    Divider()
                    compactFolderExtras(mac: mac, permissions: permissions, folder: folder, ask: ask)
                }
            }
        }
        .contextMenu {
            folderContextMenu(mac: mac, permissions: permissions, folder: folder, ask: ask)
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

    private func compactFolderExtras(
        mac: BrowserLinkedDevice, permissions: AskPermissions, folder: AskFolder, ask: AskSessionStore
    ) -> some View {
        HStack(spacing: 8) {
            Menu {
                Picker(
                    "Agent permissions",
                    selection: Binding(get: { permissions.dial }, set: { model.setPermissions($0, on: mac) })
                ) {
                    ForEach(TrustDialMode.allCases, id: \.self) {
                        Label($0.title, systemImage: $0.symbolName).tag($0)
                    }
                }
                .pickerStyle(.inline).labelsHidden()
                .labelStyle(.titleAndIcon)
            } label: {
                Label(permissions.dial.title, systemImage: permissions.dial.symbolName)
                    .font(.subheadline)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            .disabled(!mac.isReachable || ask.silence(of: mac.id) != nil)
            Spacer(minLength: 4)
            if folder.path != nil {
                Button("Folder Settings…", systemImage: "gearshape") {
                    showsFolderPicker = false
                    editedFolder = folder
                }
                .font(.subheadline)
                .buttonStyle(.plain)
                .labelStyle(.titleAndIcon)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: OrbitFlyout.rowHeight)
    }

    @ViewBuilder
    private func folderContextMenu(
        mac: BrowserLinkedDevice?, permissions: AskPermissions?, folder: AskFolder, ask: AskSessionStore
    ) -> some View {
        Group {
            if isCompact, let mac, let permissions {
                Menu("Agent permissions", systemImage: permissions.dial.symbolName) {
                    Picker(
                        "Agent permissions",
                        selection: Binding(get: { permissions.dial }, set: { model.setPermissions($0, on: mac) })
                    ) {
                        ForEach(TrustDialMode.allCases, id: \.self) {
                            Label($0.title, systemImage: $0.symbolName).tag($0)
                        }
                    }
                    .pickerStyle(.inline).labelsHidden()
                    .labelStyle(.titleAndIcon)
                }
                .disabled(!mac.isReachable || ask.silence(of: mac.id) != nil)
            }
            if let mac, mac.isReachable {
                OrbitViewScreenButton(macID: mac.id, macName: mac.name)
            }
            if mac != nil, folder.path != nil {
                Button("Folder Settings…", systemImage: "gearshape") { editedFolder = folder }
            }
        }
        .labelStyle(.titleAndIcon)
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
                    providers: model.askProviders, selectedProviderID: selection.provider.id,
                    selectedModelID: selection.model?.id,
                    onSelect: { provider, choice in
                        model.chooseModel(
                            providerID: provider.id, modelID: choice.id,
                            effortID: ask?.effort(for: choice, of: provider.id, on: model.askMac?.id))
                    },
                    onOpenSettings: model.askMac == nil ? { _ in model.openSettings(section: .aiAndMemory) } : nil,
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
            .opacity(isEnabled ? 1 : 0.4)
            .background(.fill.tertiary.opacity(isPlain && configuration.isPressed ? 1 : 0), in: .capsule)
            .glassEffect(isPlain ? .identity : .regular.interactive(isEnabled), in: .capsule)
            .padding(.vertical, 5)
            .contentShape(.capsule)
            .padding(.vertical, -5)
            .hoverEffect(.highlight, isEnabled: isPlain)
    }
}

/// Where the next prompt runs, by name. Its menu holds the Mac, the folder, the model, its effort and the permissions.
struct VersoTargetChip: View {
    // MARK: - Types

    private enum Panel: Identifiable, Hashable {
        case folders
        case models
        case browser(BrowserAskHost)
        case settings(AskFolder)
        case pairing
        var id: Self { self }
        var isSheet: Bool { self != .folders && self != .models }
    }

    // MARK: - Variables

    let model: MobileBrowserRootModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var panel: Panel?

    private var deviceLink: DeviceLinkSessionStore? { model.ohm?.intelligence?.deviceLink }
    private var sheet: Binding<Panel?> {
        Binding(get: { panel?.isSheet == true ? panel : nil }, set: { if $0 == nil { close() } })
    }

    // MARK: - Body

    var body: some View {
        if let ask = model.askStore {
            let mac = model.askMac
            let isOffline = mac?.isReachable == false
            Menu {
                items(ask, mac: mac).labelStyle(.titleAndIcon)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isOffline ? "wifi.slash" : mac?.symbol ?? "iphone").imageScale(.small)
                    Text(verbatim: mac?.name ?? String(localized: "On-Device")).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption2.bold()).foregroundStyle(.secondary)
                }
                .font(.subheadline)
                .padding(.horizontal, 12)
                .frame(height: 34)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .layoutPriority(1)
            .accessibilityLabel(Text("Runs On"))
            .accessibilityValue(Text(verbatim: mac?.name ?? String(localized: "On-Device")))
            .ohmPopover(isPresented: shows(.folders), arrowEdge: .bottom) { folders(ask) }
            .ohmPopover(isPresented: shows(.models), arrowEdge: .bottom) { models(ask, mac: mac) }
            .sheet(item: sheet) { panel in
                switch panel {
                case .browser(let host): OrbitAskFolderBrowser(ask: ask, mac: host, onChoose: model.chooseFolder)
                case .settings(let folder): OrbitAskFolderSettings(folder, ask: ask)
                case .pairing: if let deviceLink { BrowserDeviceLinkingView(deviceLink: deviceLink) }
                case .folders, .models: EmptyView()
                }
            }
            .onChange(of: deviceLink?.linking == .idle) { _, isIdle in if isIdle, panel == .pairing { panel = nil } }
            .task(id: scenePhase == .active ? mac?.id : nil) {
                if scenePhase == .active, let id = mac?.id { await ask.keepRemoteProvidersFresh(for: id) }
            }
        }
    }

    // MARK: - Actions - Subviews

    @ViewBuilder
    private func items(_ ask: AskSessionStore, mac: BrowserLinkedDevice?) -> some View {
        let run = model.shownChatSummary
        let isFixed = run?.isRunning == true || !model.askTargetIsReachable
        // A run that began stays where it is, and moves from the menu under its title.
        if run?.hasTurns != true, run?.remoteSessionID == nil {
            Picker("Runs On", selection: Binding(get: { mac?.id }, set: choose)) {
                if model.canAskLocally { Label("On-Device", systemImage: "iphone").tag(UUID?.none) }
                ForEach(model.pairedMacs) { mac in
                    Label(
                        mac.isReachable ? mac.name : String(localized: "\(mac.name) (Offline)"),
                        systemImage: mac.isReachable ? mac.symbol : "wifi.slash"
                    ).tag(Optional(mac.id))
                }
            }
            .pickerStyle(.inline).labelsHidden()
        }
        if model.pairedMacs.isEmpty, deviceLink != nil {
            Button("Connect to a Mac", systemImage: "desktopcomputer") {
                panel = .pairing
                deviceLink?.startLinking()
            }
        }
        Section {
            if mac != nil {
                Button(ask.name(of: model.askFolder), systemImage: "folder") { panel = .folders }
            }
            if let (provider, chosen, effortID) = model.askSelection {
                Button(chosen?.title ?? provider.title, systemImage: "cpu") { panel = .models }.disabled(isFixed)
                if let chosen, chosen.efforts.count > 1 {
                    let effort = chosen.efforts.first { $0.id == effortID } ?? chosen.efforts[0]
                    Menu(effort.title, systemImage: effort.gauge(in: chosen.efforts)) {
                        let selection = Binding(
                            get: { effort.id },
                            set: { model.chooseModel(providerID: provider.id, modelID: chosen.id, effortID: $0) })
                        Picker("Reasoning effort", selection: selection) {
                            ForEach(chosen.efforts) {
                                Label($0.title, systemImage: $0.gauge(in: chosen.efforts)).tag($0.id)
                            }
                        }
                        .pickerStyle(.inline).labelStyle(.titleAndIcon)
                    }
                    .disabled(isFixed)
                }
            }
            if let mac, let dial = ask.settingsSnapshot(for: mac.id)?.permissions?.dial {
                Menu(dial.title, systemImage: dial.symbolName) {
                    let selection = Binding(get: { dial }, set: { model.setPermissions($0, on: mac) })
                    Picker("Agent permissions", selection: selection) {
                        ForEach(TrustDialMode.allCases, id: \.self) {
                            Label($0.title, systemImage: $0.symbolName).tag($0)
                        }
                    }
                    .pickerStyle(.inline).labelStyle(.titleAndIcon)
                }
                .disabled(!mac.isReachable || ask.silence(of: mac.id) != nil)
            }
        }
        if let mac {
            if let silence = ask.silence(of: mac.id) {
                Button(silence, systemImage: "arrow.clockwise") {
                    Task { await ask.refreshRemoteProviders(for: mac.id, forceRefresh: true) }
                }
            }
            if mac.isReachable { OrbitViewScreenButton(macID: mac.id, macName: mac.name) }
        }
    }

    private func folders(_ ask: AskSessionStore) -> some View {
        let run = model.shownChatSummary
        return OrbitAskFolderPicker(
            ask: ask, selected: model.askFolder,
            isRunning: run?.isRunning == true && run?.lifecycleState != .unreachable, onSelect: model.chooseFolder,
            chatID: run?.id, locksLocalHostSwitch: run.map { $0.hasTurns || $0.remoteSessionID != nil } ?? false,
            showsViewScreen: true, onChooseOther: { panel = .browser($0) }, onEditFolder: { panel = .settings($0) },
            onDismiss: { if panel == .folders { panel = nil } })
    }

    @ViewBuilder
    private func models(_ ask: AskSessionStore, mac: BrowserLinkedDevice?) -> some View {
        if let (provider, chosen, _) = model.askSelection {
            OrbitAskModelPicker(
                providers: model.askProviders, selectedProviderID: provider.id, selectedModelID: chosen?.id,
                onSelect: { provider, choice in
                    model.chooseModel(
                        providerID: provider.id, modelID: choice.id,
                        effortID: ask.effort(for: choice, of: provider.id, on: mac?.id))
                },
                onOpenSettings: mac == nil ? { _ in model.openSettings(section: .aiAndMemory) } : nil,
                onOpenDevices: { model.openSettings(section: .devices) },
                onDismiss: { if panel == .models { panel = nil } }
            )
            .task {
                if let id = mac?.id {
                    await ask.refreshRemoteProviders(for: id)
                } else if model.canAskLocally {
                    await ask.refreshProviders()
                }
            }
        }
    }

    // MARK: - Actions

    private func shows(_ popover: Panel) -> Binding<Bool> {
        Binding(get: { panel == popover }, set: { if !$0, panel == popover { panel = nil } })
    }

    private func choose(_ macID: UUID?) { model.chooseFolder(AskFolder(hostID: macID)) }

    private func close() {
        if panel == .pairing { deviceLink?.stopLinking() }
        panel = nil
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
        if let ask = model.askStore, let question = model.pendingQuestion, let chatID = model.shownChatID {
            OrbitAskQuestionCard(
                request: question, delivery: ask.answerDeliveries[question.id], maxContentHeight: maxContentHeight,
                onSubmit: { ask.respondToQuestion(question.id, for: chatID, answers: $0, submitted: true) },
                onCancel: { ask.respondToQuestion(question.id, for: chatID, answers: [], submitted: false) }
            )
            .id(question.id)
            .transition(OhmMotion.inPlaceTransition)
        }
    }
}

/// Removable picture thumbnails (with loading placeholders and full-screen preview) and chips for elements or files
/// in the mobile Ask composer draft.
struct OrbitMobileAskDraftAttachments: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    var edgeInset: CGFloat = 0

    // MARK: - Body

    var body: some View {
        if let ask = model.askStore {
            let key = model.askDraftKey
            let elements = ask.elements(for: key)
            let files = ask.attachments(for: key)
            let pictures = files.filter(\.isImage)
            let otherFiles = files.filter { !$0.isImage }
            let loading = OrbitMobileAskAttachmentImporter.state(for: model).loading(for: key)
            if !pictures.isEmpty || !loading.isEmpty || !elements.isEmpty || !otherFiles.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    if !pictures.isEmpty || !loading.isEmpty {
                        OrbitMobileDraftImageStrip(
                            pictures: pictures,
                            loading: loading,
                            edgeInset: edgeInset,
                            onRemove: { model.removeDraftAttachment($0) }
                        )
                    }
                    if !elements.isEmpty || !otherFiles.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            GlassEffectContainer(spacing: 8) {
                                HStack(spacing: 8) {
                                    ForEach(elements) { element in
                                        chip(
                                            title: element.title,
                                            symbol: "chevron.left.forwardslash.chevron.right"
                                        ) {
                                            ask.setElements(elements.filter { $0.id != element.id }, for: key)
                                        }
                                    }
                                    ForEach(otherFiles) { file in
                                        chip(title: file.filename, symbol: file.symbolName) {
                                            model.removeDraftAttachment(file)
                                        }
                                    }
                                }
                            }
                        }
                        .contentMargins(.horizontal, edgeInset, for: .scrollContent)
                        .scrollClipDisabled()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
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
                .frame(width: 34, height: 34)
                .contentShape(.circle)
                .buttonStyle(.plain)
        }
        .font(.subheadline)
        .padding(.leading, 12)
        .padding(.trailing, 2)
        .frame(minHeight: 34)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityElement(children: .contain)
    }
}

/// Says what keeps the next prompt from going or being kept, such as a Mac that is out of reach, which it tries again.
struct OrbitMobileAskProblems: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    @State private var isRetrying = false

    // MARK: - Body

    var body: some View {
        let problems = model.askProblems
        if !problems.isEmpty {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(problems, id: \.self) { Text(verbatim: $0) }
                }
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                if let mac = model.askMac, !mac.isReachable {
                    Button("Retry") { retry(mac.id) }.disabled(isRetrying)
                }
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
