import SwiftUI

/// Clean, 100% self-contained Orbit Ask surface for normal Tabs (`NativeView.ask`)
/// and iPad Split Panes. Renders native Latin Modern LaTeX via `OrbitAskMarkdownView`,
/// quiet collapsible `Worked for 3s ›` steps, optional Memory footnotes, inline
/// approvals, and a slim bottom composer with zero legacy Ohm UI dependencies.
struct OrbitMobileAskView: View {
    // MARK: - Static Variables

    static let attachesPageDefaultsKey = "ohm.ask.attachesPage"
    static let defaultMacDefaultsKey = "ohm.ask.defaultMac"

    // MARK: - Variables

    var showsHeader: Bool = true
    var space: SpaceModel? = nil
    var pageContext: BrowserAskPageContext? = nil
    var bottomOverlayInset: CGFloat = 0
    var onOpenDevicesSettings: (() -> Void)? = nil

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(OhmKernel.self) private var core: OhmKernel?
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
                    space: resolvedSpace,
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

    private var resolvedSpace: SpaceModel? {
        if let space { return space }
        guard let core else { return nil }
        guard let window = core.state.windows.values.first else {
            return core.state.workspaces.values.first?.spaces.models.first
        }
        return core.state.workspaces[window.workspaceID]?.spaces.model(window.shownSpaceID)
    }
}

private struct OrbitMobileAskContent: View {
    // MARK: - Static Variables

    private static let readingColumnWidth: CGFloat = 680

    // MARK: - Variables

    let ask: AskSessionStore
    let deviceLink: DeviceLinkSessionStore
    let showsHeader: Bool
    let space: SpaceModel?
    let pageContext: BrowserAskPageContext?
    let bottomOverlayInset: CGFloat
    let onOpenDevicesSettings: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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

    private var horizontalMargin: CGFloat {
        horizontalSizeClass == .regular ? 24 : 16
    }

    private var spaceTint: Color {
        OrbitAtmosphericBackdrop.spaceTintColor(for: space, isDark: palette.isDark)
    }

    private var spaceTintKey: String? {
        guard let space else { return nil }
        let color = space.settings.look.primaryColor
        return "\(space.id.uuidString):\(color.red),\(color.green),\(color.blue)"
    }

    private var baseSurfaceColor: Color {
        palette.isDark
            ? Color(red: 22 / 255, green: 22 / 255, blue: 25 / 255)
            : Color(red: 251 / 255, green: 251 / 255, blue: 250 / 255)
    }

    private var activeThread: BrowserAskThread? {
        if let selected = ask.selectedThread { return selected }
        return ask.threads.first
    }

    private var defaultMacID: UUID? {
        let macs = deviceLink.pairedMacs
        return macs.first { $0.id == OrbitMobileAskView.defaultMacID }?.id ?? macs.first?.id
    }

