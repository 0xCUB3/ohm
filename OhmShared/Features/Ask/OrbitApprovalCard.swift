import OhmCore
import SwiftUI

/// The one approval view Orbit shows wherever an agent waits on you: above the Mac's message field, in the Agents and
/// "Needs you" popovers, and in Ask and the Agents sheet on iPhone and iPad. Give it the approval's id as its identity.
/// - Tier 1 (staged dry-run, `fieldDiffs` non-empty): up to four `field → value` rows (any
///   remaining fields expand inside Details) and **Confirm**.
/// - Tier 2 (irreversible): the action's own verb (`Send`, `Pay`) or **Allow**.
/// A folder is picked in a panel on the Mac that runs the agent, and typed anywhere else.
/// Click-first native controls only; no window-wide key equivalents can grant an action.
struct OrbitApprovalCard: View {
    // MARK: - Static Variables

    private static let maxVisibleDiffs = 4
    #if os(iOS)
        private static let controlSize = ControlSize.small
    #else
        private static let controlSize = ControlSize.regular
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

    @State private var showsDetail = false
    @State private var showsPathEntry = false
    @State private var typedPath = ""
    @State private var oneTimeCode = ""
    @State private var isSubmittingCode = false
    @State private var codeError: String?

    private var isRemoteHost: Bool { thread.hostDeviceID != nil }
    private var isResolving: Bool { ask.answerDeliveries[approval.id] == .sending || isSubmittingCode }
    private var opensSettings: Bool { approval.app?.opensSettings == true }
    private var isRemoteCodePrompt: Bool {
        isRemoteHost && approval.asksToSignIn && approval.signInNeed == .code
    }
    private var canOpenRemotePage: Bool {
        isRemoteHost && (approval.canTakeover || approval.asksToSignIn) && approval.kind == .action
    }
    private var showsRemotePreview: Bool {
        canOpenRemotePage && !isRemoteCodePrompt && !approval.isPayment
    }
    private var remotePreviewData: Data? {
        ask.takeover.surfaces(for: thread.id).first(where: { $0.previewJPEG != nil })?.previewJPEG
    }
    private var displayedReason: String? {
        guard let raw = approval.reason?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if isRemoteHost, raw.contains("Click the page to open it") {
            return String(localized: "Ask carries on automatically once you’re done.")
        }
        return raw
    }

    private var folder: String? {
        let path = (approval.candidatePath ?? thread.workspacePath)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let path, !path.isEmpty else { return nil }
        return ApprovalTextSanitizer.sanitize(AskSessionStore.abbreviateHome(path))
    }

    private var queuePosition: String? {
        let count = thread.turns.last?.pendingApprovals.count ?? 0
        return count > 1 ? String(localized: "1 of \(count)") : nil
    }

    private var prompt: String {
        guard approval.kind == .workspaceWrite, let folder else { return approval.summary }
        return String(localized: "Allow access to \(folder)?")
    }

    private var subtitle: String? {
        switch approval.kind {
        case .workspaceWrite: return nil
        case .workspaceMissing: return folder
        case .action where approval.app != nil:
            return opensSettings ? String(localized: "Ohm opens the right place and waits for you.") : nil
        case .action:
            let details = [place, approval.isUndoable ? String(localized: "Can be undone") : ""].filter { !$0.isEmpty }
            return details.isEmpty ? nil : details.joined(separator: " • ")
        }
    }

    /// The site or Mac app the action works in. A tool's own name, such as `browser_click`, tells a person nothing.
    private var place: String {
        guard approval.site.isEmpty else { return approval.site }
        return approval.toolName.contains { !$0.isLowercase && $0 != "_" } ? approval.toolName : ""
    }

    private var primaryTitle: String {
        switch approval.kind {
        case .workspaceWrite: return String(localized: "Use Folder")
        case .workspaceMissing:
            return isRemoteHost ? String(localized: "Allow") : String(localized: "Choose Folder…")
        case .action where approval.app != nil:
            return opensSettings ? String(localized: "Continue") : String(localized: "Allow")
        case .action:
            if let verb = approval.actionVerb?.trimmingCharacters(in: .whitespacesAndNewlines), !verb.isEmpty {
                return verb
            }
            return approval.fieldDiffs.isEmpty ? String(localized: "Allow") : String(localized: "Confirm")
        }
    }

    private var canTakeOver: Bool {
        !approval.asksToSignIn && approval.kind == .action && approval.app == nil && thread.boundTabID != nil
    }

