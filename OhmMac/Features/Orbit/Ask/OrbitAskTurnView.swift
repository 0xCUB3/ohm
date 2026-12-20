import AppKit
import OhmMemory
import SwiftUI

struct OrbitAskTurnView: View {
    // MARK: - Variables

    let turn: BrowserAskTurn
    var isSteeredTurn: Bool = false
    var isRemoteHost: Bool = false
    var isCompact: Bool = false
    var bodyFontSize: CGFloat = 14
    var resolvingApprovalIDs: Set<UUID> = []
    var approvalErrorsByID: [UUID: String] = [:]
    let answer: (UUID, Bool, String?) -> Void
    var takeOver: (() -> Void)? = nil
    var retry: (() -> Void)? = nil
    var retryBlocker: String? = nil
    /// Allows an approval and trusts its site from then on.
    var allowAlways: ((UUID) -> Void)? = nil

    @Environment(BrowserRootModel.self) private var model: BrowserRootModel?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false
    @State private var copied = false

    private var isSteered: Bool { turn.isSteered || isSteeredTurn }
    private var displayPrompt: String {
        if let range = turn.prompt.range(of: "\n\n<!--orbit-context-->") {
            return String(turn.prompt[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return turn.prompt
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            userMessageBlock

            // Chronological execution order: live thinking & tool-call timeline runs before the assistant's reply prose.
            if turn.state.isRunning || !turn.steps.isEmpty || !turn.reasoning.isEmpty || turn.workedDurationLabel != nil
            {
                let secondary = OrbitTokens.secondaryInk(for: colorScheme)
                OrbitAskWorkTimelineView(
                    turn: turn,
                    isSteered: isSteered,
                    primaryTextColor: OrbitTokens.primaryInk(for: colorScheme),
                    secondaryTextColor: secondary,
                    tertiaryTextColor: secondary.opacity(0.7),
                    hairlineColor: OrbitTokens.hairlineDivider(for: colorScheme),
                    errorColor: .red,
                    reduceMotion: reduceMotion
                ) { detail in
                    if detail.hasPrefix("/") {
                        Button {
                            if FileManager.default.fileExists(atPath: detail) {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: detail)])
                            }
                        } label: {
                            Image(systemName: "arrow.up.forward.square")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .help("Reveal file in Finder")
                    }
                }
            }

            if !turn.actionReceipts.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(turn.actionReceipts) { receipt in
                        OrbitAskReceiptRow(receipt: receipt, showsOpenInFinder: !isRemoteHost)
                    }
                }
            }

