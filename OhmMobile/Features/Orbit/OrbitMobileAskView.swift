import SwiftUI

/// Clean, 100% self-contained Orbit Ask surface for normal Tabs (`NativeView.ask`)
/// and iPad Split Panes. Renders native Latin Modern LaTeX via `OrbitAskMarkdownView`,
/// quiet collapsible `Worked for 3s ›` steps, optional Memory footnotes, inline
/// approvals, and a slim bottom composer with zero legacy Ohm UI dependencies.
struct OrbitMobileAskView: View {
    static let attachesPageDefaultsKey = "ohm.ask.attachesPage"
    static let defaultMacDefaultsKey = "ohm.ask.defaultMac"

    var showsHeader: Bool = true
    var pageContext: BrowserAskPageContext? = nil
    var bottomOverlayInset: CGFloat = 0
    var onOpenDevicesSettings: (() -> Void)? = nil

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.colorScheme) private var colorScheme

    static var prefersAttachingPage: Bool {
        UserDefaults.standard.object(forKey: attachesPageDefaultsKey) as? Bool ?? true
    }

    static var defaultMacID: UUID? {
        UserDefaults.standard.string(forKey: defaultMacDefaultsKey).flatMap(UUID.init(uuidString:))
    }

    var body: some View {
        Group {
            if let intelligence = ohm?.intelligence {
                OrbitMobileAskContent(
                    ask: intelligence.ask,
                    deviceLink: intelligence.deviceLink,
                    showsHeader: showsHeader,
                    pageContext: pageContext,
                    bottomOverlayInset: bottomOverlayInset,
                    onOpenDevicesSettings: onOpenDevicesSettings
                )
            } else {
                ZStack {
                    OrbitMobilePalette(colorScheme: colorScheme).chromeGlassTint
                    ProgressView()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task { ohm?.activate() }
    }
}

private struct OrbitMobileAskContent: View {
    let ask: AskSessionStore
    let deviceLink: DeviceLinkSessionStore
    let showsHeader: Bool
    let pageContext: BrowserAskPageContext?
    let bottomOverlayInset: CGFloat
    let onOpenDevicesSettings: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @State private var attachesPage = OrbitMobileAskView.prefersAttachingPage
    @FocusState private var isComposerFocused: Bool

    private var draftBinding: Binding<String> {
        Binding(
            get: { ask.draft(for: activeThread?.id) },
            set: { ask.setDraft($0, for: activeThread?.id) }
        )
    }

    private var draft: String { ask.draft(for: activeThread?.id) }

    private var palette: OrbitMobilePalette { OrbitMobilePalette(colorScheme: colorScheme) }

    private var activeThread: BrowserAskThread? {
        if let selected = ask.selectedThread { return selected }
        return ask.threads.first
    }

    private var defaultMacID: UUID? {
        let macs = deviceLink.pairedMacs
        return macs.first { $0.id == OrbitMobileAskView.defaultMacID }?.id ?? macs.first?.id
    }

    var body: some View {
        if deviceLink.pairedMacs.isEmpty {
            pairingEmptyState
        } else {
            VStack(spacing: 0) {
                if showsHeader {
                    headerBar
                    Rectangle()
                        .fill(palette.hairline)
                        .frame(height: 0.5)
                }

                transcriptArea
                composerBar
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                palette.isDark
                    ? Color(red: 22 / 255, green: 22 / 255, blue: 25 / 255)
                    : Color(red: 251 / 255, green: 251 / 255, blue: 250 / 255)
            )
            .onAppear(perform: ensureThread)
            .task(id: activeThread?.id) {
                if let id = activeThread?.id {
                    await ask.refreshMemoryReceipts(in: id)
                }
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Menu {
                let layout = AskSidebarRowLayoutStore.shared.layout
                let buckets = ask.triageBuckets(workingShelfEnabled: layout.workingShelfEnabled)

                if !buckets.pinned.isEmpty {
                    Section("Pinned") {
                        ForEach(buckets.pinned) { thread in
                            threadMenuButton(thread)
                        }
                    }
                }
                if !buckets.active.isEmpty {
                    Section("Active") {
                        ForEach(buckets.active) { thread in
                            threadMenuButton(thread)
                        }
                    }
                }
                if !buckets.working.isEmpty {
                    Section("Working (\(buckets.working.count))") {
                        ForEach(buckets.working) { thread in
                            threadMenuButton(thread)
                        }
                    }
                }
                if !buckets.settled.isEmpty {
                    Menu("Settled (\(buckets.settled.count))") {
                        ForEach(buckets.settled) { thread in
                            threadMenuButton(thread)
                        }
                    }
                }

                if let thread = activeThread, thread.canSettle || thread.isSettled {
                    Divider()
                    Button {
                        if thread.isSettled {
                            ask.unsettleThread(thread.id)
                        } else {
                            ask.settleThread(thread.id)
                        }
                    } label: {
                        Label(
                            thread.isSettled ? "Un-settle" : "Settle",
                            systemImage: thread.isSettled ? "arrow.uturn.backward.circle" : "checkmark.circle"
                        )
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(activeThread?.title ?? String(localized: "Ask"))
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.secondaryText)
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(palette.subtleControlFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }

            Spacer(minLength: 8)

            if let thread = activeThread, thread.canSettle || thread.isSettled {
                Button {
                    if thread.isSettled {
                        ask.unsettleThread(thread.id)
                    } else {
                        ask.settleThread(thread.id)
                    }
                } label: {
                    Image(systemName: thread.isSettled ? "checkmark.circle.fill" : "checkmark.circle")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(thread.isSettled ? Color.green : palette.secondaryText)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle().inset(by: -6))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(thread.isSettled ? "Un-settle Thread" : "Settle Thread"))
            }

            if let thread = activeThread, deviceLink.pairedMacs.count > 1 || host(for: thread)?.isReachable == false {
                hostMenu(for: thread)
            }

            Button {
                startNewThread()
            } label: {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle().inset(by: -8))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("New Thread"))
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
    }

    private func threadMenuButton(_ thread: BrowserAskThread) -> some View {
        Button {
            ask.selectThread(thread.id)
        } label: {
            let badge =
                thread.pendingApproval != nil
                ? " · Needs input"
                : (thread.isRunning ? " · Working" : (thread.hasUnread ? " · Done" : ""))
            let folder = thread.workspaceName.map { " [\($0)]" } ?? ""
            Label(
                "\(thread.title)\(folder)\(badge)",
                systemImage: thread.id == activeThread?.id
                    ? "checkmark"
                    : (thread.pendingApproval != nil
                        ? "exclamationmark.circle"
                        : (thread.isRunning ? "ellipsis.circle" : "bubble.left"))
            )
        }
    }

    private func hostMenu(for thread: BrowserAskThread) -> some View {
        let currentHost = host(for: thread)
        return Menu {
            ForEach(deviceLink.pairedMacs) { mac in
                Button {
                    ask.setHost(mac.id, for: thread.id)
                } label: {
                    Label(
                        mac.isReachable ? mac.name : "\(mac.name) (Offline)",
                        systemImage: mac.id == thread.hostDeviceID ? "checkmark" : mac.symbol
                    )
                }
            }
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(currentHost?.isReachable == true ? Color.green.opacity(0.85) : palette.secondaryText)
                    .frame(width: 6, height: 6)
                Text(currentHost?.name ?? String(localized: "Mac"))
                    .font(.system(size: 12))
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(palette.subtleControlFill, in: Capsule())
        }
        .disabled(thread.isRunning)
    }

    private var transcriptArea: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if let thread = activeThread, !thread.turns.isEmpty {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        ForEach(thread.turns) { turn in
                            OrbitAskTurnContentView(
                                turn: turn,
                                showsPrompt: true,
                                onAnswerApproval: { approvalID, allowed, path in
                                    ask.answer(approvalID, allowed: allowed, chosenWorkspacePath: path)
                                },
                                onRetry: { prompt in
                                    ask.setDraft(prompt, for: thread.id)
                                    isComposerFocused = true
                                }
                            )
                            .id(turn.id)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 16)
                    .frame(maxWidth: 680, alignment: .leading)
                    .frame(maxWidth: .infinity)
                } else {
                    VStack(spacing: 12) {
                        OrbitOhmEmblem(size: 46)
                            .foregroundStyle(palette.primaryText.opacity(0.18))
                        Text("Ask anything")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(palette.secondaryText)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 96)
                }
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: activeThread?.turns.last?.reply) {
                guard let lastID = activeThread?.turns.last?.id else { return }
                proxy.scrollTo(lastID, anchor: .bottom)
            }
        }
    }

    private var composerBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let pageContext {
                Button {
                    attachesPage.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Text("@tab")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        Text(
                            pageContext.displayTitle.isEmpty ? String(localized: "This Page") : pageContext.displayTitle
                        )
                        .font(.system(size: 11.5))
                        .lineLimit(1)
                    }
                    .foregroundStyle(attachesPage ? palette.primaryText : palette.secondaryText)
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(
                        attachesPage ? palette.activeTabFill : palette.subtleControlFill,
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
            }

            HStack(alignment: .bottom, spacing: 8) {
                TextField(
                    activeThread?.isRunning == true ? "Steer or follow up…" : "Ask a follow-up…",
                    text: draftBinding,
                    axis: .vertical
                )
                .lineLimit(1...5)
                .font(.system(size: 14.5))
                .foregroundStyle(palette.primaryText)
                .focused($isComposerFocused)
                .onSubmit(send)
                .padding(.vertical, 6)
                .padding(.leading, 12)

                composerActionButton
                    .padding(.trailing, 4)
                    .padding(.bottom, 4)
            }
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(palette.subtleControlFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: 0.5)
                    )
            )
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 12 + (isComposerFocused ? 0 : bottomOverlayInset))
        .frame(maxWidth: 680)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var composerActionButton: some View {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if let thread = activeThread, let runningTurn = thread.runningTurn, trimmed.isEmpty {
            Button {
                ask.stop(thread.id, turn: runningTurn.id)
            } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(palette.isDark ? Color.black : Color.white)
                    .frame(width: 28, height: 28)
                    .background(palette.primaryText, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Stop"))
        } else {
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(
                        trimmed.isEmpty
                            ? palette.disabledIcon
                            : (palette.isDark ? Color.black : Color.white)
                    )
                    .frame(width: 28, height: 28)
                    .background(
                        trimmed.isEmpty ? palette.subtleControlFill : palette.primaryText,
                        in: Circle()
                    )
            }
            .buttonStyle(.plain)
            .disabled(trimmed.isEmpty)
            .accessibilityLabel(Text("Send"))
        }
    }

    /// Calm empty state directing the user to Settings → Devices when no Mac is paired.
    private var pairingEmptyState: some View {
        VStack(spacing: 16) {
            OrbitOhmEmblem(size: 56)
                .foregroundStyle(palette.primaryText.opacity(0.22))
            VStack(spacing: 6) {
                Text("Connect a Mac for Ask")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                Text("Pair a Mac running Ohm in Settings → Devices to ask about pages and projects.")
                    .font(.system(size: 13.5))
                    .foregroundStyle(palette.secondaryText)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
            }

            if let onOpenDevicesSettings {
                Button("Open Devices Settings", action: onOpenDevicesSettings)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(palette.isDark ? Color.black : Color.white)
                    .padding(.horizontal, 18)
                    .frame(height: 36)
                    .background(palette.primaryText, in: Capsule())
                    .contentShape(Rectangle().inset(by: -4))
                    .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
        .padding(.bottom, bottomOverlayInset)
    }

    private func host(for thread: BrowserAskThread) -> BrowserAskHost? {
        ask.hosts.first { !$0.isLocal && $0.id == thread.hostDeviceID }
    }

    private func ensureThread() {
        if activeThread == nil {
            _ = ask.startThread(on: defaultMacID)
        }
    }

    private func startNewThread() {
        let mac = defaultMacID
        let thread =
            ask.threads.first { $0.turns.isEmpty && $0.hostDeviceID == mac }
            ?? ask.startThread(on: mac)
        ask.selectedThreadID = thread.id
    }

    private func send() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let thread = activeThread ?? ask.startThread(on: defaultMacID)
        ask.selectedThreadID = thread.id
        ask.send(trimmed, in: thread.id, page: attachesPage ? pageContext : nil)
        ask.setDraft("", for: thread.id)
    }
}

