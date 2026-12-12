import AppKit
import Observation
import QuartzCore
import SwiftUI

/// Shared state between Topbar/Sidebar `OrbitAgentBeadsButton` and `OrbitAgentBeadsCardOverlay`:
/// - Stable creation-slot order so dots NEVER jump slots when an agent changes state.
/// - Unified tight-hugging hover whisper pill in both Topbar and Sidebar (zero layout shift).
/// - Dedicated compact "Needs you" popover that auto-buds ONLY for pending approvals and
///   vanishes the instant you click Allow or Skip.
@Observable
@MainActor
final class OrbitAgentBeadsController {
    var isCardPresented = false
    var focusedThreadID: UUID?
    var urgentApprovalThreadID: UUID?
    var hoveredThreadID: UUID?
    /// 1-click handler: clicking any dot opens the quiet Companion Drawer (or switches the full Ask tab).
    @ObservationIgnored var onSelectDotInDrawer: ((UUID) -> Void)?
    /// Per-turn acknowledgment so follow-up turns on an already-read thread still surface a fresh green dot.
    var acknowledgedTurnIDs: Set<UUID> = []
    var lastAutoPoppedApprovalID: UUID?
    /// Tracks first-seen insertion order so each agent keeps its horizontal dot slot.
    /// Marked `@ObservationIgnored` so reading `activeThreads(in:)` from `body` never triggers an invalidation loop.
    @ObservationIgnored private var stableSlotOrder: [UUID] = []

    func isTurnAcknowledged(in thread: BrowserAskThread) -> Bool {
        guard let lastTurnID = thread.turns.last?.id else { return true }
        return acknowledgedTurnIDs.contains(lastTurnID)
    }

    func activeThreads(in ask: AskSessionStore?, activeDrawerThreadID: UUID? = nil) -> [BrowserAskThread] {
        guard let ask else { return [] }
        let live = ask.threads
            .filter { !$0.isArchived }
            .filter { thread in
                thread.pendingApproval != nil
                    || thread.isRunning
                    || (activeDrawerThreadID == thread.id && !thread.turns.isEmpty)
                    || (!isTurnAcknowledged(in: thread) && !(thread.turns.last?.reply.isEmpty ?? true))
            }

        // Register newly active threads in stable order without shuffling existing slots.
        let liveIDs = Set(live.map(\.id))
        stableSlotOrder.removeAll { !liveIDs.contains($0) }
        for thread in live.reversed() where !stableSlotOrder.contains(thread.id) {
            stableSlotOrder.append(thread.id)
        }

        let orderIndex = Dictionary(uniqueKeysWithValues: stableSlotOrder.enumerated().map { ($1, $0) })
        return live.sorted { lhs, rhs in
            (orderIndex[lhs.id] ?? Int.max) < (orderIndex[rhs.id] ?? Int.max)
        }
    }

    func toggleDot(_ threadID: UUID) {
        hoveredThreadID = nil
        urgentApprovalThreadID = nil
        if let onSelectDotInDrawer {
            isCardPresented = false
            focusedThreadID = nil
            onSelectDotInDrawer(threadID)
            return
        }
        if isCardPresented && focusedThreadID == threadID {
            isCardPresented = false
            focusedThreadID = nil
        } else {
            focusedThreadID = threadID
            isCardPresented = true
        }
    }

    func dismissUrgentPopover() {
        urgentApprovalThreadID = nil
    }

    func acknowledge(_ id: UUID, in ask: AskSessionStore?) {
        if let lastTurnID = ask?.thread(id)?.turns.last?.id {
            acknowledgedTurnIDs.insert(lastTurnID)
        }
        if focusedThreadID == id { focusedThreadID = nil }
        if urgentApprovalThreadID == id { urgentApprovalThreadID = nil }
        if hoveredThreadID == id { hoveredThreadID = nil }
        if activeThreads(in: ask).isEmpty {
            isCardPresented = false
        }
    }

    /// Marks a thread's latest turn read when it is no longer running or waiting on an approval.
    func acknowledgeIfIdle(_ id: UUID, in ask: AskSessionStore?) {
        guard let thread = ask?.thread(id), !thread.isRunning, thread.pendingApproval == nil else { return }
        acknowledge(id, in: ask)
    }

