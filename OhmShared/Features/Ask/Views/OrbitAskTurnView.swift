import SwiftUI

/// Single shared Ask turn view rendered on both macOS and iOS (full tab, side drawer,
/// and inline palette). Platform-specific actions (Finder reveal, NSOpenPanel folder
/// picking, memory deletion, Settings navigation) are supplied through optional closures.
struct OrbitAskTurnView: View {
    // MARK: - Variables

    let turn: BrowserAskTurn
    var isSteeredTurn: Bool = false
    var isRemoteHost: Bool = false
    var showsPrompt: Bool = true
    var isCompact: Bool = false
    var bodyFontSize: CGFloat = 14
    var resolvingApprovalIDs: Set<UUID> = []
    var approvalErrorsByID: [UUID: String] = [:]
    var pendingApprovalCount: Int = 0
    /// Off where the approval sits above the message field instead.
    var showsApproval = true
    let answer: (UUID, Bool, String?) -> Void
    var takeOver: (() -> Void)? = nil
    var retry: (() -> Void)? = nil
    /// Goes on with a turn that was running when Ohm quit.
    var continueTurn: (() -> Void)? = nil
    var retryBlocker: String? = nil
    var allowAlways: ((UUID) -> Void)? = nil
    var neverAllow: ((UUID) -> Void)? = nil
    /// The folder the chat works in, for the files a turn made there.
    var workspacePath: String? = nil
    var branch: (() -> Void)? = nil
    var onEditAndResend: ((String) -> Void)? = nil
    var onPickLocalFolder: ((@escaping (String) -> Void) -> Void)? = nil
    var onRevealPath: ((String) -> Void)? = nil
    var onRevealMemoryPath: ((String) -> Void)? = nil
    var onForgetMemory: ((String) -> Void)? = nil
    var onOpenSettings: (() -> Void)? = nil
    /// Opens a link in the reply, given the page the reply is about; false for
    /// one only the system opens, such as a mail address.
    var onOpenLink: ((URL, BrowserAskReadPage?) -> Bool)? = nil
    var remoteHostName: String? = nil
    var isRequestingRemoteAccess: Bool = false
    var hostAccessCommand: String? = nil
    var onRequestRemoteAccess: (() async -> (approved: Bool, message: String?))? = nil
    var showsShareButton: Bool = false
    /// Who answers, as a failure names it.
    var agentName: String = String(localized: "The agent")
    var readyProviders: [BrowserAskProvider] = []
    /// Switches the chat to a model and tries again.
    var chooseModel: ((BrowserAskProvider, BrowserAskModel) -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHoveringUser = false
    @State private var isHoveringReply = false
    @State private var isUserActionCopied = false
    @State private var isActionCopied = false
    @State private var isHostCommandCopied = false
    @State private var accessRequestNote: String?

    private var isSteered: Bool { turn.isSteered || isSteeredTurn }
    /// A reply that took no steps takes the place of its "Working" line, rather than losing it from above as it ends.
    private var showsTimeline: Bool { turn.hasWorkLog || (turn.state.isRunning && turn.reply.isEmpty) }

    private var showsUserActions: Bool {
        #if os(iOS)
            return true
        #else
            return isHoveringUser || isUserActionCopied
        #endif
    }

    private var showsReplyActions: Bool {
        #if os(iOS)
            return true
        #else
            return isHoveringReply || isActionCopied
        #endif
    }

    private func openLink(_ url: URL) -> OpenURLAction.Result {
        onOpenLink?(url, turn.citedPage) == true ? .handled : .systemAction
    }

    private var isRemoteTurn: Bool { isRemoteHost || turn.remoteMessageID != nil }

    private func isRemoteAccessPermissionError(_ message: String) -> Bool {
        guard isRemoteHost else { return false }
        return message.contains("Run Ask & Tabs")
            || message.contains("Tabs Only")
            || message.contains("Tabs & Read Ask")
            || (message.hasPrefix("Requires ") && message.contains(" access"))
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if showsPrompt {
                userMessageBlock
            }

            if showsTimeline {
                OrbitAskWorkTimelineView(
                    turn: turn,
                    isSteered: isSteered,
                    reduceMotion: reduceMotion,
                    bodyFontSize: bodyFontSize
                ) { detail in
                    if !isRemoteTurn, let onRevealPath, detail.hasPrefix("/") {
                        Button {
                            onRevealPath(detail)
                        } label: {
                            Image(systemName: "arrow.up.forward.square")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Reveal file in Finder")
                        .help("Reveal file in Finder")
                    }
                }
            }

            if !turn.actionReceipts.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(turn.actionReceipts) { receipt in
                        OrbitAskReceiptRow(
                            receipt: receipt,
                            onRevealPath: isRemoteTurn ? nil : onRevealPath
                        )
                    }
                }
            }

            if !turn.reply.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    OrbitAskMarkdownView(
                        text: turn.linkingPlaces(in: turn.reply),
                        fontSize: bodyFontSize
                    )
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                    #if os(macOS)
                        if !isRemoteTurn {
                            OrbitAskMadeFilesView(turn: turn, workspacePath: workspacePath)
                        }
                    #endif

                    // Laid out from the start, so the reply doesn't move when it finishes.
                    replyActionRow
                        .opacity(turn.state.isRunning ? 0 : 1)
                        .allowsHitTesting(!turn.state.isRunning)
                        .accessibilityHidden(turn.state.isRunning)
                }
                .contentShape(Rectangle())
                #if os(macOS)
                    .onHover { isHoveringReply = $0 }
                #endif
            }

            if showsApproval, let approval = turn.approval {
                OrbitAskApprovalView(
                    approval: approval,
                    isRemoteHost: isRemoteHost,
                    isResolving: resolvingApprovalIDs.contains(approval.id),
                    errorMessage: approvalErrorsByID[approval.id],
                    pendingApprovalCount: pendingApprovalCount,
                    answer: { allowed, chosenPath in answer(approval.id, allowed, chosenPath) },
                    takeOver: approval.kind == .action && approval.app == nil ? takeOver : nil,
                    allowAlways: approval.app != nil
                        || approval.kind == .action && approval.isUndoable && !approval.site.isEmpty
                        ? allowAlways.map { allow in { allow(approval.id) } } : nil,
                    neverAllow: neverAllow.map { never in { never(approval.id) } },
                    onPickLocalFolder: onPickLocalFolder
                )
                .id(approval.id)
            }

            statusAndFootnotes
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.openURL, OpenURLAction(handler: openLink))
        .environment(\.orbitAskVisualHost, visualHost)
    }

    private var visualHost: OrbitAskVisualHost {
        let turn = turn
        return OrbitAskVisualHost(
            isStreaming: turn.state.isRunning, ask: onEditAndResend, retry: retryBlocker == nil ? retry : nil,
            videoPage: { OrbitAskVideoMoment.page(in: turn.reply, attached: turn.citedPage?.address) })
    }

    // MARK: - Subviews - User Message

    private var userMessageBlock: some View {
        VStack(alignment: .trailing, spacing: 5) {
            if isSteered {
                OrbitAskSteerEyebrow()
            }
            if let page = turn.attachedPage {
                userAttachedContextPill(page)
            }
            if !turn.attachments.isEmpty {
                Label(turn.attachments.map(\.filename).joined(separator: ", "), systemImage: "paperclip")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.quaternary, in: Capsule())
            }

            OrbitAskUserBubbleWidthLayout(fraction: 0.8) {
                Text(verbatim: turn.displayPrompt)
                    .font(.system(size: bodyFontSize))
                    .foregroundStyle(.primary)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
                    .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .contextMenu {
                        Button("Copy", systemImage: "doc.on.doc") {
                            OrbitAskMarkdownView.copyString(turn.displayPrompt)
                        }
                        if let onEditAndResend {
                            Button("Edit & Resend", systemImage: "arrow.uturn.backward") {
                                onEditAndResend(turn.displayPrompt)
                            }
                        }
                    }
            }

            userActionRow
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .contentShape(Rectangle())
        #if os(macOS)
            .onHover { isHoveringUser = $0 }
        #endif
    }

    private var userActionRow: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            Text(verbatim: turn.startedAt.formatted(date: .omitted, time: .shortened))
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
                .monospacedDigit()
            OrbitCopyButton(
                text: turn.displayPrompt,
                compact: true,
                onCopied: {
                    isUserActionCopied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        isUserActionCopied = false
                    }
                }
            )
        }
        .opacity(showsUserActions ? 1 : 0.001)
        .animation(.easeOut(duration: 0.14), value: showsUserActions)
    }

    @ViewBuilder
    private func userAttachedContextPill(_ page: BrowserAskPageContext) -> some View {
        let sources = page.excerpts
        if sources.isEmpty {
            if let quote = page.selection {
                sourceDisclosure(page.displayTitle, quote, page.address)
            } else if !page.displayTitle.isEmpty {
                pagePill(page.displayTitle)
            }
            ForEach(page.tabs) { pagePill($0.title) }
        } else {
            let extra = page.selection != nil && !sources.contains(where: { $0.id == page.tabID })
            let count = sources.count + (extra ? 1 : 0)
            DisclosureGroup(count == 1 ? "1 source" : "\(count) sources") {
                if let quote = page.selection {
                    sourceDisclosure(String(localized: "Selection"), quote, page.address)
                }
                ForEach(sources) { source in
                    sourceDisclosure(source.title, source.excerpt, source.address)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func pagePill(_ title: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "globe")
                .font(.system(size: 10))
            Text(verbatim: title)
                .font(.system(size: 11.5))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(.quaternary, in: Capsule())
        .frame(maxWidth: isCompact ? 260 : 380, alignment: .trailing)
    }

    private func sourceDisclosure(_ title: String, _ text: String, _ address: String?) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: text)
                    .font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let address, !address.isEmpty {
                    Text(verbatim: address)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Label(title.isEmpty ? String(localized: "Selected passage") : title, systemImage: "text.quote")
                .lineLimit(1)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    // MARK: - Subviews - Reply Actions & Status

    private var replyActionRow: some View {
        HStack(spacing: 8) {
            OrbitCopyButton(
                text: turn.reply,
                compact: true,
                onCopied: {
                    isActionCopied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        isActionCopied = false
                    }
                }
            )
            #if os(macOS)
                if let branch {
                    Button(action: branch) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                            .frame(minHeight: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("New Chat from Here")
                    .accessibilityLabel("New Chat from Here")
                }
            #endif
            if showsShareButton {
                ShareLink(item: turn.reply) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                        .frame(minHeight: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Share")
            }
            Text(verbatim: (turn.finishedAt ?? turn.startedAt).formatted(date: .omitted, time: .shortened))
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
                .monospacedDigit()
            Spacer(minLength: 0)
        }
        .padding(.top, 2)
        .opacity(showsReplyActions ? 1 : 0.001)
        .animation(.easeOut(duration: 0.14), value: showsReplyActions)
    }

    @ViewBuilder
    private var statusAndFootnotes: some View {
        switch turn.state {
        case .running:
            if turn.isReconnecting {
                HStack(spacing: 6) {
                    OrbitQuietProgressRing(size: 11)
                    Text("Reconnecting…")
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
            }
        case .done:
            EmptyView()
        case .failed(let message):
            let isRemoteAccessError = isRemoteAccessPermissionError(message)
            let failure = AskFailure(message)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 11.5))
                        .foregroundStyle(OhmStatusTone.danger.color)
                    Text(verbatim: isRemoteAccessError ? message : failure.sentence(naming: agentName))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .textSelection(.enabled)
                        .help(failure.details)
                        .contextMenu {
                            Button("Copy Details", systemImage: "doc.on.doc") {
                                OrbitAskMarkdownView.copyString(failure.details)
                            }
                        }
                }
                if let accessRequestNote, !accessRequestNote.isEmpty {
                    Text(verbatim: accessRequestNote)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                HStack(spacing: 8) {
                    if isRemoteAccessError, let onRequestRemoteAccess {
                        Button {
                            accessRequestNote = nil
                            Task {
                                let outcome = await onRequestRemoteAccess()
                                if outcome.approved, outcome.message == nil {
                                    retry?()
                                } else {
                                    accessRequestNote = outcome.message
                                }
                            }
                        } label: {
                            if isRequestingRemoteAccess {
                                HStack(spacing: 5) {
                                    OrbitQuietProgressRing(size: 11)
                                    Text("Waiting for \(remoteHostName ?? "host Mac")…")
                                }
                            } else {
                                Text("Request Access")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(isRequestingRemoteAccess)
                    }
                    if !isRemoteAccessError { remedyButton(for: failure) }
                    if isRemoteAccessError, let hostAccessCommand {
                        Button {
                            OrbitAskMarkdownView.copyString(hostAccessCommand)
                            isHostCommandCopied = true
                            Task {
                                try? await Task.sleep(for: .seconds(2))
                                isHostCommandCopied = false
                            }
                        } label: {
                            Label(
                                isHostCommandCopied ? "Copied Command" : "Copy Host Command",
                                systemImage: isHostCommandCopied ? "checkmark" : "terminal"
                            )
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help(hostAccessCommand)
                    }
                }
            }
        case .stopped:
            if !showsTimeline || retry != nil {
                HStack(spacing: 8) {
                    if !showsTimeline {
                        Text(turn.endedByQuit ? "Interrupted when Ohm quit" : "You stopped")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.tertiary)
                    }
                    if turn.endedByQuit {
                        if let continueTurn {
                            Button("Continue", action: continueTurn)
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(retryBlocker != nil)
                                .help(retryBlocker ?? "")
                        }
                    } else if let retry {
                        Button("Retry", action: retry)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(retryBlocker != nil)
                            .help(retryBlocker ?? "")
                    }
                }
            }
        case .redirected:
            if !showsTimeline {
                Text(verbatim: turn.state.title)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
            }
        }

        if !turn.memoryReceipts.isEmpty {
            OrbitAskMemoryRow(
                turn: turn,
                onRevealPath: isRemoteTurn ? nil : onRevealMemoryPath,
                onForgetMemory: onForgetMemory
            )
        }
    }
}

// MARK: - Failure Remedies

extension OrbitAskTurnView {
    /// The one button that fits: signing in happens on the Mac that runs the agent, and another model only helps
    /// where there is one.
    @ViewBuilder
    private func remedyButton(for failure: AskFailure) -> some View {
        if failure.remedy == .signIn, !isRemoteHost, let onOpenSettings {
            Button("Sign In", action: onOpenSettings)
                .buttonStyle(.bordered)
                .controlSize(.small)
        } else if failure.remedy == .chooseAnotherModel, retry != nil, let chooseModel, !readyProviders.isEmpty {
            Menu("Choose Another Model") {
                ForEach(readyProviders) { provider in
                    let models = ForEach(provider.models) { model in
                        Button {
                            chooseModel(provider, model)
                        } label: {
                            Label {
                                Text(verbatim: model.title)
                            } icon: {
                                OrbitProviderIcon.menuImage(providerID: provider.id, fallbackSymbol: provider.symbol)
                            }
                        }
                    }
                    if provider.models.count > 8 {
                        Menu(provider.title, systemImage: provider.symbol) { models.labelStyle(.titleAndIcon) }
                    } else {
                        Section(provider.title) { models }
                    }
                }
                .labelStyle(.titleAndIcon)
            }
            .menuStyle(.button)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()
        } else if let retry {
            Button("Try Again", action: retry)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(retryBlocker != nil)
                .help(retryBlocker ?? "")
        }
    }
}

// MARK: - Inline Approval

/// Inline approval rendered with the shared `OrbitApprovalCard`. Supports local folder
/// picking via `onPickLocalFolder` on macOS and inline path entry on remote hosts and iOS.
struct OrbitAskApprovalView: View {
    // MARK: - Variables

    let approval: BrowserAskApproval
    var isRemoteHost: Bool = false
    var isResolving: Bool = false
    var errorMessage: String? = nil
    var pendingApprovalCount: Int = 0
    let answer: (_ allowed: Bool, _ chosenWorkspacePath: String?) -> Void
    var takeOver: (() -> Void)? = nil
    var allowAlways: (() -> Void)? = nil
    var neverAllow: (() -> Void)? = nil
    var onPickLocalFolder: ((@escaping (String) -> Void) -> Void)? = nil

    @State private var showsPathEntry = false
    @State private var folderPath = ""

    private var usesLocalPicker: Bool {
        !isRemoteHost && onPickLocalFolder != nil
    }

    private var needsPathInput: Bool {
        showsPathEntry || (!usesLocalPicker && approval.kind == .workspaceMissing)
    }

    private var trimmedPath: String {
        folderPath.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var presentation: OrbitApprovalPresentation {
        OrbitApprovalPresentation(
            approval: approval,
            isRemoteHost: isRemoteHost,
            usesLocalPicker: usesLocalPicker
        )
    }

    private var secondaryActions: [OrbitApprovalSecondaryAction] {
        switch approval.kind {
        case .workspaceWrite:
            let other = String(localized: "Other…")
            if usesLocalPicker {
                return [OrbitApprovalSecondaryAction(title: other, action: pickLocalFolder)]
            }
            guard !showsPathEntry else { return [] }
            return [
                OrbitApprovalSecondaryAction(title: other) {
                    folderPath = approval.candidatePath ?? ""
                    showsPathEntry = true
                }
            ]
        case .action where approval.app != nil && presentation.canAlwaysAllow:
            return neverAllow.map { [OrbitApprovalSecondaryAction(title: String(localized: "Never"), action: $0)] }
                ?? []
        case .workspaceMissing, .action:
            return []
        }
    }

    // MARK: - Body

    var body: some View {
        let model = presentation
        OrbitApprovalCard(
            approval: approval,
            queuePositionText: pendingApprovalCount > 1 ? String(localized: "1 of \(pendingApprovalCount)") : nil,
            prompt: model.prompt,
            subtitle: model.subtitle,
            primaryTitle: model.primaryTitle,
            primaryDisabled: needsPathInput && !trimmedPath.hasPrefix("/"),
            isResolving: isResolving,
            resolvingMessage: isRemoteHost ? String(localized: "Waiting for Mac…") : String(localized: "Sending…"),
            errorMessage: errorMessage,
            accessibilityPrefix: "orbit-ask-approval",
            secondaryActions: secondaryActions,
            allowAlways: model.canAlwaysAllow ? allowAlways : nil,
            takeOver: approval.kind == .action ? takeOver : nil,
            onPrimary: primaryAction,
            onSkip: { answer(false, nil) },
            accessory: { approvalAccessory }
        )
    }

    // MARK: - Subviews

    @ViewBuilder
    private var approvalAccessory: some View {
        if needsPathInput {
            TextField("/Users/you/Projects/app", text: $folderPath)
                .textFieldStyle(.roundedBorder)
                #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                #endif
                .onSubmit {
                    if trimmedPath.hasPrefix("/") {
                        answer(true, trimmedPath)
                    }
                }
        }
    }

    // MARK: - Actions

    private func primaryAction() {
        switch approval.kind {
        case .workspaceWrite:
            answer(true, needsPathInput ? trimmedPath : approval.candidatePath)
        case .workspaceMissing:
            if usesLocalPicker {
                pickLocalFolder()
            } else if trimmedPath.hasPrefix("/") {
                answer(true, trimmedPath)
            }
        case .action:
            answer(true, nil)
        }
    }

    private func pickLocalFolder() {
        onPickLocalFolder? { path in
            answer(true, path)
        }
    }
}

// MARK: - Action Receipt Row

/// Compact one-line receipt for resolved approvals or workspace bindings.
struct OrbitAskReceiptRow: View {
    // MARK: - Variables

    let receipt: BrowserAskActionReceipt
    var onRevealPath: ((String) -> Void)? = nil

    private var symbol: String {
        switch receipt.outcome {
        case .allowed: "checkmark"
        case .skipped: "minus"
        case .createdWorkspace: "folder.badge.plus"
        case .boundWorkspace: "folder"
        }
    }

    // MARK: - Body

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.tertiary)
            Text(verbatim: receipt.summary)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if let detail = receipt.detail, !detail.isEmpty {
                Text(verbatim: "· \(detail)")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 6)
            if let onRevealPath, let folderPath = receipt.folderPath {
                Button("Finder") {
                    onRevealPath(folderPath)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Memory Row

/// Quiet inline disclosure showing memory notes supplied to a turn, with optional
/// Forget and Show in Finder actions.
struct OrbitAskMemoryRow: View {
    // MARK: - Variables

    let turn: BrowserAskTurn
    var onRevealPath: ((String) -> Void)? = nil
    var onForgetMemory: ((String) -> Void)? = nil

    @State private var isExpanded = false
    @State private var receiptPendingForget: BrowserAskMemoryReceipt?

    // MARK: - Body

    var body: some View {
        DisclosureGroup("Saved to memory", isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(turn.memoryReceipts) { receipt in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: receipt.title)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)
                        Text(
                            verbatim: receipt.scopeLabel.isEmpty
                                ? receipt.matchReason : "\(receipt.scopeLabel) · \(receipt.matchReason)"
                        )
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)

                        if let excerpt = receipt.excerpt, !excerpt.isEmpty {
                            Text(verbatim: excerpt)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(4)
                                .textSelection(.enabled)

                            if onRevealPath != nil || (turn.remoteMessageID == nil && onForgetMemory != nil) {
                                HStack(spacing: 10) {
                                    if let onRevealPath, !receipt.filePath.isEmpty {
                                        Button("Show in Finder") {
                                            onRevealPath(receipt.filePath)
                                        }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.secondary)
                                    }
                                    if turn.remoteMessageID == nil, onForgetMemory != nil {
                                        Button("Forget") {
                                            receiptPendingForget = receipt
                                        }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(OhmStatusTone.danger.color)
                                    }
                                }
                                .padding(.top, 2)
                            }
                        } else {
                            Text(receipt.excerpt == nil ? "Stored on paired Mac" : "Forgotten")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    if receipt.id != turn.memoryReceipts.last?.id {
                        Divider()
                    }
                }
            }
            .padding(.top, 6)
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
        .confirmationDialog(
            "Forget Memory Note?",
            isPresented: Binding(
                get: { receiptPendingForget != nil },
                set: { if !$0 { receiptPendingForget = nil } }
            ),
            titleVisibility: .visible,
            presenting: receiptPendingForget
        ) { receipt in
            Button("Forget", role: .destructive) {
                onForgetMemory?(receipt.id)
                receiptPendingForget = nil
            }
            Button("Cancel", role: .cancel) {
                receiptPendingForget = nil
            }
        } message: { receipt in
            Text("“\(receipt.title)” will be removed from memory.")
        }
    }
}

extension OrbitAskTurnView {
    // MARK: - Initializers

    @MainActor
    init(
        turn: BrowserAskTurn,
        thread: BrowserAskThread,
        ask: AskSessionStore,
        showsPrompt: Bool = true,
        showsApproval: Bool = true,
        isCompact: Bool = false,
        bodyFontSize: CGFloat = 14,
        onEditAndResend: ((String) -> Void)? = nil,
        onPickLocalFolder: ((@escaping (String) -> Void) -> Void)? = nil,
        onRevealPath: ((String) -> Void)? = nil,
        onRevealMemoryPath: ((String) -> Void)? = nil,
        onForgetMemory: ((String) -> Void)? = nil,
        onOpenSettings: (() -> Void)? = nil,
        onOpenLink: ((URL, BrowserAskReadPage?) -> Bool)? = nil,
        showsShareButton: Bool = false
    ) {
        let isRemoteHost = thread.hostDeviceID != nil
        let isRemoteTurn = isRemoteHost || turn.remoteMessageID != nil
        let threadID = thread.id
        let turnID = turn.id
        let remoteHostID = thread.hostDeviceID
        let remoteHostName = remoteHostID.flatMap { id in ask.hosts.first { $0.id == id }?.name }
        self.init(
            turn: turn,
            isSteeredTurn: turn.isSteered,
            isRemoteHost: isRemoteHost,
            showsPrompt: showsPrompt,
            isCompact: isCompact,
            bodyFontSize: bodyFontSize,
            resolvingApprovalIDs: ask.resolvingApprovalIDs,
            approvalErrorsByID: ask.approvalErrorsByID,
            pendingApprovalCount: turn.pendingApprovals.count,
            showsApproval: showsApproval,
            answer: { approvalID, allowed, path in
                ask.answer(approvalID, allowed: allowed, chosenWorkspacePath: path)
            },
            takeOver: thread.boundTabID != nil ? { ask.takeOver(threadID) } : nil,
            retry: turnID == thread.turns.last?.id ? { ask.retry(turnID, in: threadID) } : nil,
            continueTurn: turnID == thread.turns.last?.id ? { ask.continueTurn(turnID, in: threadID) } : nil,
            retryBlocker: ask.sendBlocker(in: thread),
            allowAlways: isRemoteHost ? nil : { ask.allowAlways($0) },
            neverAllow: isRemoteHost ? nil : { ask.neverAllow($0) },
            workspacePath: thread.workspacePath,
            branch: isRemoteTurn || isCompact ? nil : { ask.branch(threadID, after: turnID) },
            onEditAndResend: onEditAndResend,
            onPickLocalFolder: onPickLocalFolder,
            onRevealPath: isRemoteTurn ? nil : onRevealPath,
            onRevealMemoryPath: isRemoteTurn ? nil : onRevealMemoryPath,
            onForgetMemory: turn.remoteMessageID == nil ? onForgetMemory : nil,
            onOpenSettings: onOpenSettings,
            onOpenLink: onOpenLink ?? ask.openLink,
            remoteHostName: remoteHostName,
            isRequestingRemoteAccess: remoteHostID.map { ask.requestingAccessHostIDs.contains($0) } ?? false,
            hostAccessCommand: isRemoteHost ? ask.hostAccessGrantCommand : nil,
            onRequestRemoteAccess: remoteHostID.map { hostID in
                { await ask.requestRemoteAskAccess(for: hostID) }
            },
            showsShareButton: showsShareButton,
            agentName: ask.provider(turn.providerID ?? thread.providerID, for: remoteHostID)?.title
                ?? String(localized: "The agent"),
            readyProviders: ask.providers(for: remoteHostID).filter(\.isReady),
            chooseModel: { provider, model in
                ask.setModel(
                    providerID: provider.id, modelID: model.id, effortID: model.defaultEffortID, for: threadID)
                ask.retry(turnID, in: threadID)
            }
        )
    }
}