            if !turn.reply.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    OrbitAskMarkdownView(
                        text: turn.reply,
                        bodyFont: .system(size: bodyFontSize),
                        mathFontSize: bodyFontSize + 0.5
                    )
                    .lineSpacing(4)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                    if turn.state == .done {
                        HStack(spacing: 10) {
                            copyButton
                            if let retry, retryBlocker == nil { retryInlineButton(action: retry) }
                            Text(
                                verbatim: (turn.finishedAt ?? turn.startedAt).formatted(
                                    date: .omitted, time: .shortened)
                            )
                            .font(.system(size: 11.5))
                            .foregroundStyle(.tertiary)
                            .monospacedDigit()
                        }
                        .padding(.top, 2)
                        .opacity(isHovering || copied ? 1 : 0.001)
                        .animation(.easeOut(duration: 0.14), value: isHovering)
                    }
                }
            }

            if let approval = turn.approval {
                OrbitAskApprovalView(
                    approval: approval,
                    isRemoteHost: isRemoteHost,
                    isResolving: resolvingApprovalIDs.contains(approval.id),
                    errorMessage: approvalErrorsByID[approval.id],
                    answer: { allowed, chosenPath in answer(approval.id, allowed, chosenPath) },
                    takeOver: approval.kind == .action ? takeOver : nil,
                    allowAlways: approval.kind == .action && approval.isUndoable && !approval.site.isEmpty
                        ? allowAlways.map { allow in { allow(approval.id) } } : nil
                )
            }

            statusAndFootnotes
        }
        .onHover { isHovering = $0 }
    }

    // MARK: - Actions - Message & Context

    /// Clean, softly tinted right-aligned user message bubble (keeps user intent visually distinct from assistant prose).
    private var userMessageBlock: some View {
        VStack(alignment: .trailing, spacing: 5) {
            if isSteered { OrbitAskSteerEyebrow(color: OrbitTokens.secondaryInk(for: colorScheme).opacity(0.7)) }
            if let page = turn.attachedPage { userAttachedContextPill(page) }
            if !turn.attachments.isEmpty {
                Label(turn.attachments.map(\.filename).joined(separator: ", "), systemImage: "paperclip")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background { Capsule().fill(Color.primary.opacity(0.05)) }
            }

            HStack(spacing: 0) {
                Spacer(minLength: isCompact ? 16 : 64)
                Text(verbatim: displayPrompt)
                    .font(.system(size: bodyFontSize, weight: .regular))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9.5)
                    .background {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.095 : 0.055))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07), lineWidth: 0.5)
                    }
                    .frame(maxWidth: isCompact ? .infinity : 540, alignment: .trailing)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    @ViewBuilder
    private func userAttachedContextPill(_ page: BrowserAskPageContext) -> some View {
        let sources = page.sources ?? []
        if sources.isEmpty {
            if let quote = page.selection {
                receipt(page.displayTitle, quote, page.address, page.tabID)
            } else if !page.displayTitle.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "globe").font(.system(size: 10))
                    Text(verbatim: page.displayTitle)
                        .font(.system(size: 11.5))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background { Capsule().fill(Color.primary.opacity(0.05)) }
                .frame(maxWidth: isCompact ? 260 : 380, alignment: .trailing)
            }
        } else {
            let extra = page.selection != nil && !sources.contains(where: { $0.id == page.tabID })
            let count = sources.count + (extra ? 1 : 0)
            DisclosureGroup(count == 1 ? "1 source" : "\(count) sources") {
                if let quote = page.selection { receipt("Selection", quote, page.address, page.tabID) }
                ForEach(sources) { receipt($0.title, $0.excerpt, $0.address, $0.id) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func receipt(_ title: String, _ text: String, _ address: String?, _ id: UUID?) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: text).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if let address { Text(verbatim: address).lineLimit(2).textSelection(.enabled) }
                if let id, let model, model.askSource(id)?.address == address {
                    Button("Show in tab", systemImage: "arrow.up.forward") {
                        guard model.askSource(id)?.address == address else { return }
                        model.browser.selectTab(id)
                        model.pages.select()
                        model.chrome.dismissCommandPalette()
                        model.askPage(id)?.find(String(text.prefix(120)))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Label(title.isEmpty ? "Selected passage" : title, systemImage: "text.quote").lineLimit(1)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    // MARK: - Actions - Controls

    /// Copies the finished reply, as Markdown, and shows a checkmark briefly.
    private var copyButton: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(turn.reply, forType: .string)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 10.5))
                if copied { Text("Copied").font(.system(size: 11)) }
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .frame(height: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(copied ? "Copied" : "Copy")
        .help("Copy response")
    }

    private func retryInlineButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "arrow.uturn.left")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Retry")
        .help("Retry turn")
    }

    @ViewBuilder
    private var statusAndFootnotes: some View {
        switch turn.state {
        case .running, .done:
            EmptyView()
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.red.opacity(0.85))
                    Text(verbatim: message)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .textSelection(.enabled)
                }
                if let retry {
                    Button("Retry", action: retry)
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                        .disabled(retryBlocker != nil)
                }
            }
        case .stopped, .redirected:
            Text(verbatim: turn.state.title).font(.system(size: 11.5)).foregroundStyle(.tertiary)
        }
        if !turn.memoryReceipts.isEmpty { OrbitAskMemoryFootnote(turn: turn) }
    }
}

/// Inline approval in the Ask transcript, drawn by the shared `OrbitApprovalCard` so it matches the
/// "Needs you" popover and the Agents card (plus workspace folder picker via `NSOpenPanel`).
struct OrbitAskApprovalView: View {
    // MARK: - Variables

