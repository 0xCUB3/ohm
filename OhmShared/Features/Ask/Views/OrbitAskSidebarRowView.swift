import SwiftUI

extension BrowserAskLifecycleState.Tone {
    /// Single unified status ink across sidebar rows, topbar status pill, Agents popover, and iOS.
    var color: Color {
        switch self {
        case .neutral: .secondary
        case .working: Color.accentColor
        case .warning: Color.orange
        case .danger: Color.red
        case .positive: Color.green
        }
    }
}

/// Single shared status glyph + optional label driven solely by `BrowserAskLifecycleState`.
struct OrbitAskStatusMark: View {
    let state: BrowserAskLifecycleState
    var showsLabel: Bool = true
    var labelOverride: String? = nil
    var labelStyle: Color? = nil

    private var toneColor: Color { state.tone.color }
    private var displayLabel: String { labelOverride ?? state.title }

    var body: some View {
        HStack(spacing: 4) {
            glyph
            if showsLabel, !displayLabel.isEmpty {
                Text(verbatim: displayLabel)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(labelStyle ?? toneColor)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private var glyph: some View {
        if state.showsSpinner {
            ProgressView()
                .controlSize(.mini)
                .scaleEffect(0.55)
                .frame(width: 10, height: 10)
        } else if let symbol = state.symbol {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(toneColor)
                .frame(width: 10, height: 10)
        } else if state.showsDot {
            Circle()
                .fill(toneColor)
                .frame(width: 6, height: 6)
                .frame(width: 10, height: 10)
        }
    }
}

/// Lightweight display snapshot rendered by `OrbitAskSidebarRowContent` for both
/// live Ask threads and the Settings live preview.
struct OrbitAskSidebarRowSnapshot: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let workspaceLabel: String?
    let workspaceIsFolder: Bool
    let hostName: String?
    let hostSymbol: String
    let hostIsRemote: Bool
    let providerID: String?
    let providerSymbol: String?
    let providerLabel: String?
    let status: BrowserAskLifecycleState
    let relativeTime: String
    let isPinned: Bool
    let isSettled: Bool

    @MainActor
    static func from(
        thread: BrowserAskThread,
        ask: AskSessionStore,
        now: Date = Date()
    ) -> OrbitAskSidebarRowSnapshot {
        let host = ask.host(of: thread)
        let provider = ask.provider(thread.providerID)
        let title = thread.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return OrbitAskSidebarRowSnapshot(
            id: thread.id.uuidString,
            title: title.isEmpty ? String(localized: "New Thread") : title,
            workspaceLabel: thread.contextLabel,
            workspaceIsFolder: thread.workspacePath != nil,
            hostName: host?.name,
            hostSymbol: host?.symbol ?? "desktopcomputer",
            hostIsRemote: thread.hostDeviceID != nil,
            providerID: thread.providerID,
            providerSymbol: provider?.symbol,
            providerLabel: provider?.title,
            status: thread.lifecycleState,
            relativeTime: thread.shortRelativeTime(relativeTo: now),
            isPinned: thread.isPinned,
            isSettled: thread.isSettled
        )
    }

    static func previewSamples(multipleHosts: Bool) -> [OrbitAskSidebarRowSnapshot] {
        [
            OrbitAskSidebarRowSnapshot(
                id: "preview-approval",
                title: "Fill out checkout shipping form and verify totals",
                workspaceLabel: "stripe.com",
                workspaceIsFolder: false,
                hostName: multipleHosts ? "Mac Studio" : "This Mac",
                hostSymbol: "macstudio",
                hostIsRemote: multipleHosts,
                providerID: "claude",
                providerSymbol: "sparkle",
                providerLabel: "Claude",
                status: .needsInput,
                relativeTime: "now",
                isPinned: false,
                isSettled: false
            ),
            OrbitAskSidebarRowSnapshot(
                id: "preview-working",
                title: "Refactor sidebar layout store and run SwiftPM tests",
                workspaceLabel: "ohm-browser",
                workspaceIsFolder: true,
                hostName: "This Mac",
                hostSymbol: "laptopcomputer",
                hostIsRemote: false,
                providerID: "codex",
                providerSymbol: "terminal",
                providerLabel: "Codex",
                status: .working,
                relativeTime: "1m",
                isPinned: false,
                isSettled: false
            ),
            OrbitAskSidebarRowSnapshot(
                id: "preview-settled",
                title: "Audit Tailscale ohmd idle RSS memory usage",
                workspaceLabel: "ohm-browser",
                workspaceIsFolder: true,
                hostName: multipleHosts ? "Mac mini" : "This Mac",
                hostSymbol: "macmini",
                hostIsRemote: multipleHosts,
                providerID: "antigravity",
                providerSymbol: "atom",
                providerLabel: "Antigravity",
                status: .settled,
                relativeTime: "2h",
                isPinned: false,
                isSettled: true
            ),
        ]
    }
}

/// Renders one sidebar thread card according to `AskSidebarRowLayout`.
struct OrbitAskSidebarRowContent: View {
    let snapshot: OrbitAskSidebarRowSnapshot
    let layout: AskSidebarRowLayout
    let showHost: Bool
    let isSelected: Bool
    var isHovered: Bool = false

    private var isMutedSettled: Bool {
        snapshot.isSettled && !isSelected && !isHovered
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(AskSidebarRowSlot.visibleLines) { slot in
                let tokens = visibleTokens(in: slot)
                if !tokens.isEmpty {
                    lineView(tokens)
                } else if layout.uniformHeight && !layout[slot].isEmpty {
                    Color.clear.frame(height: slot == .middle ? 15 : 13)
                }
            }
        }
        .opacity(isMutedSettled ? 0.56 : 1)
    }

    private func visibleTokens(in slot: AskSidebarRowSlot) -> [AskSidebarRowToken] {
        let raw = layout[slot]
        var rendered: [AskSidebarRowToken] = []
        for token in raw {
            if token.item == .spacer {
                rendered.append(token)
            } else if hasContent(for: token.item) {
                rendered.append(token)
            }
        }
        // Trim leading, trailing, or consecutive spacers left behind when optional items are absent.
        var trimmed: [AskSidebarRowToken] = []
        for token in rendered {
            if token.item == .spacer {
                if trimmed.isEmpty || trimmed.last?.item == .spacer { continue }
            }
            trimmed.append(token)
        }
        while trimmed.last?.item == .spacer {
            trimmed.removeLast()
        }
        return trimmed
    }

    private func hasContent(for item: AskSidebarRowItem) -> Bool {
        switch item {
        case .title, .statusTime:
            return true
        case .workspace:
            return snapshot.workspaceLabel != nil
        case .host:
            return showHost && snapshot.hostName != nil
        case .provider:
            return snapshot.providerID != nil || snapshot.providerSymbol != nil
        case .spacer:
            return true
        }
    }

    @ViewBuilder
    private func lineView(_ tokens: [AskSidebarRowToken]) -> some View {
        HStack(spacing: 5) {
            ForEach(tokens) { token in
                tokenView(token)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func tokenView(_ token: AskSidebarRowToken) -> some View {
        switch token.item {
        case .spacer:
            Spacer(minLength: 4)

        case .title:
            HStack(spacing: 5) {
                if snapshot.status == .unreadDone && !isSelected {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 5.5, height: 5.5)
                }
                Text(verbatim: snapshot.title)
                    .font(
                        .system(size: 12.5, weight: isSelected || snapshot.status == .unreadDone ? .medium : .regular)
                    )
                    .foregroundStyle(
                        isSelected
                            ? Color.primary
                            : (snapshot.isSettled ? Color.secondary : Color.primary.opacity(0.9))
                    )
                    .lineLimit(layout.titleWraps ? 2 : 1)
                    .truncationMode(.tail)
            }
            .layoutPriority(1)

        case .workspace:
            if let label = snapshot.workspaceLabel {
                HStack(spacing: 3) {
                    Image(systemName: snapshot.workspaceIsFolder ? "folder" : "globe")
                        .font(.system(size: 9.5))
                    if !token.compact {
                        Text(verbatim: label)
                            .font(.system(size: 10.5))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .foregroundStyle(.secondary)
            }

        case .host:
            if showHost, let hostName = snapshot.hostName {
                HStack(spacing: 3) {
                    Image(systemName: snapshot.hostSymbol)
                        .font(.system(size: 9.5))
                    if !token.compact {
                        Text(verbatim: hostName)
                            .font(.system(size: 10.5))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .foregroundStyle(.secondary)
                .help(hostName)
            }

        case .provider:
            if snapshot.providerID != nil || snapshot.providerSymbol != nil {
                OrbitProviderIcon(
                    providerID: snapshot.providerID,
                    fallbackSymbol: snapshot.providerSymbol ?? "cpu",
                    size: 13.5,
                    muted: isMutedSettled
                )
                .help(snapshot.providerLabel ?? "")
            }

        case .statusTime:
            statusTimeView
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    @ViewBuilder
    private var statusTimeView: some View {
        if snapshot.status.surfacesInShellStatus {
            OrbitAskStatusMark(state: snapshot.status, showsLabel: true)
        } else {
            Text(verbatim: snapshot.relativeTime)
                .font(.system(size: 10.5))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
        }
    }
}

/// Native, minimal Settings sheet for customizing Ask sidebar thread rows,
/// modeled on T3 Code's Sidebar Thread Rows editor.
struct OrbitSidebarRowLayoutSheet: View {
    @Bindable var store: AskSidebarRowLayoutStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var previewMultipleMacs = false
    @State private var selectedPreviewID = "preview-working"

    private var samples: [OrbitAskSidebarRowSnapshot] {
        OrbitAskSidebarRowSnapshot.previewSamples(multipleHosts: previewMultipleMacs)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    previewSection
                    presetBar
                    slotsEditor
                    optionsSection
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
            }
            Divider()
            footer
        }
        #if os(macOS)
            .frame(width: 540, height: 640)
        #endif
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Sidebar Thread Rows")
                .font(.system(size: 15, weight: .semibold))
            Text("Choose what each thread card shows, and where.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private var previewSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Preview")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("Macs", selection: $previewMultipleMacs) {
                    Text("This Mac").tag(false)
                    Text("Multi-Mac").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 164)
            }

            HStack {
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(samples) { sample in
                        let isSelected = sample.id == selectedPreviewID
                        Button {
                            selectedPreviewID = sample.id
                        } label: {
                            OrbitAskSidebarRowContent(
                                snapshot: sample,
                                layout: store.layout,
                                showHost: previewMultipleMacs,
                                isSelected: isSelected
                            )
                            .padding(.horizontal, 9)
                            .padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(
                                        isSelected
                                            ? Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.08)
                                            : Color.clear
                                    )
                            }
                            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(6)
                .frame(width: 248)
                .background {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(
                            colorScheme == .dark
                                ? Color.black.opacity(0.45)
                                : Color.white.opacity(0.95)
                        )
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 10)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.04 : 0.035))
            }
        }
    }

    private var presetBar: some View {
        HStack(spacing: 8) {
            Text("Preset")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer()
            ForEach(AskSidebarRowPreset.allCases) { preset in
                let active = store.layout.matchingPreset == preset
                Button {
                    withAnimation(.easeOut(duration: 0.15)) {
                        store.layout = store.layout.applying(preset: preset)
                    }
                } label: {
                    Text(preset.title)
                        .font(.system(size: 11.5, weight: active ? .medium : .regular))
                        .foregroundStyle(active ? .primary : .secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(active ? Color.primary.opacity(0.11) : Color.primary.opacity(0.04))
                        }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var slotsEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Rows: drag items between rows or click an item to configure.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

            ForEach(AskSidebarRowSlot.allCases) { slot in
                slotRow(slot)
            }
        }
    }

    private func slotRow(_ slot: AskSidebarRowSlot) -> some View {
        let tokens = store.layout[slot]
        return HStack(spacing: 8) {
            Text(slot.title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(slot == .hidden ? .tertiary : .secondary)
                .frame(width: 52, alignment: .leading)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if tokens.isEmpty {
                        Text(slot == .hidden ? "Nothing hidden" : "Empty (folds away)")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .padding(.vertical, 4)
                    } else {
                        ForEach(Array(tokens.enumerated()), id: \.element.id) { index, token in
                            tokenChip(token, in: slot, index: index, count: tokens.count)
                        }
                    }
                }
            }

            if slot.isVisibleLine {
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        store.layout = store.layout.addingSpacer(to: slot)
                    }
                } label: {
                    Image(systemName: "arrow.left.and.right")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color.primary.opacity(0.05))
                        }
                }
                .buttonStyle(.plain)
                .help("Add flexible spacer to \(slot.title) row")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(slot == .hidden ? 0.02 : 0.04))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    Color.primary.opacity(slot == .hidden ? 0.06 : 0.08),
                    style: slot == .hidden ? StrokeStyle(lineWidth: 0.75, dash: [3, 3]) : StrokeStyle(lineWidth: 0.75)
                )
        }
        .dropDestination(for: String.self) { items, _ in
            guard let tokenID = items.first else { return false }
            withAnimation(.easeOut(duration: 0.15)) {
                store.layout = store.layout.moving(tokenID: tokenID, to: slot)
            }
            return true
        }
    }

    private func tokenChip(
        _ token: AskSidebarRowToken,
        in slot: AskSidebarRowSlot,
        index: Int,
        count: Int
    ) -> some View {
        Menu {
            if slot.isVisibleLine {
                if index > 0 {
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) {
                            store.layout = store.layout.nudging(tokenID: token.id, by: -1)
                        }
                    } label: {
                        Label("Move Left", systemImage: "arrow.left")
                    }
                }
                if index < count - 1 {
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) {
                            store.layout = store.layout.nudging(tokenID: token.id, by: 1)
                        }
                    } label: {
                        Label("Move Right", systemImage: "arrow.right")
                    }
                }
                Divider()
            }

            ForEach(AskSidebarRowSlot.visibleLines) { target in
                if target != slot {
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) {
                            store.layout = store.layout.moving(tokenID: token.id, to: target)
                        }
                    } label: {
                        Label("Move to \(target.title)", systemImage: "arrow.up.arrow.down")
                    }
                }
            }

            if token.item.supportsCompact {
                Divider()
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        store.layout = store.layout.togglingCompact(tokenID: token.id)
                    }
                } label: {
                    Label(
                        token.compact ? "Show Icon & Label" : "Icon Only",
                        systemImage: token.compact ? "text.badge.plus" : "square.grid.2x2"
                    )
                }
            }

            if token.item == .title {
                Divider()
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        store.layout.titleWraps.toggle()
                    }
                } label: {
                    Label(
                        store.layout.titleWraps ? "Single Line" : "Wrap to 2 Lines",
                        systemImage: store.layout.titleWraps
                            ? "text.line.first.and.arrowtriangle.forward" : "text.alignleft"
                    )
                }
            }

            if token.item == .spacer {
                Divider()
                Button(role: .destructive) {
                    withAnimation(.easeOut(duration: 0.14)) {
                        store.layout = store.layout.removingSpacer(tokenID: token.id)
                    }
                } label: {
                    Label("Remove Spacer", systemImage: "trash")
                }
            } else if token.item.canHide && slot != .hidden {
                Divider()
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        store.layout = store.layout.moving(tokenID: token.id, to: .hidden)
                    }
                } label: {
                    Label("Hide", systemImage: "eye.slash")
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: token.item.symbol)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Text(chipTitle(for: token))
                    .font(.system(size: 11.5, weight: .medium))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        colorScheme == .dark
                            ? Color.white.opacity(token.item == .spacer ? 0.05 : 0.09)
                            : Color.white.opacity(token.item == .spacer ? 0.6 : 0.95)
                    )
            }
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
            }
        }
        .buttonStyle(.plain)
        .draggable(token.id)
    }

    private func chipTitle(for token: AskSidebarRowToken) -> String {
        if token.item == .title && store.layout.titleWraps {
            return String(localized: "Title (2 lines)")
        }
        if token.item.supportsCompact && token.compact {
            return "\(token.item.label) (Icon)"
        }
        return token.item.label
    }

    private var optionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(
                "Separate Working shelf at bottom",
                isOn: Binding(
                    get: { store.layout.workingShelfEnabled },
                    set: { store.layout.workingShelfEnabled = $0 }
                )
            )
            Toggle(
                "Keep uniform row height",
                isOn: Binding(
                    get: { store.layout.uniformHeight },
                    set: { store.layout.uniformHeight = $0 }
                )
            )
        }
        .font(.system(size: 12.5))
    }

    private var footer: some View {
        HStack {
            Button("Reset to Default") {
                withAnimation(.easeOut(duration: 0.15)) {
                    store.reset()
                }
            }
            .disabled(store.layout.isDefault)
            Spacer()
            Button("Done") {
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }
}