    func clearDone(in ask: AskSessionStore?) {
        let threads = activeThreads(in: ask)
        for t in threads where t.pendingApproval == nil && !t.isRunning {
            if let lastTurnID = t.turns.last?.id {
                acknowledgedTurnIDs.insert(lastTurnID)
            }
        }
        if !threads.contains(where: { $0.pendingApproval != nil || $0.isRunning }) {
            isCardPresented = false
            focusedThreadID = nil
            hoveredThreadID = nil
        }
    }

    /// Consistent concise thread title used uniformly across whisper pills, popovers, and drawer header.
    static func taskTag(for thread: BrowserAskThread) -> String {
        let raw = (thread.title.isEmpty ? (thread.turns.last?.prompt ?? "Ask") : thread.title)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return "Ask" }
        return raw.count > 26 ? String(raw.prefix(25)).trimmingCharacters(in: .whitespaces) + "…" : raw
    }
}

/// Borderless-safe pure-dot agent pill living directly inside Orbit's Topbar or Sidebar footer
/// (NEVER in the 5 pt bezel, so 0 pt borderless mode works identically).
/// - Zero pixels when idle (`working + blocked + unreadDone == 0`).
/// - Distinct 3-state visual language at crisp 7.5 pt scale:
///   - Steady amber dot = working in background (shared CoreAnimation phase)
///   - Coral `!` badge = needs you (Allow / Skip)
///   - Crisp green dot = done with unread result
/// - Dots never shift width or push neighbors on hover; hovering any dot shows one clean,
///   tight-hugging whisper bubble right under the Topbar (or above the Sidebar footer).
struct OrbitAgentBeadsButton: View {
    let ohm: OhmIntelligenceHost?
    let controller: OrbitAgentBeadsController
    var activeDrawerThreadID: UUID? = nil

    @Environment(\.colorScheme) private var colorScheme
    @State private var isPillHovered = false

    private var ask: AskSessionStore? {
        ohm?.intelligence?.ask
    }

    private var activeThreads: [BrowserAskThread] {
        controller.activeThreads(in: ask, activeDrawerThreadID: activeDrawerThreadID)
    }

    private var blockedThreads: [BrowserAskThread] {
        activeThreads.filter { $0.pendingApproval != nil }
    }

    private var isVisible: Bool {
        !activeThreads.isEmpty || controller.isCardPresented
    }