/// Reusable quiet Orbit turn view shared by both `OrbitMobileAskView` (Tab / Split Pane)
/// and `OrbitMobileCommandPalette` (inline Ask expansion).
struct OrbitAskTurnContentView: View {
    let turn: BrowserAskTurn
    var showsPrompt: Bool = true
    let onAnswerApproval: (UUID, Bool, String?) -> Void
    let onRetry: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var showsSteps = false
    @State private var showsMemory = false

    private var palette: OrbitMobilePalette { OrbitMobilePalette(colorScheme: colorScheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsPrompt {
                HStack {
                    Spacer(minLength: 40)
                    Text(turn.prompt)
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.primaryText)
                        .textSelection(.enabled)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            palette.activeTabFill,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                }
            }

            if turn.state.isRunning || !turn.steps.isEmpty || turn.workedDurationLabel != nil {
                workedRow
            }

            if !turn.reply.isEmpty {
                OrbitAskMarkdownView(
                    text: turn.reply,
                    bodyFont: .system(size: 13.5),
                    mathFontSize: 14.5
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let approval = turn.approval {
                OrbitAskApprovalInlineCard(approval: approval, onAnswer: onAnswerApproval)
            }

            if !turn.memoryReceipts.isEmpty {
                memoryRow
            }

            if let failure = turn.state.failureMessage, !failure.isEmpty {
                HStack(spacing: 8) {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12))
                        .foregroundStyle(.red.opacity(0.85))
                    Spacer(minLength: 4)
                    Button("Retry") { onRetry(turn.prompt) }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.primaryText)
                        .buttonStyle(.plain)
                }
            } else if turn.state == .stopped {
                HStack(spacing: 8) {
                    Text("Stopped")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.secondaryText)
                    Button("Retry") { onRetry(turn.prompt) }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.primaryText)
                        .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var workedRow: some View {
        if turn.state.isRunning {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                Text(liveWorkingSummary)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(palette.subtleControlFill, in: Capsule())
        } else if let label = workedLabel {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showsSteps.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "wrench.and.screwdriver")
                            .font(.system(size: 10))
                        Text(label)
                            .font(.system(size: 11.5, weight: .medium))
                        if !turn.steps.isEmpty {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .rotationEffect(.degrees(showsSteps ? 90 : 0))
                        }
                    }
                    .foregroundStyle(palette.secondaryText)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(palette.subtleControlFill, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(turn.steps.isEmpty)

                if showsSteps, !turn.steps.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(turn.steps) { step in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Image(
                                    systemName: step.isError
                                        ? "xmark.circle"
                                        : (step.isFinished ? "checkmark.circle" : "circle.dotted")
                                )
                                .font(.system(size: 10.5))
                                .foregroundStyle(step.isError ? Color.red.opacity(0.8) : palette.secondaryText)
                                Text(step.detail.map { "\(step.toolName) · \($0)" } ?? step.toolName)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(palette.secondaryText)
                                    .lineLimit(2)
                            }
                        }
                    }
                    .padding(.leading, 6)
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private var liveWorkingSummary: String {
        if let activeStep = turn.steps.last(where: { !$0.isFinished }) {
            return activeStep.detail.map { "\(activeStep.toolName): \($0)" } ?? activeStep.toolName
        }
        return String(localized: "Thinking…")
    }

    private var workedLabel: String? {
        if let duration = turn.workedDurationLabel {
            return duration
        }
        if !turn.steps.isEmpty {
            return turn.steps.count == 1 ? String(localized: "1 step") : String(localized: "\(turn.steps.count) steps")
        }
        return nil
    }

    private var memoryRow: some View {
        let count = turn.memoryReceipts.count
        let title = count == 1 ? String(localized: "1 memory used") : String(localized: "\(count) memories used")
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    showsMemory.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "brain")
                        .font(.system(size: 10.5))
                    Text(title)
                        .font(.system(size: 11.5))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(showsMemory ? 90 : 0))
                }
                .foregroundStyle(palette.secondaryText)
            }
            .buttonStyle(.plain)

            if showsMemory {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(turn.memoryReceipts) { receipt in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: receipt.title)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(palette.primaryText)
                            Text(verbatim: "\(receipt.scopeLabel) · \(receipt.matchReason)")
                                .font(.system(size: 11))
                                .foregroundStyle(palette.secondaryText)
                            if let excerpt = receipt.excerpt, !excerpt.isEmpty {
                                Text(verbatim: excerpt)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(palette.secondaryText)
                                    .lineLimit(3)
                            }
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    palette.subtleControlFill,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
            }
        }
    }
}

