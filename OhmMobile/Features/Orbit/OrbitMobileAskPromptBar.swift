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

    private var isRunning: Bool { model.shownChat?.isRunning == true }

    private var prompt: LocalizedStringKey {
        if isRunning { return "Queue a follow-up…" }
        return model.shownChat?.turns.isEmpty == false ? "Follow up…" : "Ask anything, @ for tabs"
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
            guard press.modifiers.isEmpty else { return .ignored }
            if let tab = model.mentionedTabs.first {
                model.attachMentionedTab(tab.id)
            } else {
                model.sendPrompt()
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

    private var isRunning: Bool { model.shownChat?.runningTurn != nil }
    private var hasDraft: Bool {
        !model.presentation.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Body

    var body: some View {
        if isRunning, !hasDraft {
            button("Stop", systemImage: "stop.fill", action: model.stopReply)
        } else if hasDraft {
            button(isRunning ? "Queue Follow-Up" : "Send", systemImage: "arrow.up", isEnabled: model.canSendPrompt) {
                model.sendPrompt()
            }
            .contextMenu {
                if isRunning {
                    Button("Queue Follow-Up", systemImage: "arrow.turn.down.right") { model.sendPrompt() }
                    Button("Steer Now", systemImage: "arrow.up.circle") { model.sendPrompt(steers: true) }
                }
            }
        }
    }

    private func button(
        _ title: LocalizedStringKey, systemImage: String, isEnabled: Bool = true, action: @escaping () -> Void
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

/// What the next prompt goes with: the page, the Mac that runs it, the model
/// and its effort.
struct OrbitMobilePromptOptions: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel

    private var ask: AskSessionStore? { model.askStore }
    private var isRunning: Bool { model.shownChat?.isRunning == true }

    private var providers: [BrowserAskProvider] {
        model.askMac.flatMap { ask?.providers(for: $0.id) } ?? []
    }

    /// The provider and model the next prompt runs on.
    private var selection: (provider: BrowserAskProvider, model: BrowserAskModel?, effortID: String?)? {
        guard let ask else { return nil }
        let chat = model.shownChat
        let defaults = ask.defaultSelection(for: model.askMac?.id)
        guard
            let provider = ask.provider(chat?.providerID ?? defaults.providerID, for: model.askMac?.id)
                ?? providers.first(where: \.isReady) ?? providers.first
        else { return nil }
        let id = chat?.modelID ?? defaults.modelID
        let chosen = provider.models.first { $0.id == id } ?? provider.defaultModel
        return (provider, chosen, chat?.effortID ?? defaults.effortID ?? chosen?.defaultEffortID)
    }

    // MARK: - Body

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if let page = model.askPageContext { pageToggle(page) }
                if model.pairedMacs.count > 1 || model.askMac?.isReachable == false { macMenu }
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
            .buttonStyle(OrbitMobilePromptOptionStyle())
            .menuStyle(.button)
        }
        .scrollClipDisabled()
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

    private var macMenu: some View {
        Menu {
            Picker(
                "Mac",
                selection: Binding(get: { model.askMac?.id }, set: { if let id = $0 { model.chooseMac(id) } })
            ) {
                ForEach(model.pairedMacs) { mac in
                    Label(
                        mac.isReachable ? mac.name : String(localized: "\(mac.name) (Offline)"),
                        systemImage: mac.symbol
                    )
                    .tag(Optional(mac.id))
                    .selectionDisabled(!mac.isReachable)
                }
            }
        } label: {
            Label(
                model.askMac?.name ?? String(localized: "Mac"),
                systemImage: model.askMac?.isReachable == false
                    ? "wifi.slash" : model.askMac?.symbol ?? "desktopcomputer")
        }
        .disabled(isRunning)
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
        Menu {
            ForEach(providers) { provider in
                Section(provider.title) {
                    if !provider.isReady || provider.models.isEmpty {
                        Label(provider.status ?? provider.readiness.title, systemImage: "exclamationmark.circle")
                    } else if provider.models.count > 8 {
                        modelChoices(provider.models.filter(\.isDefault), from: provider, chosen: selection)
                        let groups = Dictionary(grouping: provider.models.filter { !$0.isDefault }) {
                            $0.id.contains("/") ? String($0.id.prefix { $0 != "/" }) : provider.title
                        }
                        ForEach(groups.keys.sorted(), id: \.self) { group in
                            Menu(group, systemImage: "folder") {
                                modelChoices(groups[group] ?? [], from: provider, chosen: selection)
                            }
                        }
                    } else {
                        modelChoices(provider.models, from: provider, chosen: selection)
                    }
                }
            }
            if let macID = model.askMac?.id {
                Divider()
                Button("Refresh Agents", systemImage: "arrow.clockwise") {
                    Task { await ask?.refreshRemoteProviders(for: macID, forceRefresh: true) }
                }
            }
        } label: {
            Label {
                Text(verbatim: selection.model?.title ?? selection.provider.title)
            } icon: {
                OrbitProviderIcon(
                    providerID: selection.provider.id, fallbackSymbol: selection.provider.symbol, size: 15)
            }
        }
        .disabled(isRunning || model.askMac?.isReachable != true)
        .accessibilityLabel(Text("Model: \(selection.model?.title ?? selection.provider.title)"))
    }

    private func modelChoices(
        _ models: [BrowserAskModel], from provider: BrowserAskProvider,
        chosen: (provider: BrowserAskProvider, model: BrowserAskModel?, effortID: String?)
    ) -> some View {
        ForEach(models) { choice in
            Button {
                let kept = model.shownChat?.effortID.flatMap { id in choice.efforts.first { $0.id == id } }
                model.chooseModel(
                    providerID: provider.id, modelID: choice.id, effortID: kept?.id ?? choice.defaultEffortID)
            } label: {
                if provider.id == chosen.provider.id, choice.id == chosen.model?.id {
                    Label(choice.title, systemImage: "checkmark")
                } else {
                    Label {
                        Text(verbatim: choice.title)
                    } icon: {
                        OrbitProviderIcon.menuImage(providerID: provider.id, fallbackSymbol: provider.symbol)
                    }
                }
            }
        }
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
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelIconToTitleSpacing(6)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(minHeight: 34)
            .contentShape(.capsule)
            .opacity(isEnabled ? 1 : 0.4)
            .glassEffect(.regular.interactive(isEnabled), in: .capsule)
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
