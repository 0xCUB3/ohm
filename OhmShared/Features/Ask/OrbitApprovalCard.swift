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
            self.subtitle = approval.toolName.isEmpty ? nil : approval.toolName
            self.primaryTitle = String(localized: "Use Folder")
            self.folderPath = abbreviatedFolder
            self.canAlwaysAllow = false
            self.canTakeOver = false

        case .workspaceMissing:
            self.prompt = approval.summary
            self.subtitle = abbreviatedFolder ?? (approval.toolName.isEmpty ? nil : approval.toolName)
            self.primaryTitle =
                (!isRemoteHost && usesLocalPicker)
                ? String(localized: "Choose Folder…")
                : String(localized: "Allow")
            self.folderPath = abbreviatedFolder
            self.canAlwaysAllow = false
            self.canTakeOver = false

        case .action:
            self.prompt = approval.summary
            if !approval.site.isEmpty {
                self.subtitle = approval.toolName.isEmpty ? approval.site : "\(approval.toolName) · \(approval.site)"
            } else {
                self.subtitle = approval.toolName.isEmpty ? nil : approval.toolName
            }
            if !approval.fieldDiffs.isEmpty {
                self.primaryTitle = String(localized: "Commit")
            } else if let verb = approval.actionVerb?.trimmingCharacters(in: .whitespacesAndNewlines), !verb.isEmpty {
                self.primaryTitle = verb
            } else {
                self.primaryTitle = String(localized: "Allow")
            }
            self.folderPath = nil
            self.canAlwaysAllow = !isRemoteHost && approval.isUndoable && !approval.site.isEmpty
            self.canTakeOver = thread?.boundTabID != nil
        }
    }
}

/// An extra button an approval card shows alongside Don’t Allow and Allow.
struct OrbitApprovalSecondaryAction: Identifiable {
    let title: String
    let action: () -> Void
    var id: String { title }
}

