import Foundation
import OhmCore
import SwiftUI

/// Single source of truth for approval prompts, subtitles, primary button titles,
/// and available secondary actions across Ask transcripts, agent popovers, and iOS.
struct OrbitApprovalPresentation: Equatable, Sendable {
    // MARK: - Variables

    let prompt: String
    let subtitle: String?
    let primaryTitle: String
    let folderPath: String?
    let canAlwaysAllow: Bool
    let canTakeOver: Bool

    // MARK: - Initializers

    init(
        approval: BrowserAskApproval,
        thread: BrowserAskThread? = nil,
        isRemoteHost: Bool = false,
        usesLocalPicker: Bool = true
    ) {
        let rawFolder = approval.candidatePath ?? thread?.workspacePath
        let cleanFolder = rawFolder?.trimmingCharacters(in: .whitespacesAndNewlines)
        let abbreviatedFolder = cleanFolder.flatMap {
            $0.isEmpty ? nil : ApprovalTextSanitizer.sanitize(AskSessionStore.abbreviateHome($0))
        }

        switch approval.kind {
        case .workspaceWrite:
            self.prompt =
                abbreviatedFolder.map { String(localized: "Allow access to \($0)?") }
                ?? approval.summary
            self.subtitle = nil
            self.primaryTitle = String(localized: "Use Folder")
            self.folderPath = abbreviatedFolder
            self.canAlwaysAllow = false
            self.canTakeOver = false

        case .workspaceMissing:
            self.prompt = approval.summary
            self.subtitle = abbreviatedFolder
            self.primaryTitle =
                (!isRemoteHost && usesLocalPicker)
                ? String(localized: "Choose Folder…")
                : String(localized: "Allow")
            self.folderPath = abbreviatedFolder
            self.canAlwaysAllow = false
            self.canTakeOver = false

        case .action where approval.app != nil:
            let opensSettings = approval.app?.opensSettings == true
            self.prompt = approval.summary
            self.subtitle = opensSettings ? String(localized: "Ohm opens the right place and waits for you.") : nil
            self.primaryTitle = opensSettings ? String(localized: "Continue") : String(localized: "Allow")
            self.folderPath = nil
            self.canAlwaysAllow = !isRemoteHost && !opensSettings
            self.canTakeOver = false

        case .action:
            self.prompt = approval.summary
            let details = [
                Self.place(of: approval),
                approval.isUndoable ? String(localized: "Can be undone") : "",
            ].filter { !$0.isEmpty }
            self.subtitle = details.isEmpty ? nil : details.joined(separator: " • ")
            if let verb = approval.actionVerb?.trimmingCharacters(in: .whitespacesAndNewlines), !verb.isEmpty {
                self.primaryTitle = verb
            } else {
                self.primaryTitle =
                    approval.fieldDiffs.isEmpty ? String(localized: "Allow") : String(localized: "Confirm")
            }
            self.folderPath = nil
            self.canAlwaysAllow = !isRemoteHost && approval.isUndoable && !approval.site.isEmpty
            self.canTakeOver = thread?.boundTabID != nil
        }
    }

    /// The site or Mac app the action works in. A tool's own name, such as `browser_click`, tells a person nothing.
    private static func place(of approval: BrowserAskApproval) -> String {
        guard approval.site.isEmpty else { return approval.site }
        return approval.toolName.contains { !$0.isLowercase && $0 != "_" } ? approval.toolName : ""
    }
}

/// An extra button an approval card shows alongside Don’t Allow and Allow.
struct OrbitApprovalSecondaryAction: Identifiable {
    let title: String
    let action: () -> Void
    var id: String { title }
}

/// The one approval view Orbit shows wherever an agent waits on you: the macOS
/// "Needs you" popover, the Agents card row, and inline Ask transcripts across Mac and iOS.
/// - Tier 1 (staged dry-run, `fieldDiffs` non-empty): up to four `field → value` rows (any
///   remaining fields expand inside Details) and **Confirm**.
/// - Tier 2 (irreversible): the action's own verb (`Send`, `Pay`) or **Allow**.
/// Click-first native controls only; no window-wide key equivalents can grant an action.
struct OrbitApprovalCard<Accessory: View>: View {
    // MARK: - Types

