import OhmCore
import SwiftUI
import UIKit

/// The words of the next prompt. It takes the keyboard once tapped, or when the presentation asks it to.
struct OrbitMobilePromptField: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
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
        let mentionSelection = model.askWindow.mentions
        let importer = model.askWindow.attachments
        OrbitMobilePromptEditor(
            text: Binding(get: { model.askDraft }, set: { model.askDraft = $0 }),
            placeholder: prompt,
            placeholderColor: promptColor,
            isFocused: $isFocused,
            maxLines: 6,
            onSubmit: { isAlternate in
                if !isAlternate, let tab = mentionSelection.activeTab(for: model) {
                    model.attachMentionedTab(tab.id)
                } else {
                    model.sendPrompt(steers: isRunning && followUpBehavior.resolved(alternate: isAlternate).steers)
                }
            },
            onMoveSelection: { mentionSelection.move(by: $0, in: model) },
            onEscape: { mentionSelection.dismiss(for: model) || stop() },
            onStop: stop,
            onImportProviders: { importer.importProviders($0, in: model) }
        )
        .onChange(of: model.askDraft) { mentionSelection.sync(with: $1) }
        .onChange(of: model.presentation.promptWantsFocus, initial: true) { _, wants in
            guard wants else { return }
            isFocused = true
            model.send(.promptWantsFocus(false))
        }
    }

    private func stop() -> Bool {
        guard isRunning else { return false }
        model.stopReply()
        return true
    }
}

/// Send, or Stop while a reply is running and nothing is typed.
struct OrbitMobilePromptButton: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    @AppStorage(AskFollowUpBehavior.storageKey) private var followUpBehavior = AskFollowUpBehavior.standard

    private var isRunning: Bool { model.shownChatSummary?.isRunning == true }

    // MARK: - Body

    var body: some View {
        if isRunning, !model.hasPrompt {
            button(String(localized: "Stop"), systemImage: "stop.fill", action: model.stopReply)
        } else if model.hasPrompt {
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

/// Where the next prompt runs, by name. Its menu holds the Mac, the folder, the model, its effort and the permissions.
struct VersoTargetChip: View {
    // MARK: - Types

    private enum PickerPanel { case folders, models }
    private enum Sheet: Identifiable, Hashable {
        case browser(BrowserAskHost)
        case settings(AskFolder)
        case pairing
        var id: Self { self }
    }

    // MARK: - Variables

    let model: MobileBrowserRootModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var panel: PickerPanel?
    @State private var sheet: Sheet?

    private var deviceLink: DeviceLinkSessionStore? { model.ohm?.intelligence?.deviceLink }
    private var localSymbol: String { UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone" }

    // MARK: - Body

    var body: some View {
        if let ask = model.askStore {
            let mac = model.askMac
            let isOffline = mac?.isReachable == false
            let folder = model.askFolder
            let name = folder.path == nil ? mac?.name ?? String(localized: "On-Device") : ask.label(of: folder)
            let dial = model.askChat.flatMap(ask.shownDial)
            Menu {
                items(ask, mac: mac).labelStyle(.titleAndIcon)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isOffline ? "wifi.slash" : mac?.symbol ?? localSymbol).imageScale(.small)
                    Text(verbatim: name).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: 200).fixedSize(horizontal: true, vertical: false)
                    if let dial { OrbitAskDialMark(dial: dial).foregroundStyle(.secondary) }
                    Image(systemName: "chevron.down").font(.caption2.bold()).foregroundStyle(.secondary)
                }
                .font(.subheadline).padding(.horizontal, 12).frame(height: 34).contentShape(.capsule)
            }
            .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .capsule)
            .accessibilityLabel(Text("Runs On"))
            .accessibilityValue(Text(verbatim: [name, dial?.title].compactMap(\.self).joined(separator: ", ")))
            .ohmPopover(isPresented: shows(.folders), arrowEdge: .bottom) { folders(ask) }
            .ohmPopover(isPresented: shows(.models), arrowEdge: .bottom) { models(ask, mac: mac) }
            .sheet(item: $sheet) { sheet in
                switch sheet {
                case .browser(let host): OrbitAskFolderBrowser(ask: ask, mac: host, onChoose: model.chooseFolder)
                case .settings(let folder): OrbitAskFolderSettings(folder, ask: ask)
                case .pairing: if let deviceLink { BrowserDeviceLinkingView(deviceLink: deviceLink) }
                }
            }
            .onChange(of: deviceLink?.linking == .idle) { _, isIdle in if isIdle, sheet == .pairing { sheet = nil } }
            .onChange(of: sheet) { last, next in
                if last == .pairing, next == nil, deviceLink?.linking != .idle { deviceLink?.stopLinking() }
            }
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
            Picker("Runs On", selection: Binding(get: { mac?.id }, set: { model.chooseFolder(AskFolder(hostID: $0)) }))
            {
                if model.canAskLocally { Label("On-Device", systemImage: localSymbol).tag(UUID?.none) }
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
                sheet = .pairing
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
                    Picker(AgentTerminology.shared.permissions, selection: selection) {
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
            showsViewScreen: true, onChooseOther: { sheet = .browser($0) }, onEditFolder: { sheet = .settings($0) },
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

    private func shows(_ popover: PickerPanel) -> Binding<Bool> {
        Binding(get: { panel == popover }, set: { if !$0, panel == popover { panel = nil } })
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

    // MARK: - Body

    var body: some View {
        if let ask = model.askStore {
            let key = model.askDraftKey
            let elements = ask.elements(for: key)
            let files = ask.attachments(for: key)
            let pictures = files.filter(\.isImage)
            let otherFiles = files.filter { !$0.isImage }
            let loading = model.askWindow.attachments.loading(for: key)
            if !files.isEmpty || !loading.isEmpty || !elements.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    if !pictures.isEmpty || !loading.isEmpty {
                        OrbitMobileDraftImageStrip(
                            pictures: pictures, loading: loading, onRemove: model.removeDraftAttachment)
                    }
                    if !elements.isEmpty || !otherFiles.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            GlassEffectContainer(spacing: 8) {
                                HStack(spacing: 8) {
                                    ForEach(elements) { element in
                                        VersoAttachmentChip(title: element.title) {
                                            Image(systemName: "chevron.left.forwardslash.chevron.right")
                                        } onRemove: {
                                            ask.setElements(elements.filter { $0.id != element.id }, for: key)
                                        }
                                    }
                                    ForEach(otherFiles) { file in
                                        VersoAttachmentChip(title: file.filename) {
                                            Image(systemName: file.symbolName)
                                        } onRemove: {
                                            model.removeDraftAttachment(file)
                                        }
                                    }
                                }
                            }
                        }
                        .scrollClipDisabled()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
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
                } else if let id = model.shownChatID, model.askStore?.transit(of: id)?.canStop == true {
                    Button("Cancel") { model.askStore?.stopMove(of: id) }
                }
            }
            .font(.footnote).monospacedDigit().padding(.horizontal, 4)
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
