import OhmCore
import SwiftUI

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
    // MARK: - Variables

    let model: MobileBrowserRootModel
    /// Whether they lie in the prompt's own card, which is their ground.
    var isInCard = false

    @Environment(\.scenePhase) private var scenePhase
    @State private var showsModels = false
    @State private var editedFolder: AskFolder?
    @State private var browsedMac: BrowserAskHost?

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

    // MARK: - Body

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: isInCard ? 0 : 8) {
                if let page = model.askPageContext { pageToggle(page) }
                if let ask { folderButton(ask) }
                if let mac = model.askMac, let permissions = ask?.settingsSnapshot(for: mac.id)?.permissions {
                    permissionMenu(permissions, on: mac)
                }
                if let selection {
                    modelMenu(selection)
                    if let chosen = selection.model, chosen.efforts.count > 1 {
                        effortMenu(chosen, provider: selection.provider, effortID: selection.effortID)
                    }
                } else if let macID = model.askMac?.id, ask?.refreshingRemoteHosts.contains(macID) == true,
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
        .scrollClipDisabled(!isInCard)
        .task(id: shownMacID) {
            if let shownMacID { await ask?.keepRemoteProvidersFresh(for: shownMacID) }
        }
    }

    // MARK: - Actions - Subviews

    private func pageToggle(_ page: BrowserAskPageContext) -> some View {
        let attaches = model.presentation.conversation?.attachesPage == true
        let title = page.displayTitle.isEmpty ? String(localized: "This Page") : page.displayTitle
        return Button {
            model.setAttachesPage(!attaches)
        } label: {
            Label {
                Text(verbatim: title).frame(maxWidth: 140).fixedSize(horizontal: true, vertical: false)
            } icon: {
                Image(systemName: attaches ? "text.page.fill" : "text.page")
            }
        }
        .foregroundStyle(attaches ? .primary : .secondary)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(attaches ? Text("Attached") : Text("Not attached"))
    }

    private func folderButton(_ ask: AskSessionStore) -> some View {
        let folder = model.askFolder
        let mac = model.askMac
        let macSymbol = mac?.isReachable == false ? "wifi.slash" : mac?.symbol ?? "desktopcomputer"
        return Menu {
            OrbitAskFolderChoices(
                ask: ask, selected: folder,
                isRunning: isRunning && model.shownChat?.lifecycleState != .unreachable, onSelect: model.chooseFolder,
                chatID: model.shownChat?.id,
                onChooseOther: { browsedMac = $0 })
            if folder.path != nil {
                Divider()
                Button("Folder Settings…", systemImage: "gearshape") { editedFolder = folder }
            }
        } label: {
            Label {
                HStack(spacing: 6) {
                    if folder.path != nil { Text(verbatim: ask.name(of: folder)) }
                    Text(verbatim: mac?.name ?? String(localized: "Mac"))
                        .foregroundStyle(folder.path == nil ? .primary : .secondary)
                }
            } icon: {
                Image(systemName: folder.path == nil || mac?.isReachable == false ? macSymbol : "folder")
            }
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
        } label: {
            Label(permissions.dial.title, systemImage: permissions.dial.symbolName)
        }
        .disabled(!mac.isReachable || ask?.silence(of: mac.id) != nil)
        .accessibilityLabel(Text("Agent permissions"))
        .accessibilityValue(Text(verbatim: permissions.dial.title))
    }

    private func modelMenu(
        _ selection: (provider: BrowserAskProvider, model: BrowserAskModel?, effortID: String?)
    ) -> some View {
        Button {
            showsModels = true
        } label: {
            Label {
                Text(verbatim: selection.model?.title ?? selection.provider.title)
            } icon: {
                OrbitProviderIcon(
                    providerID: selection.provider.id, fallbackSymbol: selection.provider.symbol, size: 15)
            }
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
        .accessibilityLabel(Text("Model: \(selection.model?.title ?? selection.provider.title)"))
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
        } label: {
            Label(effort?.title ?? "", systemImage: "gauge.with.dots.needle.50percent")
        }
        .disabled(isRunning || model.askMac?.isReachable != true)
        .accessibilityLabel(Text("Reasoning effort: \(effort?.title ?? "")"))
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