    typealias SecondaryAction = OrbitApprovalSecondaryAction

    private struct DiffRow: Identifiable {
        let field: String
        let value: String
        var id: String { field }
    }

    // MARK: - Static Variables

    private static var maxVisibleDiffs: Int { 4 }
    #if os(iOS)
        private static var controlSize: ControlSize { .small }
    #else
        private static var controlSize: ControlSize { .regular }
    #endif

    // MARK: - Variables

    let approval: BrowserAskApproval
    var threadTag: String? = nil
    var queuePositionText: String? = nil
    var prompt: String? = nil
    var subtitle: String? = nil
    var primaryTitle: String? = nil
    var showsPrimary: Bool = true
    var primaryDisabled: Bool = false
    var isResolving: Bool = false
    var resolvingMessage: String = String(localized: "Sending…")
    var errorMessage: String? = nil
    var usesBuiltInSurface: Bool = true
    var accessibilityPrefix: String = "orbit-approval"
    var secondaryActions: [SecondaryAction] = []
    var allowAlways: (() -> Void)? = nil
    var takeOver: (() -> Void)? = nil
    let onPrimary: () -> Void
    let onSkip: () -> Void
    @ViewBuilder var accessory: () -> Accessory

    @State private var showsDetail = false

    private var inspectableDetail: String? {
        guard let raw = approval.detail?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return raw
    }

    private var sortedDiffs: [DiffRow] {
        approval.fieldDiffs.keys.sorted().map { DiffRow(field: $0, value: approval.fieldDiffs[$0] ?? "") }
    }

    private var overflowDiffs: [DiffRow] {
        Array(sortedDiffs.dropFirst(Self.maxVisibleDiffs))
    }

    private var hasExpandableDetails: Bool {
        inspectableDetail != nil || !overflowDiffs.isEmpty
    }