    private var needsPath: Bool { showsPathEntry || (isRemoteHost && approval.kind == .workspaceMissing) }
    private var path: String { typedPath.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var detail: String? {
        let detail = approval.detail?.trimmingCharacters(in: .whitespacesAndNewlines)
        return detail?.isEmpty == false ? detail : nil
    }

    // MARK: - Body

    var body: some View {
        let fields = approval.fieldDiffs.keys.sorted()
        let hiddenFields = fields.dropFirst(Self.maxVisibleDiffs)
        VStack(alignment: .leading, spacing: 10) {
            if title != nil || queuePosition != nil { header }

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: prompt)
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle {
                    Text(verbatim: subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if let reason = displayedReason {
                    Text(verbatim: reason)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if showsRemotePreview {
                remotePreviewThumbnail
            }

            if isRemoteCodePrompt {
                remoteCodeEntry
            }

            if !fields.isEmpty {
                diffList(fields.prefix(Self.maxVisibleDiffs))
                    .accessibilityElement(children: .combine)
            }

            if detail != nil || !hiddenFields.isEmpty {
                DisclosureGroup("Details", isExpanded: $showsDetail) {
                    VStack(alignment: .leading, spacing: 6) {
                        if !hiddenFields.isEmpty { diffList(hiddenFields) }
                        if let detail {
                            ScrollView {
                                Text(verbatim: detail)
                                    .font(.subheadline.monospaced())
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .scrollBounceBehavior(.basedOnSize)
                            .frame(maxHeight: 160)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("\(accessibilityPrefix)-details")
            }

            if needsPath {
                TextField("/Users/you/Projects/app", text: $typedPath)
                    .textFieldStyle(.roundedBorder)
                    #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    #endif
                    .onSubmit { if path.hasPrefix("/") { answer(true, path) } }
                    .disabled(isResolving)
            }

            if isResolving {
                HStack(spacing: 6) {
                    OrbitQuietProgressRing(size: 12)
                    Text(isRemoteHost ? "Waiting for Mac…" : "Sending…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else if let codeError {
                Label(codeError, systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(OhmStatusTone.danger.color)
            } else if ask.answerDeliveries[approval.id] == .failed {
                Label("Could not deliver decision. Try again.", systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(OhmStatusTone.danger.color)
            }

            actionRow
        }
        .padding(hasSurface ? 12 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if hasSurface {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.fill.quaternary)
            }
        }
        .task(id: showsRemotePreview ? approval.id : nil) {
            guard showsRemotePreview,
                let hostID = thread.hostDeviceID,
                let sessionID = thread.remoteSessionID,
                remotePreviewData == nil
            else { return }
            await ask.takeover.refreshSurfaces(
                for: thread.id, remoteSessionID: sessionID, hostDeviceID: hostID, includePreviews: true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(accessibilityPrefix)
    }

    // MARK: - Subviews

    private var header: some View {
        HStack(spacing: 6) {
            if let title {
                Text(verbatim: title)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 4)
            if let queuePosition {
                Text(verbatim: queuePosition)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var actionRow: some View {
        HStack(spacing: 8) {
            if approval.kind == .workspaceWrite, !showsPathEntry {
                Button("Other…", action: chooseOtherFolder)
            }
            if approval.app != nil, approval.alwaysTitle != nil {
                Button("Never") { if canAnswer() { ask.neverAllow(approval.id) } }
            }

            Spacer(minLength: 0)

            Button(approval.asksToSignIn ? "Not Now" : "Don’t Allow") { answer(false) }
                .accessibilityIdentifier("\(accessibilityPrefix)-skip")

            if canOpenRemotePage {
                Button("Open Page", systemImage: "macwindow", action: openRemotePage)
                    .accessibilityIdentifier("\(accessibilityPrefix)-open-page")
            } else if !isRemoteHost, approval.asksToSignIn, let tabID = approval.tabID, let onOpenLocalTab {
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
                primaryButton
                    .buttonStyle(.borderedProminent)
                    .disabled(needsPath && !path.hasPrefix("/"))
                    .accessibilityIdentifier("\(accessibilityPrefix)-allow")
            }
        }
        .buttonStyle(.bordered)
        .controlSize(Self.controlSize)
        .disabled(isResolving)
    }

    @ViewBuilder
    private var remotePreviewThumbnail: some View {
        if let data = remotePreviewData, let cgImage = AskTakeoverDecoder.decodeJPEG(data) {
            Button(action: openRemotePage) {
                Image(decorative: cgImage, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(maxWidth: .infinity, maxHeight: 150)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(.separator, lineWidth: 0.5)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open Live Page preview")
        }
    }

    private var remoteCodeEntry: some View {
        HStack(spacing: 8) {
            TextField("Verification code", text: $oneTimeCode)
                .textFieldStyle(.roundedBorder)
                .textContentType(.oneTimeCode)
                #if os(iOS)
                    .keyboardType(.asciiCapable)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                #endif
                .onSubmit { submitCode() }
                .disabled(isResolving)
                .accessibilityIdentifier("\(accessibilityPrefix)-otp-field")

            Button("Continue", action: submitCode)
                .buttonStyle(.borderedProminent)
                .controlSize(Self.controlSize)
                .disabled(isResolving || oneTimeCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("\(accessibilityPrefix)-otp-submit")
        }
    }

    @ViewBuilder
    private var primaryButton: some View {
        #if os(macOS)
            if approval.alwaysTitle != nil || canTakeOver {
                Menu(primaryTitle) {
                    Group {
                        alwaysButton
                        if canTakeOver { Button("Take Over", systemImage: "hand.raised", action: takeOver) }
                    }
                    .labelStyle(.titleAndIcon)
                } primaryAction: {
                    allow()
                }
                .menuStyle(.button)
                .fixedSize()
            } else {
                Button(primaryTitle, action: allow)
            }
        #else
            if approval.alwaysTitle != nil {
                Menu(primaryTitle) {
                    Group {
                        Button("Allow Once", systemImage: "checkmark", action: allow)
                        alwaysButton
                    }
                    .labelStyle(.titleAndIcon)
                }
                .menuStyle(.button)
                .fixedSize()
            } else {
                Button(primaryTitle, action: allow)
            }
        #endif
    }

    @ViewBuilder
    private var alwaysButton: some View {
        if let title = approval.alwaysTitle {
            Button(title, systemImage: "checkmark.shield") { if canAnswer() { ask.allowAlways(approval.id) } }
        }
    }

    private func diffList(_ fields: ArraySlice<String>) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 3) {
            ForEach(fields, id: \.self) { field in
                GridRow {
                    Text(verbatim: field)
                        .foregroundStyle(.secondary)
                    Text(verbatim: approval.fieldDiffs[field] ?? "")
                        .foregroundStyle(.primary)
                        .truncationMode(.middle)
                }
                .lineLimit(1)
            }
        }
        .font(.subheadline)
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

    private func takeOver() {
        if canAnswer() { ask.takeOver(thread.id) }
    }

    private func openRemotePage() {
        guard canAnswer() else { return }
        ask.openRemoteTakeover(for: approval, in: thread)
    }

    private func submitCode() {
        guard canAnswer(),
            let hostID = thread.hostDeviceID,
            let sessionID = thread.remoteSessionID
        else { return }
        let code = oneTimeCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return }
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

    // MARK: - Static Variables

    #if os(iOS)
        private static let controlSize = ControlSize.small
    #else
        private static let controlSize = ControlSize.regular
    #endif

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
        var parts: [String] = []
        for value in [threadTitle, providerName, workspaceName, deliveryDescription] {
            if let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                parts.append(trimmed)
            }
        }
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
        fields.allSatisfy { field in
            field.isOptional || !value(for: field.name).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Label(label, systemImage: "lock.shield")
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: reason)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let attributionSummary {
                    Text(verbatim: attributionSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .accessibilityIdentifier("\(accessibilityPrefix)-attribution")
                }
            }

            if let url {
                Button("Open Sign-In Page", systemImage: "arrow.up.right.square") {
                    openURL(url)
                }
                #if os(macOS)
                    .buttonStyle(.link)
                #else
                    .buttonStyle(.borderless)
                #endif
                .controlSize(Self.controlSize)
                .accessibilityIdentifier("\(accessibilityPrefix)-open-signin")
            }

            VStack(alignment: .leading, spacing: 8) {
                ForEach(fields) { field in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: field.label)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        inputField(for: field)
                    }
                }
            }

            Text("Goes straight to the tool. Never saved in the chat.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Cancel", action: cancel)
                    .accessibilityIdentifier("\(accessibilityPrefix)-cancel")
                Button("Send Privately", action: submit)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSubmit)
                    .accessibilityIdentifier("\(accessibilityPrefix)-submit")
            }
            .buttonStyle(.bordered)
            .controlSize(Self.controlSize)
        }
        .padding(hasSurface ? 12 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if hasSurface {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.fill.quaternary)
            }
        }
        .onDisappear { clearValues() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(accessibilityPrefix)
    }

    // MARK: - Subviews

    @ViewBuilder
    private func inputField(for field: Field) -> some View {
        let prompt = field.placeholder ?? ""
        let binding = Binding(get: { values[field.name] ?? "" }, set: { values[field.name] = $0 })
        Group {
            if field.secret {
                SecureField(prompt, text: binding)
            } else {
                TextField(prompt, text: binding)
            }
        }
        .textFieldStyle(.roundedBorder)
        .autocorrectionDisabled()
        #if os(iOS)
            .textInputAutocapitalization(.never)
        #endif
        .accessibilityLabel(field.label)
        .accessibilityIdentifier("\(accessibilityPrefix)-field-\(field.name)")
    }

    // MARK: - Actions

    private func value(for name: String) -> String {
        values[name] ?? ""
    }

    private func clearValues() {
        for key in Array(values.keys) { values[key] = "" }
        values.removeAll()
    }

    private func submit() {
        guard canSubmit else { return }
        var submitted: [String: String] = [:]
        for field in fields {
            let entry = value(for: field.name)
            if !entry.isEmpty { submitted[field.name] = entry }
        }
        clearValues()
        onSubmit(submitted)
    }

    private func cancel() {
        clearValues()
        onCancel()
    }
}