private struct OrbitAskApprovalInlineCard: View {
    let approval: BrowserAskApproval
    let onAnswer: (UUID, Bool, String?) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var folderPath = ""
    @State private var editsFolderPath = false

    private var palette: OrbitMobilePalette { OrbitMobilePalette(colorScheme: colorScheme) }

    private var needsFolderInput: Bool {
        approval.kind == .workspaceMissing || (approval.kind == .workspaceWrite && editsFolderPath)
    }

    private var trimmedPath: String {
        folderPath.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(approval.summary)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.primaryText)
                if let subtitle = approval.candidatePath.map(AskSessionStore.abbreviateHome)
                    ?? (approval.site.isEmpty ? nil : approval.site)
                {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                }
            }

            if needsFolderInput {
                TextField("/Users/you/Projects/app", text: $folderPath)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(size: 12, design: .monospaced))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(palette.subtleControlFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }

            HStack(spacing: 8) {
                if approval.kind == .workspaceWrite, !editsFolderPath {
                    primaryButton("Allow") { onAnswer(approval.id, true, approval.candidatePath) }
                    secondaryButton("Other…") {
                        folderPath = approval.candidatePath ?? ""
                        editsFolderPath = true
                    }
                    secondaryButton("Skip") { onAnswer(approval.id, false, nil) }
                } else if needsFolderInput {
                    primaryButton("Allow") { onAnswer(approval.id, true, trimmedPath) }
                        .disabled(!trimmedPath.hasPrefix("/"))
                    secondaryButton("Skip") { onAnswer(approval.id, false, nil) }
                } else {
                    primaryButton("Allow") { onAnswer(approval.id, true, nil) }
                    secondaryButton("Skip") { onAnswer(approval.id, false, nil) }
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(palette.subtleControlFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 0.5)
                )
        )
    }

    private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(palette.isDark ? Color.black : Color.white)
            .padding(.horizontal, 12)
            .frame(height: 26)
            .background(palette.primaryText, in: Capsule())
            .contentShape(Rectangle().inset(by: -9))
            .buttonStyle(.plain)
    }

    private func secondaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(palette.primaryText)
            .padding(.horizontal, 12)
            .frame(height: 26)
            .background(palette.subtleControlFill, in: Capsule())
            .contentShape(Rectangle().inset(by: -9))
            .buttonStyle(.plain)
    }
}