    private var resolvedPrimaryTitle: String {
        if let primaryTitle { return primaryTitle }
        return OrbitApprovalPresentation(approval: approval).primaryTitle
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if threadTag != nil || queuePositionText?.isEmpty == false {
                headerRow
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: prompt ?? approval.summary)
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle, !subtitle.isEmpty {
                    Text(verbatim: subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if let reason = approval.reason, !reason.isEmpty {
                    Text(verbatim: reason)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !approval.fieldDiffs.isEmpty {
                diffList(Array(sortedDiffs.prefix(Self.maxVisibleDiffs)))
                    .accessibilityElement(children: .combine)
            }

            if hasExpandableDetails {
                DisclosureGroup("Details", isExpanded: $showsDetail) {
                    VStack(alignment: .leading, spacing: 6) {
                        if !overflowDiffs.isEmpty {
                            diffList(overflowDiffs)
                        }
                        if let detail = inspectableDetail {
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

            accessory()
                .disabled(isResolving)

            if isResolving {
                HStack(spacing: 6) {
                    OrbitQuietProgressRing(size: 12)
                    Text(verbatim: resolvingMessage)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(OhmStatusTone.danger.color)
            }

            actionRow
        }
        .padding(usesBuiltInSurface ? 12 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if usesBuiltInSurface {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.fill.quaternary)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(accessibilityPrefix)
        .onChange(of: approval.id) { _, _ in showsDetail = false }
    }

    // MARK: - Subviews

    private var headerRow: some View {
        HStack(spacing: 6) {
            if let threadTag {
                Text(verbatim: threadTag)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 4)
            if let queuePositionText, !queuePositionText.isEmpty {
                Text(verbatim: queuePositionText)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var actionRow: some View {
        HStack(spacing: 8) {
            ForEach(secondaryActions) { item in
                Button(item.title, action: item.action)
                    .buttonStyle(.bordered)
                    .disabled(isResolving)
            }

            Spacer(minLength: 0)

            Button(
                approval.asksToSignIn ? String(localized: "Not Now") : String(localized: "Don’t Allow"), action: onSkip
            )
            .buttonStyle(.bordered)
            .disabled(isResolving)
            .accessibilityIdentifier("\(accessibilityPrefix)-skip")

            #if os(iOS)
                if let takeOver {
                    Button(String(localized: "Take Over"), action: takeOver)
                        .buttonStyle(.bordered)
                        .disabled(isResolving)
                        .accessibilityIdentifier("\(accessibilityPrefix)-take-over")
                }
            #endif

            if showsPrimary {
                primaryControl
            }
        }
        .controlSize(Self.controlSize)
    }

    @ViewBuilder
    private var primaryControl: some View {
        let disabled = primaryDisabled || isResolving
        #if os(macOS)
            if allowAlways != nil || takeOver != nil {
                Menu {
                    Group {
                        if let allowAlways {
                            Button(action: allowAlways) {
                                if let app = approval.app {
                                    Label("Always Allow \(app.name)", systemImage: "checkmark.shield")
                                } else {
                                    Label("Always Allow on \(approval.site)", systemImage: "checkmark.shield")
                                }
                            }
                        }
                        if let takeOver {
                            Button(action: takeOver) {
                                Label("Take Over", systemImage: "hand.raised")
                            }
                        }
                    }
                    .labelStyle(.titleAndIcon)
                } label: {
                    Text(verbatim: resolvedPrimaryTitle)
                } primaryAction: {
                    onPrimary()
                }
                .menuStyle(.button)
                .buttonStyle(.borderedProminent)
                .fixedSize()
                .disabled(disabled)
                .accessibilityIdentifier("\(accessibilityPrefix)-allow")
            } else {
                Button(action: onPrimary) {
                    Text(verbatim: resolvedPrimaryTitle)
                }
                .buttonStyle(.borderedProminent)
                .disabled(disabled)
                .accessibilityIdentifier("\(accessibilityPrefix)-allow")
            }
        #else
            Button(action: onPrimary) {
                Text(verbatim: resolvedPrimaryTitle)
            }
            .buttonStyle(.borderedProminent)
            .disabled(disabled)
            .accessibilityIdentifier("\(accessibilityPrefix)-allow")
        #endif
    }

    private func diffList(_ diffs: [DiffRow]) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 3) {
            ForEach(diffs) { diff in
                GridRow {
                    Text(verbatim: diff.field)
                        .foregroundStyle(.secondary)
                    Text(verbatim: diff.value)
                        .foregroundStyle(.primary)
                        .truncationMode(.middle)
                }
                .lineLimit(1)
            }
        }
        .font(.subheadline)
    }
}

extension OrbitApprovalCard where Accessory == EmptyView {
    init(
        approval: BrowserAskApproval, threadTag: String? = nil, queuePositionText: String? = nil, prompt: String? = nil,
        subtitle: String? = nil,
        primaryTitle: String? = nil, showsPrimary: Bool = true, primaryDisabled: Bool = false,
        isResolving: Bool = false, resolvingMessage: String = String(localized: "Sending…"),
        errorMessage: String? = nil, usesBuiltInSurface: Bool = true,
        accessibilityPrefix: String = "orbit-approval",
        secondaryActions: [SecondaryAction] = [],
        allowAlways: (() -> Void)? = nil, takeOver: (() -> Void)? = nil,
        onPrimary: @escaping () -> Void, onSkip: @escaping () -> Void
    ) {
        self.init(
            approval: approval, threadTag: threadTag, queuePositionText: queuePositionText, prompt: prompt,
            subtitle: subtitle, primaryTitle: primaryTitle,
            showsPrimary: showsPrimary, primaryDisabled: primaryDisabled, isResolving: isResolving,
            resolvingMessage: resolvingMessage, errorMessage: errorMessage,
            usesBuiltInSurface: usesBuiltInSurface, accessibilityPrefix: accessibilityPrefix,
            secondaryActions: secondaryActions, allowAlways: allowAlways, takeOver: takeOver,
            onPrimary: onPrimary, onSkip: onSkip, accessory: { EmptyView() })
    }
}
