import OhmCore
import SwiftUI

#if os(iOS)
    private let orbitPromptControlSize = ControlSize.small
#else
    private let orbitPromptControlSize = ControlSize.regular
#endif

private func trimmedNonEmpty(_ raw: String?) -> String? {
    let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed?.isEmpty == false ? trimmed : nil
}

extension View {
    fileprivate func orbitPromptCardSurface(hasSurface: Bool, accessibilityPrefix: String) -> some View {
        padding(hasSurface ? 12 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if hasSurface { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.fill.quaternary) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(accessibilityPrefix)
    }
}

extension BrowserAskApproval {
    /// Whether its card shows or opens the page it is about, on the paired Mac that runs `thread`.
    func opensRemotePage(in thread: BrowserAskThread, allowsTakeover: Bool = true) -> Bool {
        thread.hostDeviceID != nil && allowsTakeover && (canTakeover || waitsForPerson) && kind == .action
    }
}

/// Shared approval view for Orbit (Mac composer, popovers, iOS Ask & Agents sheet); click-first native controls only.
struct OrbitApprovalCard: View {
    // MARK: - Static Variables

    private static let maxVisibleDiffs = 4
    #if os(iOS)
        /// What is asked for shows before the buttons that allow it.
        private static let opensDetails = true
    #else
        private static let opensDetails = false
    #endif

    // MARK: - Variables

    let approval: BrowserAskApproval
    let thread: BrowserAskThread
    let ask: AskSessionStore
    var title: String?
    var hasSurface = true
    var accessibilityPrefix = "orbit-ask-approval"
    /// Whether the person may still answer, asked again as they do.
    var canAnswer: () -> Bool = { true }
    var willPickFolder: () -> Void = {}
    /// Opens a local tab in place without stopping a waiting sign-in turn.
    var onOpenLocalTab: ((UUID) -> Void)? = nil

    @State private var showsDetail = Self.opensDetails
    @State private var showsPathEntry = false
    @State private var typedPath = ""
    @State private var oneTimeCode = ""
    @State private var isSubmittingCode = false
    @State private var codeError: String?
    @State private var decodedPreview: CGImage?