/// The one approval surface Orbit shows wherever an agent waits on you: the macOS
/// "Needs you" popover, the Agents card row, and inline Ask transcripts across Mac and iOS.
/// - Tier 1 (staged dry-run, `fieldDiffs` non-empty): up to four `field → value` rows (any
///   remaining fields expand inside Details) and **Commit**.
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

    static var cornerRadius: CGFloat { 12 }
    private static var maxVisibleDiffs: Int { 4 }
    #if os(iOS)
        private static var actionSpacing: CGFloat { 8 }
    #else
        private static var actionSpacing: CGFloat { 6 }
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
    var isElevated: Bool = false
    var usesBuiltInSurface: Bool = true
    var accessibilityPrefix: String = "orbit-approval"
    var secondaryActions: [SecondaryAction] = []
    var allowAlways: (() -> Void)? = nil
    var takeOver: (() -> Void)? = nil
    let onPrimary: () -> Void
    let onSkip: () -> Void
    var onDismiss: (() -> Void)? = nil
    @ViewBuilder var accessory: () -> Accessory

    @Environment(\.colorScheme) private var colorScheme
    @State private var showsDetail = false

    private var isDark: Bool { colorScheme == .dark }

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
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        let card = VStack(alignment: .leading, spacing: 8) {
            if threadTag != nil || queuePositionText != nil || onDismiss != nil {
                headerRow
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: prompt ?? approval.summary)
                    .font(.system(size: 12.5, weight: threadTag == nil ? .medium : .regular))
                    .foregroundStyle(Color.primary.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle, !subtitle.isEmpty {
                    Text(verbatim: subtitle)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            if !approval.fieldDiffs.isEmpty {
                diffRows
            }

            if hasExpandableDetails {
                DisclosureGroup(showsDetail ? "Hide Details" : "Details", isExpanded: $showsDetail) {
                    VStack(alignment: .leading, spacing: 6) {
                        if !overflowDiffs.isEmpty {
                            diffList(overflowDiffs)
                        }
                        if let detail = inspectableDetail {
                            ScrollView {
                                Text(verbatim: detail)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 160)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .padding(.top, 4)
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("\(accessibilityPrefix)-details")
            }

            accessory()
                .disabled(isResolving)

            if isResolving {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(verbatim: resolvingMessage)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            } else if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11.5))
                    .foregroundStyle(OhmStatusTone.danger.color)
            }

            actionRow
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)

        Group {
            if usesBuiltInSurface {
                card
                    .background { cardBackground(in: shape) }
                    .clipShape(shape)
                    .overlay {
                        shape.strokeBorder(
                            isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.09), lineWidth: 0.5)
                    }
                    .shadow(
                        color: isElevated ? Color.black.opacity(isDark ? 0.42 : 0.14) : .clear,
                        radius: isElevated ? 20 : 0,
                        y: isElevated ? 8 : 0
                    )
            } else {
                card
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
                OrbitAskStatusMark(state: .needsInput, showsLabel: false)
                Text(verbatim: threadTag)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 4)
            if let queuePositionText, !queuePositionText.isEmpty {
                Text(verbatim: queuePositionText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .medium))
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .accessibilityLabel(String(localized: "Dismiss"))
                .help(String(localized: "Dismiss"))
                .accessibilityIdentifier("\(accessibilityPrefix)-dismiss")
            }
        }
    }

    private var actionRow: some View {
        HStack(spacing: Self.actionSpacing) {
            if approval.isUndoable {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .help("Can be undone")
                    .accessibilityLabel("Can be undone")
            }

            ForEach(secondaryActions) { item in
                Button(item.title, action: item.action)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isResolving)
            }

            Spacer(minLength: 0)

            Button(String(localized: "Don’t Allow"), action: onSkip)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isResolving)
                .accessibilityIdentifier("\(accessibilityPrefix)-skip")

            #if os(iOS)
                if let takeOver {
                    Button(String(localized: "Take Over"), action: takeOver)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isResolving)
                        .accessibilityIdentifier("\(accessibilityPrefix)-take-over")
                }
            #endif

            if showsPrimary {
                primaryControl
            }
        }
        .padding(.top, 1)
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
                                Label("Always Allow on \(approval.site)", systemImage: "checkmark.shield")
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
                .controlSize(.small)
                .fixedSize()
                .disabled(disabled)
                .accessibilityIdentifier("\(accessibilityPrefix)-allow")
            } else {
                Button(action: onPrimary) {
                    Text(verbatim: resolvedPrimaryTitle)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(disabled)
                .accessibilityIdentifier("\(accessibilityPrefix)-allow")
            }
        #else
            Button(action: onPrimary) {
                Text(verbatim: resolvedPrimaryTitle)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(disabled)
            .accessibilityIdentifier("\(accessibilityPrefix)-allow")
        #endif
    }

    private var diffRows: some View {
        diffList(Array(sortedDiffs.prefix(Self.maxVisibleDiffs)))
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .accessibilityElement(children: .combine)
    }

    private func diffList(_ diffs: [DiffRow]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(diffs) { diff in
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(verbatim: diff.field)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)
                    Text(verbatim: "→")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                    Text(verbatim: diff.value)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
    }

    @ViewBuilder
    private func cardBackground(in shape: RoundedRectangle) -> some View {
        if isElevated {
            shape.fill(.regularMaterial)
                .overlay {
                    shape.fill(isDark ? Color(white: 0.14).opacity(0.58) : Color.white.opacity(0.72))
                }
        } else {
            shape.fill(Color.primary.opacity(isDark ? 0.055 : 0.035))
        }
    }
}

extension OrbitApprovalCard where Accessory == EmptyView {
    init(
        approval: BrowserAskApproval, threadTag: String? = nil, queuePositionText: String? = nil, prompt: String? = nil,
        subtitle: String? = nil,
        primaryTitle: String? = nil, showsPrimary: Bool = true, primaryDisabled: Bool = false,
        isResolving: Bool = false, resolvingMessage: String = String(localized: "Sending…"),
        errorMessage: String? = nil, isElevated: Bool = false, usesBuiltInSurface: Bool = true,
        accessibilityPrefix: String = "orbit-approval",
        secondaryActions: [SecondaryAction] = [],
        allowAlways: (() -> Void)? = nil, takeOver: (() -> Void)? = nil,
        onPrimary: @escaping () -> Void, onSkip: @escaping () -> Void,
        onDismiss: (() -> Void)? = nil
    ) {
        self.init(
            approval: approval, threadTag: threadTag, queuePositionText: queuePositionText, prompt: prompt,
            subtitle: subtitle, primaryTitle: primaryTitle,
            showsPrimary: showsPrimary, primaryDisabled: primaryDisabled, isResolving: isResolving,
            resolvingMessage: resolvingMessage, errorMessage: errorMessage, isElevated: isElevated,
            usesBuiltInSurface: usesBuiltInSurface, accessibilityPrefix: accessibilityPrefix,
            secondaryActions: secondaryActions, allowAlways: allowAlways, takeOver: takeOver,
            onPrimary: onPrimary, onSkip: onSkip, onDismiss: onDismiss, accessory: { EmptyView() })
    }
}