    var body: some View {
        Group {
            if isVisible {
                HStack(spacing: 4) {
                    ForEach(Array(activeThreads.prefix(5))) { thread in
                        let isDotHovered = !controller.isCardPresented && controller.hoveredThreadID == thread.id
                        let isFocused =
                            (controller.isCardPresented && controller.focusedThreadID == thread.id)
                            || (activeDrawerThreadID == thread.id)

                        Button {
                            OrbitHaptics.alignment()
                            withAnimation(OrbitTokens.floatAppearSpring) {
                                controller.toggleDot(thread.id)
                            }
                        } label: {
                            OrbitAgentBeadGlyph(state: beadState(for: thread))
                                .scaleEffect(isDotHovered || isFocused ? 1.20 : 1.0)
                                .animation(OrbitTokens.selectorSpring, value: isDotHovered || isFocused)
                                .frame(width: 20, height: OrbitTokens.controlHeight)
                                .background {
                                    if isFocused {
                                        Circle()
                                            .strokeBorder(
                                                OrbitTokens.primaryInk(for: colorScheme).opacity(0.55),
                                                lineWidth: 1.3
                                            )
                                            .frame(width: 18, height: 18)
                                    } else if isDotHovered {
                                        Circle()
                                            .fill(OrbitTokens.primaryInk(for: colorScheme).opacity(0.10))
                                            .frame(width: 18, height: 18)
                                    }
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .background {
                            OrbitDotHoverTracker { hovering in
                                guard !controller.isCardPresented else { return }
                                withAnimation(OrbitTokens.selectorSpring) {
                                    if hovering {
                                        controller.hoveredThreadID = thread.id
                                        if !thread.isRunning, let reply = thread.turns.last?.reply, !reply.isEmpty,
                                            OrbitKaTeXDetector.containsMath(reply)
                                        {
                                            OrbitKaTeXPrewarmer.preRender(
                                                text: reply,
                                                fontSize: 14.5,
                                                useSerif: false,
                                                isDark: colorScheme == .dark
                                            )
                                        }
                                    } else if controller.hoveredThreadID == thread.id {
                                        controller.hoveredThreadID = nil
                                    }
                                }
                            }
                        }
                        .accessibilityIdentifier("orbit-agent-dot-\(thread.id.uuidString)")
                        .accessibilityLabel(dotHelpText(for: thread))
                    }

                    if activeThreads.count > 5 {
                        Button {
                            withAnimation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.16)) {
                                controller.hoveredThreadID = nil
                                controller.focusedThreadID = nil
                                controller.urgentApprovalThreadID = nil
                                controller.isCardPresented.toggle()
                            }
                        } label: {
                            Text("+\(activeThreads.count - 5)")
                                .font(.system(size: 10, weight: .semibold, design: .rounded))
                                .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))
                                .padding(.trailing, 2)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, activeThreads.count == 1 ? 8 : 6)
                .frame(height: OrbitTokens.controlHeight)
                .background {
                    Capsule()
                        .fill(
                            controller.isCardPresented || isPillHovered
                                ? OrbitTokens.hoverFill(for: colorScheme)
                                : OrbitTokens.primaryInk(for: colorScheme).opacity(0.05)
                        )
                }
                .overlay {
                    Capsule()
                        .strokeBorder(OrbitTokens.windowSpecularRim(for: colorScheme), lineWidth: 0.5)
                }
                .fixedSize()
                .onHover { hovering in
                    withAnimation(.easeOut(duration: 0.14)) { isPillHovered = hovering }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("orbit-agent-beads")
                .accessibilityLabel("Active agents")
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }
        }
        .onChange(of: blockedThreads.first?.pendingApproval?.id) { _, approvalID in
            if let approvalID, approvalID != controller.lastAutoPoppedApprovalID,
                let blocked = blockedThreads.first
            {
                controller.lastAutoPoppedApprovalID = approvalID
                if !controller.isCardPresented {
                    withAnimation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.2)) {
                        controller.hoveredThreadID = nil
                        controller.urgentApprovalThreadID = blocked.id
                    }
                }
            } else if approvalID == nil {
                controller.urgentApprovalThreadID = nil
            }
        }
        .animation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.18), value: activeThreads.map(\.id))
    }

    private func beadState(for thread: BrowserAskThread) -> OrbitAgentBeadGlyph.State {
        if thread.pendingApproval != nil { return .blocked }
        if thread.isRunning { return .working }
        return .done
    }

    private func dotHelpText(for thread: BrowserAskThread) -> String {
        let label = OrbitAgentBeadsController.taskTag(for: thread)
        if thread.pendingApproval != nil { return "Needs you: \(label)" }
        if thread.isRunning { return "Working: \(label)" }
        return "Done: \(label)"
    }
}

/// Window-clamped overlay hosting:
/// 1. Full multi-agent `Agents` card when a dot is clicked (`controller.isCardPresented`).
/// 2. Compact dedicated "Needs you" approval popover when an agent needs permission.
/// 3. Tight-hugging 1-line hover whisper bubble (clamped cleanly within Sidebar or Topbar bounds).
struct OrbitAgentBeadsCardOverlay: View {
    let ohm: OhmIntelligenceHost?
    let controller: OrbitAgentBeadsController
    let showsSidebar: Bool
    let sidebarOnRight: Bool
    var activeDrawerThreadID: UUID? = nil
    var isAskDrawerVisible: Bool = false
    var isPalettePresented: Bool = false
    let onOpenInSplit: (UUID) -> Void
    let onOpenInTab: (UUID) -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var ask: AskSessionStore? { ohm?.intelligence?.ask }
    private var activeThreads: [BrowserAskThread] {
        controller.activeThreads(in: ask, activeDrawerThreadID: activeDrawerThreadID)
    }

    private var urgentThread: BrowserAskThread? {
        guard !controller.isCardPresented,
            let id = controller.urgentApprovalThreadID,
            let thread = activeThreads.first(where: { $0.id == id && $0.pendingApproval != nil })
        else { return nil }
        return thread
    }

    private var hoveredThread: BrowserAskThread? {
        guard !controller.isCardPresented,
            urgentThread == nil,
            let id = controller.hoveredThreadID,
            !(isAskDrawerVisible && activeDrawerThreadID == id)
        else { return nil }
        return activeThreads.first { $0.id == id }
    }