    private var isRemoteHost: Bool { thread.hostDeviceID != nil }
    private var isResolving: Bool { ask.answerDeliveries[approval.id] == .sending || isSubmittingCode }
    private var isConfirming: Bool { ask.answerDeliveries[approval.id] == .confirming }
    private var opensSettings: Bool { approval.app?.opensSettings == true }
    private var isHumanCheck: Bool { approval.isHumanCheck }
    private var waitsForPerson: Bool { approval.waitsForPerson }
    private var isRemoteCodePrompt: Bool {
        isRemoteHost && canOpenRemotePage && approval.asksToSignIn && approval.signInNeed == .code
    }
    private var canOpenRemotePage: Bool {
        approval.opensRemotePage(in: thread, allowsTakeover: ask.takeover.allowsRemoteTakeover(on: thread.hostDeviceID))
    }
    private var showsRemotePreview: Bool { canOpenRemotePage && !isRemoteCodePrompt && !approval.isPayment }
    /// When Live Page is enabled for a waiting handoff, Open Page is the sole primary action on the card
    /// and Done lives inside the opened Live Page window itself.
    private var opensLivePageForDone: Bool { waitsForPerson && canOpenRemotePage && !isRemoteCodePrompt }
    /// The page to show above the buttons, which opens it, so no button needs to.
    private var preview: CGImage? { showsRemotePreview ? decodedPreview : nil }
    private var remotePreviewData: Data? {
        guard showsRemotePreview else { return nil }
        return ask.takeover.surfaces(
            for: thread.id, hostDeviceID: thread.hostDeviceID, remoteSessionID: thread.remoteSessionID
        ).compactMap { ask.takeover.previewSnapshot(for: $0.id, in: thread.id)?.data ?? $0.previewJPEG }.first
    }
    private var errorMessage: String? {
        if let codeError { return codeError }
        switch ask.answerDeliveries[approval.id] {
        case .failed: return String(localized: "Could not deliver decision. Try again.")
        case .authFailed(let message): return message
        case .confirming, .sending, nil: return nil
        }
    }
    private var displayedReason: String? {
        if isRemoteHost && waitsForPerson && !canOpenRemotePage {
            let host = ask.hostName(for: thread.hostDeviceID)
            return String(localized: "Finish on \(host), then choose Done.")
        }
        guard let raw = trimmedNonEmpty(approval.reason) else { return nil }
        return isRemoteHost && raw.contains("Click the page to open it")
            ? String(localized: "Agents carry on automatically once you’re done.") : raw
    }
    private var folder: String? {
        trimmedNonEmpty(approval.candidatePath ?? thread.workspacePath).map {
            ApprovalTextSanitizer.sanitize(AskSessionStore.abbreviateHome($0))
        }
    }
    private var queuePosition: String? {
        let count = thread.turns.last?.pendingApprovals.count ?? 0
        return count > 1 ? String(localized: "1 of \(count)") : nil
    }
    private var prompt: String {
        if isHumanCheck { return String(localized: "Verify you’re human") }
        guard approval.kind == .workspaceWrite, let folder else { return approval.summary }
        return String(localized: "Allow access to \(folder)?")
    }
    private var subtitle: String? {
        switch approval.kind {
        case .workspaceWrite: return nil
        case .workspaceMissing: return folder
        case .action where approval.app != nil:
            guard opensSettings else { return nil }
            guard isRemoteHost else { return String(localized: "Ohm opens the right place and waits for you.") }
            let hostName = ask.hostName(for: thread.hostDeviceID)
            return String(
                localized: "Opens System Settings on \(hostName). Allow Ohm there, then reopen Ohm if prompted.")
        case .action:
            let details = [place, approval.isUndoable ? String(localized: "Can be undone") : ""].filter { !$0.isEmpty }
            return details.isEmpty ? nil : details.joined(separator: " • ")
        }
    }
    /// The site or Mac app the action works in (hides raw lowercase tool names like `browser_click`).
    private var place: String {
        guard approval.site.isEmpty else { return approval.site }
        return approval.toolName.contains { !$0.isLowercase && $0 != "_" } ? approval.toolName : ""
    }
    private var primaryTitle: String {
        switch approval.kind {
        case .workspaceWrite: return String(localized: "Use Folder")
        case .workspaceMissing: return isRemoteHost ? String(localized: "Allow") : String(localized: "Choose Folder…")
        case .action where approval.app != nil:
            return opensSettings ? String(localized: "Continue") : String(localized: "Allow")
        case .action where isHumanCheck:
            return trimmedNonEmpty(approval.actionVerb) ?? String(localized: "Continue")
        case .action:
            return trimmedNonEmpty(approval.actionVerb)
                ?? (approval.fieldDiffs.isEmpty ? String(localized: "Allow") : String(localized: "Confirm"))
        }
    }
    private var canTakeOver: Bool {
        !canOpenRemotePage && !waitsForPerson && approval.kind == .action && approval.app == nil
            && thread.boundTabID != nil
    }
    private var needsPath: Bool { showsPathEntry || (isRemoteHost && approval.kind == .workspaceMissing) }
    private var path: String { trimmedNonEmpty(typedPath) ?? "" }
    private var detail: String? { trimmedNonEmpty(approval.detail) }

    #if os(iOS)
        @Environment(\.verticalSizeClass) private var verticalSizeClass
        /// Keeps the card near a third of the screen, with the buttons in reach under it.
        private var detailHeight: CGFloat { verticalSizeClass == .compact ? 96 : 190 }
    #endif

    // MARK: - Body