    let approval: BrowserAskApproval
    var isRemoteHost: Bool = false
    var isResolving: Bool = false
    var errorMessage: String? = nil
    let answer: (_ allowed: Bool, _ chosenWorkspacePath: String?) -> Void
    var takeOver: (() -> Void)? = nil
    var allowAlways: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @State private var showsDetail = false
    @State private var showsRemotePathEntry = false
    @State private var remoteFolderPath = ""

    private var primaryTitle: String? {
        switch approval.kind {
        case .workspaceWrite: return String(localized: "Use folder")
        case .workspaceMissing: return String(localized: "Choose folder…")
        case .action:
            // Older hosts send no verb; keep their "Send…" summaries reading as Send.
            let legacySend =
                approval.fieldDiffs.isEmpty && approval.actionVerb == nil
                && approval.summary.lowercased().hasPrefix("send")
            return legacySend ? String(localized: "Send") : nil
        }
    }

    private var subtitle: String? {
        if let candidate = approval.candidatePath, !candidate.isEmpty {
            return AskSessionStore.abbreviateHome(candidate)
        }
        if !approval.site.isEmpty { return "\(approval.toolName) · \(approval.site)" }
        return approval.toolName.isEmpty ? nil : approval.toolName
    }

    private var showsRemoteEntry: Bool {
        showsRemotePathEntry || (isRemoteHost && approval.kind == .workspaceMissing)
    }

    private var secondaryActions: [OrbitApprovalSecondaryAction] {
        switch approval.kind {
        case .workspaceWrite:
            let other = String(localized: "Other…")
            if isRemoteHost {
                return [
                    OrbitApprovalSecondaryAction(title: other) {
                        remoteFolderPath = approval.candidatePath ?? ""
                        showsRemotePathEntry = true
                    }
                ]
            }
            return [OrbitApprovalSecondaryAction(title: other, action: pickFolderAndAllow)]
        case .workspaceMissing:
            return []
        case .action:
            var actions: [OrbitApprovalSecondaryAction] = []
            if approval.detail != nil {
                actions.append(
                    OrbitApprovalSecondaryAction(
                        title: showsDetail ? String(localized: "Hide") : String(localized: "Details")
                    ) { showsDetail.toggle() })
            }
            if let takeOver {
                actions.append(OrbitApprovalSecondaryAction(title: String(localized: "Take Over"), action: takeOver))
            }
            if let allowAlways {
                actions.append(
                    OrbitApprovalSecondaryAction(
                        title: String(localized: "Always Allow on \(approval.site)"), action: allowAlways))
            }
            return actions
        }
    }

    // MARK: - Body

    var body: some View {
        OrbitApprovalCard(
            approval: approval,
            subtitle: subtitle,
            primaryTitle: primaryTitle,
            showsPrimary: !(approval.kind == .workspaceMissing && isRemoteHost),
            isResolving: isResolving,
            errorMessage: errorMessage,
            usesBuiltInSurface: false,
            accessibilityPrefix: "orbit-ask-approval",
            secondaryActions: secondaryActions,
            onPrimary: primaryAction,
            onSkip: { answer(false, nil) },
            accessory: { approvalAccessory }
        )
        .orbitFloatCard(
            cornerRadius: OrbitApprovalCard<EmptyView>.cornerRadius,
            colorScheme: colorScheme,
            elevated: false
        )
    }

    // MARK: - Actions - Approval