    var body: some View {
        Group {
            if deviceLink.pairedMacs.isEmpty {
                pairingEmptyState
            } else {
                VStack(spacing: 0) {
                    if showsHeader {
                        headerBar
                    }

                    transcriptArea
                    composerBar
                }
                .onAppear(perform: ensureThread)
                .task(id: activeThread?.id) {
                    if let id = activeThread?.id {
                        await ask.refreshMemoryReceipts(in: id)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(askBackdrop)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: spaceTintKey)
    }

    private var askBackdrop: some View {
        ZStack {
            baseSurfaceColor

            if !reduceTransparency {
                LinearGradient(
                    colors: [
                        spaceTint.opacity(palette.isDark ? 0.14 : 0.10),
                        spaceTint.opacity(palette.isDark ? 0.04 : 0.025),
                        Color.clear,
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                LinearGradient(
                    colors: [
                        palette.chromeGlassTint.opacity(palette.isDark ? 0.24 : 0.34),
                        Color.clear,
                    ],
                    startPoint: .top,
                    endPoint: .center
                )
            }
        }
        .accessibilityHidden(true)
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
                    settleButton(for: thread, inMenu: true)
                }
            } label: {
                HStack(spacing: 5) {
                    OrbitProviderIcon(providerID: activeThread?.providerID ?? ask.defaultProviderID, size: 13)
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
                settleButton(for: thread, inMenu: false)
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
        .frame(maxWidth: Self.readingColumnWidth)
        .padding(.horizontal, horizontalMargin)
        .frame(maxWidth: .infinity)
        .frame(height: 44)
        .overlay(alignment: .bottom) {
            LinearGradient(
                colors: [
                    Color.clear,
                    palette.hairline.opacity(0.65),
                    Color.clear,
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(height: 0.5)
            .padding(.horizontal, horizontalMargin)
        }
    }

    @ViewBuilder
    private func settleButton(for thread: BrowserAskThread, inMenu: Bool) -> some View {
        let action = {
            if thread.isSettled {
                ask.unsettleThread(thread.id)
            } else {
                ask.settleThread(thread.id)
            }
        }
        if inMenu {
            Button(action: action) {
                Label(
                    thread.isSettled ? "Un-settle" : "Settle",
                    systemImage: thread.isSettled ? "arrow.uturn.backward.circle" : "checkmark.circle"
                )
            }
        } else {
            Button(action: action) {
                Image(systemName: thread.isSettled ? "checkmark.circle.fill" : "checkmark.circle")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(thread.isSettled ? Color.green : palette.secondaryText)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle().inset(by: -6))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(thread.isSettled ? "Un-settle Thread" : "Settle Thread"))
        }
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
            Label {
                Text(verbatim: "\(thread.title)\(folder)\(badge)")
            } icon: {
                if thread.id == activeThread?.id {
                    Image(systemName: "checkmark")
                } else if thread.pendingApproval != nil {
                    Image(systemName: "exclamationmark.circle")
                } else if thread.isRunning {
                    Image(systemName: "ellipsis.circle")
                } else {
                    OrbitProviderIcon.menuImage(providerID: thread.providerID ?? ask.defaultProviderID, size: 14)
                }
            }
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
                        ForEach(Array(thread.turns.enumerated()), id: \.element.id) { index, turn in
                            VStack(alignment: .leading, spacing: 14) {
                                if index > 0,
                                    let handoff = OrbitAskHandoffRow.transition(
                                        from: thread.turns[index - 1],
                                        to: turn,
                                        fallbackProviderID: thread.providerID ?? ask.defaultProviderID,
                                        ask: ask
                                    )
                                {
                                    OrbitAskHandoffRow(
                                        from: handoff.from,
                                        to: handoff.to,
                                        hairlineColor: palette.hairline
                                    )
                                }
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
                            }
                            .id(turn.id)
                        }
                    }
                    .padding(.vertical, 16)
                    .frame(maxWidth: Self.readingColumnWidth, alignment: .leading)
                    .padding(.horizontal, horizontalMargin)
                    .frame(maxWidth: .infinity)
                } else {
                    VStack(spacing: 12) {
                        ZStack {
                            if !reduceTransparency {
                                Circle()
                                    .fill(
                                        RadialGradient(
                                            colors: [
                                                spaceTint.opacity(palette.isDark ? 0.16 : 0.12),
                                                Color.clear,
                                            ],
                                            center: .center,
                                            startRadius: 4,
                                            endRadius: 56
                                        )
                                    )
                                    .frame(width: 112, height: 112)
                            }
                            OrbitOhmEmblem(size: 46)
                                .foregroundStyle(palette.primaryText.opacity(0.18))
                        }
                        Text("Ask anything")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(palette.secondaryText)
                    }
                    .frame(maxWidth: Self.readingColumnWidth)
                    .padding(.horizontal, horizontalMargin)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 84)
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
        .frame(maxWidth: Self.readingColumnWidth)
        .padding(.horizontal, horizontalMargin)
        .padding(.top, 8)
        .padding(.bottom, 12 + (isComposerFocused ? 0 : bottomOverlayInset))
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsSteps = false
    @State private var showsMemory = false

    private var palette: OrbitMobilePalette { OrbitMobilePalette(colorScheme: colorScheme) }
    private var hasStepDetails: Bool { !turn.steps.isEmpty || !turn.reasoning.isEmpty }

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

            if turn.state.isRunning || hasStepDetails || turn.workedDurationLabel != nil {
                stepsDisclosure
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

    private static func durationLabel(from start: Date, to end: Date) -> String {
        let total = max(1, Int(end.timeIntervalSince(start).rounded()))
        if total < 60 { return "\(total)s" }
        let mins = total / 60
        let secs = total % 60
        return secs == 0 ? "\(mins)m" : "\(mins)m \(secs)s"
    }

    private var finishedHeaderLabel: String {
        if turn.state.endedEarly {
            if let end = turn.finishedAt {
                return "You stopped after \(Self.durationLabel(from: turn.startedAt, to: end))"
            }
            return "You stopped"
        }
        if let end = turn.finishedAt {
            return "Worked for \(Self.durationLabel(from: turn.startedAt, to: end))"
        }
        let count = turn.steps.count
        if count == 0 { return "Thought" }
        return count == 1 ? "1 step" : "\(count) steps"
    }

    private var stepsDisclosure: some View {
        TimelineView(.periodic(from: .now, by: turn.state.isRunning ? 1 : 3600)) { context in
            if turn.state.isRunning {
                liveStepsBody(now: context.date)
            } else {
                finishedStepsBody
            }
        }
    }

    private func liveStepsBody(now: Date) -> some View {
        let elapsed = Self.durationLabel(from: turn.startedAt, to: now)
        let thought = OrbitAskWorkSummary.liveThoughtLine(from: turn.reasoning)
        let completedSteps = turn.steps.filter(\.isFinished)
        let activeStep = turn.steps.last(where: { !$0.isFinished })
        let completedSummary = OrbitAskWorkSummary.describe(steps: completedSteps)
        let showsThinking = turn.reply.isEmpty && turn.approval == nil && activeStep == nil

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(verbatim: "Working for \(elapsed)")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.secondaryText)
                    .monospacedDigit()
                    .lineLimit(1)
                Spacer(minLength: 8)
            }
            .padding(.vertical, 2)

            if hasStepDetails {
                Rectangle()
                    .fill(palette.hairline)
                    .frame(height: 0.5)
            }

            if let completedSummary {
                Button {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                        showsSteps.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: completedSummary.symbol)
                            .font(.system(size: 12))
                            .foregroundStyle(palette.secondaryText)
                            .frame(width: 20, alignment: .center)
                        Text(verbatim: completedSummary.text)
                            .font(.system(size: 12.5))
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                        Image(systemName: showsSteps ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(palette.secondaryText.opacity(0.7))
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 22)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if showsSteps {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(completedSteps) { step in
                            stepRow(step)
                        }
                    }
                    .padding(.leading, 16)
                }
            }

            if !thought.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "brain")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: 20, height: 18, alignment: .center)
                    Text(verbatim: thought)
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
            }

            if let activeStep {
                stepRow(activeStep)
            } else if showsThinking {
                OrbitAskThinkingPulseRow(reduceMotion: reduceMotion)
            }

            Rectangle()
                .fill(palette.hairline)
                .frame(height: 0.5)
                .padding(.top, 2)
        }
    }

    private var finishedStepsBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                guard hasStepDetails else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                    showsSteps.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Text(verbatim: finishedHeaderLabel)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.secondaryText)
                        .monospacedDigit()
                        .lineLimit(1)
                    if hasStepDetails {
                        Image(systemName: showsSteps ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(palette.secondaryText.opacity(0.7))
                    }
                    Spacer(minLength: 8)
                    Text(
                        verbatim: (turn.finishedAt ?? turn.startedAt).formatted(date: .omitted, time: .shortened)
                    )
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.secondaryText.opacity(0.7))
                    .monospacedDigit()
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showsSteps, hasStepDetails {
                VStack(alignment: .leading, spacing: 8) {
                    if let summary = OrbitAskWorkSummary.describe(steps: turn.steps) {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Image(systemName: summary.symbol)
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.secondaryText)
                                    .frame(width: 20, alignment: .center)
                                Text(verbatim: summary.text)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(palette.secondaryText)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(turn.steps) { step in
                                    stepRow(step)
                                }
                            }
                            .padding(.leading, 16)
                        }
                    }

                    if !turn.reasoning.isEmpty {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "brain")
                                .font(.system(size: 12.5))
                                .foregroundStyle(palette.secondaryText)
                                .frame(width: 20, height: 18, alignment: .center)
                            ScrollView(showsIndicators: false) {
                                Text(verbatim: turn.reasoning)
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.secondaryText)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 220)
                        }
                    }
                }
                .padding(.bottom, 4)
            }

            Rectangle()
                .fill(palette.hairline)
                .frame(height: 0.5)
        }
    }

    private func stepRow(_ step: BrowserAskStep) -> some View {
        let detail = OrbitAskWorkSummary.scrubbedDetail(for: step)
        let isActive = !step.isFinished && !step.isError
        let label =
            isActive
            ? OrbitAskWorkSummary.activeActionLabel(for: step.toolName)
            : OrbitAskWorkSummary.actionLabel(for: step.toolName)

        return HStack(spacing: 6) {
            Image(systemName: OrbitAskWorkSummary.symbol(for: step.toolName))
                .font(.system(size: 11.5))
                .foregroundStyle(palette.secondaryText)
                .frame(width: 20, alignment: .center)

            if isActive {
                OrbitActivityShimmer(active: true, reduceMotion: reduceMotion) {
                    HStack(spacing: 5) {
                        Text(verbatim: label)
                            .font(.system(size: 12.5))
                            .lineLimit(1)
                        if let detail {
                            Text(verbatim: detail)
                                .font(.system(size: 12.5, design: detail.hasPrefix("/") ? .monospaced : .default))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
            } else {
                Text(verbatim: label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.primaryText.opacity(0.86))
                    .lineLimit(1)
                if let detail {
                    Text(verbatim: detail)
                        .font(.system(size: 12, design: detail.hasPrefix("/") ? .monospaced : .default))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 4)
            if step.isError {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.red.opacity(0.8))
                    .frame(width: 14, height: 14)
            } else if step.isFinished {
                Image(systemName: "checkmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(palette.secondaryText.opacity(0.7))
                    .frame(width: 14, height: 14)
            }
        }
        .frame(minHeight: 22)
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