    var body: some View {
        let fields = approval.fieldDiffs.keys.sorted()
        let hiddenFields = fields.dropFirst(Self.maxVisibleDiffs)
        let previewData = remotePreviewData
        VStack(alignment: .leading, spacing: 10) {
            if title != nil || queuePosition != nil { header }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: prompt).font(.body).fixedSize(horizontal: false, vertical: true)
                if let subtitle {
                    Text(verbatim: subtitle).font(.subheadline).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                if let reason = displayedReason {
                    Text(verbatim: reason).font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let preview {
                Button(action: openRemotePage) {
                    Image(decorative: preview, scale: 1).resizable().aspectRatio(contentMode: .fill)
                        .frame(maxWidth: .infinity, maxHeight: 150)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(.separator, lineWidth: 0.5)
                        }
                }
                .buttonStyle(OrbitFavoriteTileButtonStyle(pressedScale: 0.985))
                .disabled(isResolving)
                .help("Open Page")
                .accessibilityLabel("Open Page")
                .accessibilityIdentifier("\(accessibilityPrefix)-open-page")
            }
            if isRemoteCodePrompt { remoteCodeEntry }
            if !fields.isEmpty {
                diffList(fields.prefix(Self.maxVisibleDiffs)).accessibilityElement(children: .combine)
            }
            if detail != nil || !hiddenFields.isEmpty {
                DisclosureGroup("Details", isExpanded: $showsDetail) {
                    #if os(iOS)
                        ScrollView {
                            VStack(alignment: .leading, spacing: 6) {
                                if !hiddenFields.isEmpty { diffList(hiddenFields) }
                                if let detail { detailText(detail).foregroundStyle(.primary) }
                            }
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(maxHeight: detailHeight)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 4)
                    #else
                        VStack(alignment: .leading, spacing: 6) {
                            if !hiddenFields.isEmpty { diffList(hiddenFields) }
                            if let detail {
                                ScrollView { detailText(detail) }
                                    .scrollBounceBehavior(.basedOnSize)
                                    .frame(maxHeight: 160)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                    #endif
                }
                .font(.subheadline).foregroundStyle(.secondary)
                .accessibilityIdentifier("\(accessibilityPrefix)-details")
            }
            if needsPath {
                TextField("/Users/you/Projects/app", text: $typedPath)
                    .textFieldStyle(.roundedBorder)
                    #if os(iOS)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    #endif
                    .onSubmit { if path.hasPrefix("/") { answer(true, path) } }
                    .disabled(isResolving)
            }
            if isResolving {
                HStack(spacing: 6) {
                    OrbitQuietProgressRing(size: 12)
                    Text(isRemoteHost ? "Waiting for Mac…" : "Sending…").font(.subheadline).foregroundStyle(.secondary)
                }
            } else if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.subheadline).foregroundStyle(OhmStatusTone.danger.color)
            }
            actionRow
        }
        .orbitPromptCardSurface(hasSurface: hasSurface, accessibilityPrefix: accessibilityPrefix)
        .onChange(of: previewData, initial: true) { _, data in
            decodedPreview = data.flatMap(AskTakeoverDecoder.decodeJPEG)
        }
        .task(id: showsRemotePreview ? approval.id : nil) {
            guard showsRemotePreview, let hostID = thread.hostDeviceID, let sessionID = thread.remoteSessionID,
                previewData == nil
            else { return }
            await ask.takeover.refreshSurfaces(
                for: thread.id, remoteSessionID: sessionID, hostDeviceID: hostID, includePreviews: true)
        }
    }

    // MARK: - Subviews

