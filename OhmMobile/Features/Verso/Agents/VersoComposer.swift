import SwiftUI
import UniformTypeIdentifiers

/// The message field of a run, or of a new one: the words, what goes with them, and one chip for where they run.
struct VersoComposer: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    /// The run it speaks to. Nil begins one, which opens once sent.
    let run: UUID?

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var isDropTargeted = false
    @State private var dictation = VersoDictation()
    @State private var scratchpads = OrbitAskScratchpadStore.shared

    private var isIPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var isKeyboardShown: Bool { model.presentation.isKeyboardShown }
    private var padKey: OrbitAskScratchpadStore.Key { .init(chatID: run, turnID: nil) }
    private var showsPad: Bool { isIPad && scratchpads.isComposerOpen(for: run) }
    /// An answer goes with neither chip, and over the keyboard the room is the transcript's.
    private var showsChips: Bool { model.pendingQuestion == nil && (run == nil || !isKeyboardShown) }
    /// The last turn's own pad, which the field's takes the place of.
    private var inlinePadTurnID: UUID? {
        guard let run, let turn = model.askStore?.threadContentSnapshot(run)?.turns.last, !turn.state.isRunning,
            OrbitAskMarkdown.strippingScratchpad(from: turn.reply, isStreaming: false).showsScratchpad
        else { return nil }
        return turn.id
    }
    private var bottomClearance: CGFloat {
        if showsPad { return OrbitAskScratchpadView.toolsHeight }
        return horizontalSizeClass != .regular || isKeyboardShown ? 8 : 24
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 8) {
            if let run, let ask = model.askStore {
                OrbitMobileSubagentsPill(ask: ask, chatID: run) { model.open(run: $0) }
            }
            OrbitMobileAskProblems(model: model)
            if let run, let ask = model.askStore {
                OrbitAskQueuedFollowUpsStrip(ask: ask, threadID: run) { model.shownChatID == run }
            }
            OrbitMobileAskQuestion(model: model)
            OrbitMobileAskTabs(model: model)
            OrbitMobileAskDraftAttachments(model: model)
            if showsPad { pad } else { field }
        }
        .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: model.pendingQuestion?.id)
        .frame(maxWidth: OrbitMobileAskConversation.readingWidth)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, bottomClearance)
        .frame(maxWidth: .infinity)
        .gesture(OrbitMobileKeyboardDismissPan(isEnabled: isKeyboardShown))
        .background {
            // Gone before the field's glass, which would show it behind the words.
            let ground = OrbitMobileAskConversation.ground
            VStack(spacing: 0) {
                LinearGradient(colors: [ground.opacity(0), ground], startPoint: .top, endPoint: .bottom)
                    .frame(height: 28)
                ground
            }
            .padding(.top, -20)
            .ignoresSafeArea(.container, edges: .bottom)
            .allowsHitTesting(false)
        }
        .background {
            if model.shownChatSummary?.isRunning == true {
                Button("Stop") { model.stopReply() }
                    .keyboardShortcut(".", modifiers: .command).opacity(0).accessibilityHidden(true)
            }
        }
        .onChange(of: scenePhase) { _, phase in if phase != .active { dictation.stop() } }
        .onDisappear { dictation.stop() }
    }

    // MARK: - Actions - Subviews

    @ViewBuilder
    private var field: some View {
        let shape = RoundedRectangle(cornerRadius: 24)
        if showsChips {
            GlassEffectContainer(spacing: 8) {
                OrbitAskChipFlow(spacing: 8) {
                    VersoTargetChip(model: model)
                    suggestionChip
                    pageChip
                }
            }
            .task(id: scenePhase == .active ? model.suggestedMac : nil) {
                if scenePhase == .active, let mac = model.suggestedMac {
                    await model.askStore?.keepRemoteProvidersFresh(for: mac)
                }
            }
        }
        HStack(alignment: .bottom, spacing: 8) {
            OrbitMobileAskAddButton(model: model).padding(.bottom, 9)
            OrbitMobilePromptField(model: model).padding(.vertical, 13)
            Group {
                if isIPad { glyph("Scratch Pad", symbol: "pencil.and.scribble", action: openPad) }
                if VersoDictation.isAvailable, dictation.isOn || !model.hasPrompt {
                    glyph(
                        dictation.isOn ? "Stop Dictating" : "Dictate", symbol: dictation.isOn ? "mic.fill" : "mic",
                        isOn: dictation.isOn
                    ) { dictation.toggle(in: model) }
                }
                OrbitMobilePromptButton(model: model)
            }
            .padding(.bottom, 9)
        }
        .padding(.horizontal, 9)
        .frame(minHeight: 48, alignment: .bottom).fixedSize(horizontal: false, vertical: true)
        .clipShape(shape)
        .glassEffect(.regular.interactive(), in: shape)
        .overlay {
            if isDropTargeted { shape.strokeBorder(Color.accentColor, lineWidth: 2).allowsHitTesting(false) }
        }
        .onDrop(of: [.image, .fileURL, .data], isTargeted: $isDropTargeted) { providers in
            guard OrbitMobileAskAttachmentImporter.shouldImportAsAttachments(providers, forPaste: false) else {
                return false
            }
            model.askWindow.attachments.importProviders(providers, in: model)
            return true
        }
    }

    private func glyph(
        _ title: LocalizedStringKey, symbol: String, isOn: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(title, systemImage: symbol, action: action)
            .labelStyle(.iconOnly)
            .foregroundStyle(isOn ? AnyShapeStyle(OhmStatusTone.danger.color) : AnyShapeStyle(.secondary))
            .symbolEffect(.pulse, isActive: isOn && !reduceMotion)
            .frame(width: 30, height: 30)
            .contentShape(.circle.inset(by: -7))
            .buttonStyle(.plain)
    }

    /// The page that goes along, by the address Super Copy hands out, until it is taken out.
    @ViewBuilder
    private var pageChip: some View {
        if model.attachesPage, let page = model.askPageContext {
            let title = page.displayTitle.isEmpty ? String(localized: "This Page") : page.displayTitle
            VersoAttachmentChip(title: title) {
                if let tab = page.tabID.flatMap(model.attachableTab) {
                    OrbitMobileTabFavicon(
                        tab: tab, favicons: model.browser.core.state.favicons, size: 15, cornerRadius: 3.5)
                }
            } onRemove: {
                model.setAttachesPage(false)
            }
        }
    }

    /// The folder the message seems to be about, which a tap takes.
    @ViewBuilder
    private var suggestionChip: some View {
        if let ask = model.askStore, let suggestion = model.folderSuggestion {
            VersoAttachmentChip(title: ask.label(of: suggestion.folder), dial: ask.shownDial(in: suggestion.folder)) {
                Image(systemName: "folder.badge.plus")
            } onRemove: {
                model.dismissFolderSuggestion()
            } onTake: {
                model.chooseFolder(suggestion.folder)
            }
            .accessibilityHint(Text(verbatim: suggestion.reason.label))
        }
    }

    private var pad: some View {
        OrbitAskScratchpadView(
            key: padKey, origin: model.scratchpadOrigin,
            onClose: {
                if let inlinePadTurnID { scratchpads.dismissTurn(inlinePadTurnID) }
                scratchpads.setComposerOpen(false, for: run)
            },
            onSend: { url, origin in
                model.sendScratchpad(url, key: .init(chatID: origin.chatID, turnID: nil), from: origin)
            })
    }

    // MARK: - Actions

    private func openPad() {
        if let run, let inlinePadTurnID {
            scratchpads.adoptDrawing(from: .init(chatID: run, turnID: inlinePadTurnID), to: padKey)
        }
        scratchpads.setComposerOpen(true, for: run)
    }
}