    @ViewBuilder
    private var approvalAccessory: some View {
        if showsDetail, let detail = approval.detail, !detail.isEmpty {
            Text(verbatim: detail)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }

        if showsRemoteEntry {
            HStack(spacing: 6) {
                TextField("/Users/you/Projects/app", text: $remoteFolderPath)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .monospaced))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .onSubmit(submitRemoteFolder)
                Button("Allow", action: submitRemoteFolder)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(!remoteFolderPath.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/"))
            }
        }
    }

    private func primaryAction() {
        switch approval.kind {
        case .workspaceWrite: answer(true, approval.candidatePath)
        case .workspaceMissing: pickFolderAndAllow()
        case .action: answer(true, nil)
        }
    }

    private func pickFolderAndAllow() {
        let panel = NSOpenPanel()
        panel.title = "Choose a Project Folder"
        panel.prompt = "Use Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        if let candidate = approval.candidatePath {
            panel.directoryURL = URL(fileURLWithPath: candidate, isDirectory: true).deletingLastPathComponent()
        }
        let handleResponse: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            answer(true, url.path)
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: handleResponse)
        } else {
            panel.begin(completionHandler: handleResponse)
        }
    }

    private func submitRemoteFolder() {
        let path = remoteFolderPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard path.hasPrefix("/") else { return }
        answer(true, path)
    }
}

/// One-line receipt for resolved approvals or workspace bindings.
private struct OrbitAskReceiptRow: View {
    // MARK: - Variables

    let receipt: BrowserAskActionReceipt
    let showsOpenInFinder: Bool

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
            Image(systemName: symbol).font(.system(size: 9.5, weight: .medium)).foregroundStyle(.tertiary)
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
            if showsOpenInFinder, let folderPath = receipt.folderPath {
                Button("Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([
                        URL(fileURLWithPath: folderPath, isDirectory: true)
                    ])
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Quiet `Memory` footnote shown ONLY when a turn actually received notes from memory.
struct OrbitAskMemoryFootnote: View {
    // MARK: - Variables

    let turn: BrowserAskTurn

    @State private var isPresented = false
    @State private var notePendingForget: (receipt: BrowserAskMemoryReceipt, spaceID: UUID)?
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.colorScheme) private var colorScheme

    private var label: String {
        let count = turn.memoryReceipts.count
        return count == 1 ? "Memory · 1 note" : "Memory · \(count) notes"
    }

    // MARK: - Body

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Text(verbatim: label).font(.system(size: 11)).foregroundStyle(.tertiary)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(turn.memoryReceipts) { receipt in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: receipt.title)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.primary)
                            Text(verbatim: "\(receipt.scopeLabel) · \(receipt.matchReason)")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            if let excerpt = receipt.excerpt, !excerpt.isEmpty {
                                Text(verbatim: excerpt)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.primary.opacity(0.82))
                                    .lineLimit(4)
                                    .textSelection(.enabled)
                                HStack(spacing: 8) {
                                    Button("Reveal in Finder") {
                                        let url = MemoryVault.defaultRootDirectory.appending(path: receipt.filePath)
                                        NSWorkspace.shared.activateFileViewerSelecting([url])
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.secondary)

                                    if turn.remoteMessageID == nil, let spaceID = turn.spaceID {
                                        Button("Forget") {
                                            isPresented = false
                                            Task { @MainActor in
                                                notePendingForget = (receipt, spaceID)
                                            }
                                        }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.red.opacity(0.8))
                                    }
                                }
                                .padding(.top, 2)
                            } else {
                                Text(receipt.excerpt == nil ? "Stored on paired Mac" : "Forgotten")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        if receipt.id != turn.memoryReceipts.last?.id { Divider() }
                    }
                }
                .padding(14)
            }
            .frame(width: 280)
            .frame(maxHeight: 280)
            .orbitPopoverSurface(colorScheme: colorScheme)
        }
        .confirmationDialog(
            "Forget Memory Note?",
            isPresented: Binding(
                get: { notePendingForget != nil },
                set: { if !$0 { notePendingForget = nil } }
            ),
            titleVisibility: .visible,
            presenting: notePendingForget
        ) { pending in
            Button("Forget", role: .destructive) {
                Task {
                    guard let memory = ohm?.activate().memory else { return }
                    memory.access = BrowserMemoryAccess(spaceID: pending.spaceID, isPrivate: false)
                    await memory.forget(blockID: pending.receipt.id)
                }
                notePendingForget = nil
            }
            Button("Cancel", role: .cancel) {
                notePendingForget = nil
            }
        } message: { pending in
            Text("“\(pending.receipt.title)” will be removed from memory.")
        }
    }
}