    private var header: some View {
        HStack(spacing: 6) {
            if let title { Text(verbatim: title).font(.headline).lineLimit(1).truncationMode(.tail) }
            Spacer(minLength: 4)
            if let queuePosition {
                Text(verbatim: queuePosition).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }

    private func detailText(_ detail: String) -> some View {
        Text(verbatim: detail).font(.subheadline.monospaced()).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var actionRow: some View {
        HStack(spacing: 8) {
            if approval.kind == .workspaceWrite, !showsPathEntry { Button("Other…", action: chooseOtherFolder) }
            if approval.app != nil, approval.alwaysTitle != nil {
                Button("Never") { if canAnswer() { ask.neverAllow(approval.id) } }
            }
            Spacer(minLength: 0)
            Button(waitsForPerson ? "Not Now" : "Don’t Allow") { answer(false) }
                .accessibilityIdentifier("\(accessibilityPrefix)-skip")
            if opensLivePageForDone {
                Button("Open Page", systemImage: "macwindow", action: openRemotePage)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("\(accessibilityPrefix)-open-page")
            } else {
                if canOpenRemotePage {
                    if preview == nil {
                        Button("Open Page", systemImage: "macwindow", action: openRemotePage)
                            .accessibilityIdentifier("\(accessibilityPrefix)-open-page")
                    }
                } else if !isRemoteHost, waitsForPerson, let tabID = approval.tabID, let onOpenLocalTab {
                    Button("Open Page", systemImage: "macwindow") { onOpenLocalTab(tabID) }
                        .accessibilityIdentifier("\(accessibilityPrefix)-open-page")
                }
                #if os(iOS)
                    if canTakeOver {
                        Button("Take Over", action: takeOver)
                            .accessibilityIdentifier("\(accessibilityPrefix)-take-over")
                    }
                #endif
                if !isRemoteCodePrompt {
                    primaryButton.buttonStyle(.borderedProminent)
                        .disabled(needsPath && !path.hasPrefix("/"))
                        .accessibilityIdentifier("\(accessibilityPrefix)-allow")
                }
            }
        }
        .buttonStyle(.bordered)
        .controlSize(orbitPromptControlSize)
        .disabled(isResolving || isConfirming)
    }

    private var remoteCodeEntry: some View {
        HStack(spacing: 8) {
            TextField("Verification code", text: $oneTimeCode)
                .textFieldStyle(.roundedBorder).textContentType(.oneTimeCode)
                #if os(iOS)
                    .keyboardType(.asciiCapable).textInputAutocapitalization(.never).autocorrectionDisabled()
                #endif
                .onSubmit(submitCode).disabled(isResolving)
                .accessibilityIdentifier("\(accessibilityPrefix)-otp-field")
            Button("Continue", action: submitCode)
                .buttonStyle(.borderedProminent).controlSize(orbitPromptControlSize)
                .disabled(isResolving || trimmedNonEmpty(oneTimeCode) == nil)
                .accessibilityIdentifier("\(accessibilityPrefix)-otp-submit")
        }
    }

    @ViewBuilder
    private var primaryButton: some View {
        #if os(macOS)
            if approval.alwaysTitle != nil || canTakeOver {
                Menu(primaryTitle) {
                    Group {
                        if let title = approval.alwaysTitle { alwaysButton(title) }
                        if canTakeOver { Button("Take Over", systemImage: "hand.raised", action: takeOver) }
                    }.labelStyle(.titleAndIcon)
                } primaryAction: {
                    allow()
                }
                .menuStyle(.button).fixedSize()
            } else {
                Button(primaryTitle, action: allow)
            }
        #else
            if let title = approval.alwaysTitle {
                Menu(primaryTitle) {
                    Group {
                        Button("Allow Once", systemImage: "checkmark", action: allow)
                        alwaysButton(title)
                    }.labelStyle(.titleAndIcon)
                }
                .menuStyle(.button).fixedSize()
            } else {
                Button(primaryTitle, action: allow)
            }
        #endif
    }

    private func alwaysButton(_ title: String) -> some View {
        Button(title, systemImage: "checkmark.shield") { if canAnswer() { ask.allowAlways(approval.id) } }
    }

    private func diffList(_ fields: ArraySlice<String>) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 3) {
            ForEach(fields, id: \.self) { field in
                GridRow {
                    Text(verbatim: field).foregroundStyle(.secondary)
                    Text(verbatim: approval.fieldDiffs[field] ?? "").foregroundStyle(.primary).truncationMode(.middle)
                }.lineLimit(1)
            }
        }.font(.subheadline)
    }

    // MARK: - Actions

    private func answer(_ allowed: Bool, _ path: String? = nil) {
        if canAnswer() { ask.answer(approval.id, allowed: allowed, chosenWorkspacePath: path) }
    }

    private func allow() {
        switch approval.kind {
        case .action: answer(true)
        case .workspaceWrite: answer(true, showsPathEntry ? path : approval.candidatePath ?? thread.workspacePath)
        case .workspaceMissing where isRemoteHost: answer(true, path)
        case .workspaceMissing: pickFolder()
        }
    }

    private func takeOver() { if canAnswer() { ask.takeOver(thread.id) } }

    private func openRemotePage() { if canAnswer() { ask.openRemoteTakeover(for: approval, in: thread) } }

    private func submitCode() {
        guard canAnswer(), let hostID = thread.hostDeviceID, let sessionID = thread.remoteSessionID,
            let code = trimmedNonEmpty(oneTimeCode)
        else { return }
        isSubmittingCode = true
        codeError = nil
        Task {
            let result = await ask.takeover.submitOneTimeCode(
                code, chatID: sessionID, approvalID: approval.id, hostDeviceID: hostID)
            isSubmittingCode = false
            if result.accepted {
                oneTimeCode = ""
            } else {
                codeError = result.errorMessage ?? String(localized: "Could not send code. Try Open Page.")
            }
        }
    }

    private func chooseOtherFolder() {
        guard isRemoteHost else { return pickFolder() }
        typedPath = approval.candidatePath ?? ""
        showsPathEntry = true
    }

    private func pickFolder() {
        #if os(macOS)
            willPickFolder()
            OrbitAskComposerView.pickLocalFolder(startingAt: approval.candidatePath ?? thread.workspacePath) {
                answer(true, $0)
            }
        #endif
    }
}

// MARK: - Secret Request

/// Inline private credential prompt shared by Mac and iOS; entered values are never saved to chat history.
struct OrbitSecretRequestCard: View {
    // MARK: - Types