    private var topOverlayInset: CGFloat {
        showsSidebar ? 0 : (OrbitTokens.topbarHeight + 6)
    }

    private var trailingOverlayInset: CGFloat {
        if showsSidebar && !sidebarOnRight { return 0 }
        let base: CGFloat = (!showsSidebar || sidebarOnRight) ? 10 : 0
        // When the right Ask drawer is open, anchor overlays inside the webpage column to the left of the drawer
        // so whisper pills & popovers never cover the drawer header OR drawer transcript!
        if isAskDrawerVisible {
            let rightSidebarOffset: CGFloat = (showsSidebar && sidebarOnRight) ? OrbitTokens.sidebarWidth : 0
            return rightSidebarOffset + OrbitTokens.askDrawerWidth + OrbitTokens.bezel + 14
        }
        return base
    }

    private var alignment: Alignment {
        if showsSidebar {
            return sidebarOnRight ? .bottomTrailing : .bottomLeading
        }
        return .topTrailing
    }

    var body: some View {
        ZStack(alignment: alignment) {
            if controller.isCardPresented {
                // Leave Topbar / Sidebar footer interactive so clicking another dot switches focus smoothly.
                Color.clear
                    .contentShape(Rectangle())
                    .padding(.top, showsSidebar ? 0 : OrbitTokens.topbarHeight)
                    .padding(.bottom, showsSidebar ? 38 : 0)
                    .onTapGesture {
                        withAnimation(.easeOut(duration: 0.14)) {
                            controller.isCardPresented = false
                            controller.focusedThreadID = nil
                            controller.hoveredThreadID = nil
                        }
                    }

                OrbitAgentBeadsPopover(
                    threads: activeThreads,
                    focusedThreadID: controller.focusedThreadID,
                    onFocusThread: { id in controller.focusedThreadID = id },
                    onAnswerApproval: { thread, approval, allowed in
                        ask?.answer(
                            approval.id,
                            allowed: allowed,
                            chosenWorkspacePath: allowed ? (approval.candidatePath ?? thread.workspacePath) : nil
                        )
                    },
                    onStopThread: { id in ask?.stop(id) },
                    onDismissThread: { id in controller.acknowledge(id, in: ask) },
                    onOpenInSplit: { id in
                        var t = Transaction()
                        t.disablesAnimations = true
                        withTransaction(t) {
                            controller.acknowledge(id, in: ask)
                            controller.isCardPresented = false
                        }
                        onOpenInSplit(id)
                    },
                    onOpenInTab: { id in
                        var t = Transaction()
                        t.disablesAnimations = true
                        withTransaction(t) {
                            controller.acknowledge(id, in: ask)
                            controller.isCardPresented = false
                        }
                        onOpenInTab(id)
                    },
                    onClearDone: { controller.clearDone(in: ask) },
                    onClose: {
                        withAnimation(.easeOut(duration: 0.14)) {
                            controller.isCardPresented = false
                            controller.focusedThreadID = nil
                            controller.hoveredThreadID = nil
                        }
                    }
                )
                .clipShape(RoundedRectangle(cornerRadius: OrbitTokens.webViewCornerRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: OrbitTokens.webViewCornerRadius, style: .continuous)
                        .strokeBorder(OrbitTokens.windowSpecularRim(for: colorScheme), lineWidth: 0.5)
                }
                .orbitElevatedShadow(colorScheme: colorScheme, prominence: .popover)
                .padding(.top, topOverlayInset)
                .padding(.bottom, showsSidebar ? 42 : 0)
                .padding(.leading, showsSidebar && !sidebarOnRight ? 10 : 0)
                .padding(.trailing, trailingOverlayInset)
                .accessibilityIdentifier("orbit-agent-beads-card")
                .transition(
                    .orbitFluidPop(
                        anchor: showsSidebar ? (sidebarOnRight ? .bottomTrailing : .bottomLeading) : .topTrailing,
                        appearScale: 0.88,
                        dismissScale: 0.84,
                        appearBlur: 4,
                        dismissBlur: 5
                    ))
            } else if let thread = urgentThread, let approval = thread.pendingApproval {
                OrbitNeedsYouPopover(
                    thread: thread,
                    approval: approval,
                    maxWidth: showsSidebar ? (OrbitTokens.sidebarWidth - 20) : 304,
                    onAllow: {
                        OrbitHaptics.tick()
                        ask?.answer(
                            approval.id,
                            allowed: true,
                            chosenWorkspacePath: approval.candidatePath ?? thread.workspacePath
                        )
                        withAnimation(OrbitTokens.floatDismissSpring) {
                            controller.dismissUrgentPopover()
                        }
                    },
                    onSkip: {
                        OrbitHaptics.tick()
                        ask?.answer(approval.id, allowed: false)
                        withAnimation(OrbitTokens.floatDismissSpring) {
                            controller.dismissUrgentPopover()
                        }
                    },
                    onDismiss: {
                        withAnimation(OrbitTokens.floatDismissSpring) {
                            controller.dismissUrgentPopover()
                        }
                    }
                )
                .padding(.top, topOverlayInset)
                .padding(.bottom, showsSidebar ? 42 : 0)
                .padding(.leading, showsSidebar && !sidebarOnRight ? 10 : 0)
                .padding(.trailing, trailingOverlayInset)
                .accessibilityIdentifier("orbit-needs-you-popover")
                .transition(
                    .orbitFluidPop(
                        anchor: showsSidebar ? (sidebarOnRight ? .bottomTrailing : .bottomLeading) : .topTrailing,
                        appearScale: 0.86,
                        dismissScale: 0.82,
                        appearBlur: 4,
                        dismissBlur: 5
                    ))
            } else if let hovered = hoveredThread {
                dotWhisperPill(for: hovered)
                    .id("orbit-whisper-pill-singleton")
                    .padding(.top, topOverlayInset)
                    .padding(.bottom, showsSidebar ? 42 : 0)
                    .padding(.leading, showsSidebar && !sidebarOnRight ? 10 : 0)
                    .padding(.trailing, trailingOverlayInset)
                    .allowsHitTesting(false)
                    .transition(.identity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
        .allowsHitTesting(controller.isCardPresented || urgentThread != nil)
        .onExitCommand {
            controller.isCardPresented = false
            controller.urgentApprovalThreadID = nil
            controller.hoveredThreadID = nil
        }
        .animation(
            controller.isCardPresented ? OrbitTokens.floatAppearSpring : OrbitTokens.floatDismissSpring,
            value: controller.isCardPresented
        )
        .animation(
            controller.urgentApprovalThreadID != nil ? OrbitTokens.floatAppearSpring : OrbitTokens.floatDismissSpring,
            value: controller.urgentApprovalThreadID
        )
    }

    private func dotWhisperPill(for thread: BrowserAskThread) -> some View {
        let state: OrbitAgentBeadGlyph.State =
            thread.pendingApproval != nil
            ? .blocked
            : (thread.isRunning ? .working : .done)
        let detail: String = {
            if let approval = thread.pendingApproval {
                if approval.kind != .action, let ws = thread.workspaceName {
                    return "Allow access to \(ws)?"
                }
                return approval.summary
            }
            if thread.isRunning { return Self.humanLiveSummary(for: thread) }
            let reply = Self.plainPreview(thread.turns.last?.reply ?? "")
            return reply.isEmpty ? "Done" : reply
        }()
        let maxW: CGFloat = showsSidebar ? (OrbitTokens.sidebarWidth - 20) : 340

        return HStack(spacing: 6) {
            OrbitAgentBeadGlyph(state: state, size: 7.5)
            Text(verbatim: OrbitAgentBeadsController.taskTag(for: thread))
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(OrbitTokens.primaryInk(for: colorScheme))
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(showsSidebar ? 0 : 1)
            if let ws = thread.workspaceName, !showsSidebar {
                Text(verbatim: ws)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(OrbitTokens.primaryInk(for: colorScheme).opacity(0.08), in: Capsule())
                    .fixedSize()
            }
            Text("·")
                .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))
                .fixedSize()
            Text(verbatim: detail)
                .font(.system(size: 11.5))
                .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(showsSidebar ? 1 : 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(colorScheme == .dark ? Color(white: 0.125) : Color(white: 0.975), in: Capsule())
        .overlay {
            Capsule().strokeBorder(OrbitTokens.windowSpecularRim(for: colorScheme), lineWidth: 0.5)
        }
        .orbitElevatedShadow(colorScheme: colorScheme, prominence: .pill)
        .animation(OrbitTokens.microSpring, value: thread.id)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: maxW, alignment: showsSidebar && !sidebarOnRight ? .leading : .trailing)
    }

    static func humanLiveSummary(for thread: BrowserAskThread) -> String {
        let raw = thread.shortLiveSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = raw.lowercased()
        if lower.hasPrefix("mcp__") || lower.contains("__") {
            if lower.contains("read") || lower.contains("file") || lower.contains("workspace") {
                return "Reading files…"
            }
            if lower.contains("search") || lower.contains("grep") || lower.contains("find") {
                return "Searching code…"
            }
            if lower.contains("browser") || lower.contains("page") || lower.contains("tab") {
                return "Reading page…"
            }
            return "Working…"
        }
        return raw.isEmpty ? "Working…" : raw
    }

    /// Reuse Ask's parser so amounts such as $90 stay intact in the status preview.
    static func plainPreview(_ raw: String) -> String {
        for block in BrowserAskMathParser.blocks(in: String(raw.prefix(2400))) {
            let prose: String
            switch block {
            case .heading(let title), .paragraph(let title): prose = title
            case .displayMath, .code: continue
            }
            let text = BrowserAskMathParser.inlineSegments(in: prose).map { segment in
                switch segment {
                case .markdown(let text): return text
                case .math(let formula, _): return formula.contains("\\") ? "…" : formula
                }
            }.joined()
            guard !text.isEmpty else { continue }
            let parsed = try? AttributedString(
                markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
            return (parsed.map { String($0.characters) } ?? text).split(whereSeparator: \.isWhitespace).joined(
                separator: " ")
        }
        return ""
    }
}

/// Compact, dedicated auto-budding popover when an agent needs your input (Allow / Skip).
/// Uses click-first buttons with zero window-wide key hijack so typing or tab shortcuts (`⌘1`–`⌘9`)
/// can never accidentally grant filesystem access.
private struct OrbitNeedsYouPopover: View {
    let thread: BrowserAskThread
    let approval: BrowserAskApproval
    let maxWidth: CGFloat
    let onAllow: () -> Void
    let onSkip: () -> Void
    let onDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var primaryInk: Color { OrbitTokens.primaryInk(for: colorScheme) }
    private var secondaryInk: Color { OrbitTokens.secondaryInk(for: colorScheme) }
    private static let accentBlue = Color(red: 0.24, green: 0.52, blue: 1.0)
    private static let cachedHomePaths: [String] = {
        [
            ProcessInfo.processInfo.environment["HOME"],
            FileManager.default.homeDirectoryForCurrentUser.path,
        ]
        .compactMap { $0 }
        .map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
    }()

    private var promptCopy: String {
        if approval.kind != .action, let raw = approval.candidatePath ?? thread.workspacePath, !raw.isEmpty {
            let clean = raw.replacingOccurrences(of: "/private/var/", with: "/var/")
            let shown =
                Self.cachedHomePaths.first(where: { clean.hasPrefix($0 + "/") })
                .map { "~" + clean.dropFirst($0.count) }
                ?? clean
            return "Allow access to \(shown)?"
        }
        return approval.summary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                OrbitAgentBeadGlyph(state: .blocked, size: 7.5)
                Text(verbatim: OrbitAgentBeadsController.taskTag(for: thread))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(primaryInk)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
            }

            Text(verbatim: promptCopy)
                .font(.system(size: 12.5))
                .foregroundStyle(primaryInk.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button(action: onAllow) {
                    Text("Allow")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Self.accentBlue, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("orbit-needs-you-allow")

                Button(action: onSkip) {
                    Text("Skip")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(primaryInk)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(primaryInk.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("orbit-needs-you-skip")

                Spacer(minLength: 0)
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .frame(width: maxWidth)
        .background(colorScheme == .dark ? Color(white: 0.115) : Color(white: 0.985))
        .clipShape(RoundedRectangle(cornerRadius: OrbitTokens.webViewCornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: OrbitTokens.webViewCornerRadius, style: .continuous)
                .strokeBorder(OrbitTokens.windowSpecularRim(for: colorScheme), lineWidth: 0.5)
        }
        .orbitElevatedShadow(colorScheme: colorScheme, prominence: .popover)
    }
}

/// Distinct 3-state agent glyph at compact 7.5 pt scale:
/// - `.working`: synchronized breathing amber dot (shared phase across all running dots)
/// - `.blocked`: coral `!` badge (needs your input)
/// - `.done`: crisp green dot (finished cleanly, unread result ready)
struct OrbitAgentBeadGlyph: View {
    enum State { case working, blocked, done }
    let state: State
    var size: CGFloat = 7.5

    private static let workingAmber = Color(red: 0.96, green: 0.72, blue: 0.18)
    private static let blockedCoral = Color(red: 0.96, green: 0.39, blue: 0.28)
    private static let doneGreen = Color(red: 0.25, green: 0.82, blue: 0.53)

    var body: some View {
        ZStack {
            switch state {
            case .working:
                Circle().fill(Self.workingAmber)
                    .frame(width: size, height: size)
                    .shadow(color: Self.workingAmber.opacity(0.4), radius: 2.5)
            case .blocked:
                ZStack {
                    Circle()
                        .fill(Self.blockedCoral)
                        .frame(width: size + 2.0, height: size + 2.0)
                    Image(systemName: "exclamationmark")
                        .font(.system(size: max(6.0, size * 0.78), weight: .heavy))
                        .foregroundStyle(.white)
                }
            case .done:
                Circle()
                    .fill(Self.doneGreen)
                    .frame(width: size, height: size)
                    .shadow(color: Self.doneGreen.opacity(0.35), radius: 2)
            }
        }
        .frame(width: max(size + 3.5, 11), height: max(size + 3.5, 11))
    }
}

/// Solid-surface card for managing multiple live background agents with consistent SF typography.
private struct OrbitAgentBeadsPopover: View {
    let threads: [BrowserAskThread]
    let focusedThreadID: UUID?
    let onFocusThread: (UUID) -> Void
    let onAnswerApproval: (BrowserAskThread, BrowserAskApproval, Bool) -> Void
    let onStopThread: (UUID) -> Void
    let onDismissThread: (UUID) -> Void
    let onOpenInSplit: (UUID) -> Void
    let onOpenInTab: (UUID) -> Void
    let onClearDone: () -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var primaryInk: Color { OrbitTokens.primaryInk(for: colorScheme) }
    private var secondaryInk: Color { OrbitTokens.secondaryInk(for: colorScheme) }
    private var hairline: Color { OrbitTokens.hairlineDivider(for: colorScheme) }

    private var hasDone: Bool {
        threads.contains { $0.pendingApproval == nil && !$0.isRunning }
    }

    private var activeApprovalThread: BrowserAskThread? {
        if let focusedThreadID,
            let focused = threads.first(where: { $0.id == focusedThreadID && $0.pendingApproval != nil })
        {
            return focused
        }
        return threads.first { $0.pendingApproval != nil }
    }

    private func prewarmFocusedMathThread() {
        let candidate =
            threads.first(where: { $0.id == focusedThreadID && !$0.isRunning })
            ?? threads.first(where: { !$0.isRunning && OrbitKaTeXDetector.containsMath($0.turns.last?.reply ?? "") })
        if let reply = candidate?.turns.last?.reply, !reply.isEmpty {
            OrbitKaTeXPrewarmer.preRender(text: reply, fontSize: 14.5, useSerif: false, isDark: colorScheme == .dark)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("Agents")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(primaryInk)

                if threads.count > 1 {
                    Text("\(threads.count)")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(secondaryInk)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(primaryInk.opacity(0.08), in: Capsule())
                }

                Spacer()
                if hasDone {
                    Button("Clear Done", action: onClearDone)
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(secondaryInk)
                }
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(secondaryInk)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Rectangle().fill(hairline).frame(height: 0.5)

            if threads.isEmpty {
                Text("No active agents.")
                    .font(.system(size: 12))
                    .foregroundStyle(secondaryInk)
                    .padding(14)
            } else {
                let rows = VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(threads.prefix(6).enumerated()), id: \.element.id) { idx, thread in
                        threadRow(thread)
                        if idx < min(threads.count, 6) - 1 {
                            Rectangle().fill(hairline).frame(height: 0.5).padding(.horizontal, 14)
                        }
                    }
                }
                if threads.count <= 4 {
                    rows
                } else {
                    ScrollView(.vertical, showsIndicators: false) { rows }
                        .frame(maxHeight: 380)
                }
            }
        }
        .frame(width: 356)
        .background(colorScheme == .dark ? Color(white: 0.115) : Color(white: 0.985))
        .onAppear { prewarmFocusedMathThread() }
        .onChange(of: focusedThreadID) { _, _ in prewarmFocusedMathThread() }
    }

    private func threadRow(_ thread: BrowserAskThread) -> some View {
        let state: OrbitAgentBeadGlyph.State =
            thread.pendingApproval != nil
            ? .blocked
            : (thread.isRunning ? .working : .done)
        let isFocused = focusedThreadID == thread.id
        let latestReply = OrbitAgentBeadsCardOverlay.plainPreview(thread.turns.last?.reply ?? "")
        let contextChip = thread.workspaceName ?? (thread.turns.last?.attachedPage != nil ? "Page" : nil)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 7) {
                OrbitAgentBeadGlyph(state: state, size: 7.5)
                    .padding(.top, 2)
                Text(verbatim: thread.title.isEmpty ? (thread.turns.last?.prompt ?? "Agent") : thread.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(primaryInk)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if let chip = contextChip {
                    Text(verbatim: chip)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(secondaryInk)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(primaryInk.opacity(0.07), in: Capsule())
                        .fixedSize()
                }
                if state == .done {
                    Button {
                        onDismissThread(thread.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(secondaryInk.opacity(0.75))
                            .frame(width: 16, height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Dismiss")
                    .accessibilityLabel("Dismiss \(thread.title)")
                } else {
                    Color.clear
                        .frame(width: 16, height: 16)
                }
            }

            if let approval = thread.pendingApproval {
                let copy: String = {
                    if approval.kind != .action, let ws = thread.workspaceName {
                        return "Allow access to ~/…/\(ws)?"
                    }
                    return approval.summary
                }()
                Text(verbatim: copy)
                    .font(.system(size: 12.5))
                    .foregroundStyle(primaryInk.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    approvalActionButton(label: "Allow", isPrimary: true) {
                        onAnswerApproval(thread, approval, true)
                    }
                    approvalActionButton(label: "Skip", isPrimary: false) {
                        onAnswerApproval(thread, approval, false)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 2)
            } else if thread.isRunning {
                HStack(spacing: 10) {
                    Text(verbatim: OrbitAgentBeadsCardOverlay.humanLiveSummary(for: thread))
                        .font(.system(size: 11.5))
                        .foregroundStyle(secondaryInk)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button("Stop") { onStopThread(thread.id) }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(secondaryInk)
                    Button("Open") { onOpenInSplit(thread.id) }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(primaryInk.opacity(0.85))
                }
            } else if !latestReply.isEmpty {
                Text(verbatim: latestReply)
                    .font(.system(size: 12.5))
                    .foregroundStyle(primaryInk.opacity(0.82))
                    .lineSpacing(2)
                    .lineLimit(isFocused ? 4 : 2)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Button("Open in Ask") { onOpenInSplit(thread.id) }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(primaryInk.opacity(0.9))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(primaryInk.opacity(0.08), in: RoundedRectangle(cornerRadius: 5, style: .continuous))

                    Button("Open as Full Tab") { onOpenInTab(thread.id) }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(secondaryInk)
                    Spacer(minLength: 0)
                }
                .padding(.top, 1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(isFocused ? primaryInk.opacity(0.055) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            onFocusThread(thread.id)
        }
    }

    private func approvalActionButton(label: String, isPrimary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 11.5, weight: isPrimary ? .semibold : .medium))
                .foregroundStyle(isPrimary ? .white : primaryInk)
                .padding(.horizontal, 11)
                .padding(.vertical, 4.5)
                .background(
                    isPrimary ? Color(red: 0.24, green: 0.52, blue: 1.0) : primaryInk.opacity(0.07),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
        }
        .buttonStyle(.plain)
    }
}

/// Reliable AppKit `NSTrackingArea` hover detector for borderless titlebar / footer dots
/// (fires cleanly for both real pointer glides and synthetic mouse moves without blocking clicks).
private struct OrbitDotHoverTracker: NSViewRepresentable {
    let onHover: (Bool) -> Void

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.onHover = onHover
        return view
    }

    func updateNSView(_ nsView: TrackingView, context: Context) {
        nsView.onHover = onHover
    }

    final class TrackingView: NSView {
        var onHover: ((Bool) -> Void)?
        private var trackingArea: NSTrackingArea?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            onHover?(true)
        }

        override func mouseExited(with event: NSEvent) {
            onHover?(false)
        }
    }
}
