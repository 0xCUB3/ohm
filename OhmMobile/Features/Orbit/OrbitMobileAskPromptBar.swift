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
        let mentionSelection = OrbitMobileMentionSelection.state(for: model)
        let importer = OrbitMobileAskAttachmentImporter.state(for: model)
        OrbitMobilePromptEditor(
            text: Binding(get: { model.askDraft }, set: { model.askDraft = $0 }),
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
            }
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