    struct Field: Identifiable, Hashable, Sendable {
        let name: String
        let label: String
        var placeholder: String?
        var secret: Bool = true
        var isOptional: Bool = false
        var id: String { name }
    }

    // MARK: - Variables

    let label: String
    let reason: String
    let fields: [Field]
    var threadTitle: String? = nil
    var providerName: String? = nil
    var workspaceName: String? = nil
    var deliveryDescription: String? = nil
    var ttlSeconds: Int? = nil
    var url: URL? = nil
    var hasSurface = true
    var accessibilityPrefix = "orbit-ask-secret-request"
    let onSubmit: ([String: String]) -> Void
    let onCancel: () -> Void

    @Environment(\.openURL) private var openURL
    @State private var values: [String: String] = [:]

    private var attributionSummary: String? {
        var parts = [threadTitle, providerName, workspaceName, deliveryDescription].compactMap(trimmedNonEmpty)
        if let ttlSeconds, ttlSeconds > 0 {
            if ttlSeconds >= 60, ttlSeconds % 60 == 0 {
                let minutes = ttlSeconds / 60
                parts.append(
                    minutes == 1
                        ? String(localized: "Deleted after 1 minute")
                        : String(localized: "Deleted after \(minutes) minutes"))
            } else {
                parts.append(
                    ttlSeconds == 1
                        ? String(localized: "Deleted after 1 second")
                        : String(localized: "Deleted after \(ttlSeconds) seconds"))
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }
    private var canSubmit: Bool {
        fields.allSatisfy { $0.isOptional || trimmedNonEmpty(values[$0.name]) != nil }
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Label(label, systemImage: "lock.shield").font(.headline).fixedSize(horizontal: false, vertical: true)
                Text(verbatim: reason).font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let attributionSummary {
                    Text(verbatim: attributionSummary).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(2).truncationMode(.middle)
                        .accessibilityIdentifier("\(accessibilityPrefix)-attribution")
                }
            }
            if let url {
                Button("Open Sign-In Page", systemImage: "arrow.up.right.square") { openURL(url) }
                    #if os(macOS)
                        .buttonStyle(.link)
                    #else
                        .buttonStyle(.borderless)
                    #endif
                    .controlSize(orbitPromptControlSize)
                    .accessibilityIdentifier("\(accessibilityPrefix)-open-signin")
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(fields) { field in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: field.label).font(.subheadline).foregroundStyle(.secondary)
                        inputField(for: field)
                    }
                }
            }
            Text("Goes straight to the tool. Never saved in the chat.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Cancel", action: cancel).accessibilityIdentifier("\(accessibilityPrefix)-cancel")
                Button("Send Privately", action: submit).buttonStyle(.borderedProminent)
                    .disabled(!canSubmit).accessibilityIdentifier("\(accessibilityPrefix)-submit")
            }
            .buttonStyle(.bordered).controlSize(orbitPromptControlSize)
        }
        .orbitPromptCardSurface(hasSurface: hasSurface, accessibilityPrefix: accessibilityPrefix)
        .onDisappear(perform: clearValues)
    }

    // MARK: - Subviews

    @ViewBuilder
    private func inputField(for field: Field) -> some View {
        let prompt = field.placeholder ?? ""
        let binding = Binding(get: { values[field.name] ?? "" }, set: { values[field.name] = $0 })
        Group {
            if field.secret { SecureField(prompt, text: binding) } else { TextField(prompt, text: binding) }
        }
        .textFieldStyle(.roundedBorder).autocorrectionDisabled()
        #if os(iOS)
            .textInputAutocapitalization(.never)
        #endif
        .accessibilityLabel(field.label)
        .accessibilityIdentifier("\(accessibilityPrefix)-field-\(field.name)")
    }

    // MARK: - Actions

    private func clearValues() {
        for key in Array(values.keys) { values[key] = "" }
        values.removeAll()
    }

    private func submit() {
        guard canSubmit else { return }
        var submitted: [String: String] = [:]
        for field in fields {
            if let entry = values[field.name], !entry.isEmpty { submitted[field.name] = entry }
        }
        clearValues()
        onSubmit(submitted)
    }

    private func cancel() {
        clearValues()
        onCancel()
    }
}
