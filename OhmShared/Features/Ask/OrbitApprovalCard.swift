import Foundation
import SwiftUI

/// An extra button an approval card shows between its primary action and Skip.
struct OrbitApprovalSecondaryAction: Identifiable {
    let title: String
    let action: () -> Void
    var id: String { title }
}

/// The one approval surface Orbit shows wherever an agent waits on you: the macOS
/// "Needs you" popover, the Agents card row, and inline Ask transcripts across Mac and iOS.
/// - Tier 1 (staged dry-run, `fieldDiffs` non-empty): up to four `field → value` rows and **Commit**.
/// - Tier 2 (irreversible): the action's own verb (`Send`, `Pay`) or **Allow**.
/// Click-first buttons only; no window-wide key equivalents can grant an action.
struct OrbitApprovalCard<Accessory: View>: View {
    // MARK: - Types

    typealias SecondaryAction = OrbitApprovalSecondaryAction

    private struct DiffRow: Identifiable {
        let field: String
        let value: String
        var id: String { field }
    }

    private struct DismissButtonStyle: ButtonStyle {
        let isHovered: Bool
        let isDark: Bool

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .foregroundStyle(isHovered || configuration.isPressed ? Color.primary : Color.secondary)
                .background {
                    Circle()
                        .fill(
                            Color.primary.opacity(
                                configuration.isPressed
                                    ? (isDark ? 0.16 : 0.12)
                                    : (isHovered ? (isDark ? 0.10 : 0.07) : 0)
                            )
                        )
                }
                .scaleEffect(configuration.isPressed ? 0.92 : 1)
                .animation(.easeOut(duration: 0.12), value: isHovered)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
        }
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
    let onPrimary: () -> Void
    let onSkip: () -> Void
    var onDismiss: (() -> Void)? = nil
    @ViewBuilder var accessory: () -> Accessory

    @Environment(\.colorScheme) private var colorScheme
    @State private var isDismissHovered = false
    @State private var showsDetail = false

    private var isDark: Bool { colorScheme == .dark }

    private var inspectableDetail: String? {
        guard let raw = approval.detail?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return raw
    }

    private var resolvedPrimaryTitle: String {
        if let primaryTitle { return primaryTitle }
        if !approval.fieldDiffs.isEmpty { return String(localized: "Commit") }
        if let verb = approval.actionVerb?.trimmingCharacters(in: .whitespacesAndNewlines), !verb.isEmpty {
            return verb
        }
        return String(localized: "Allow")
    }

    private var sortedDiffs: [DiffRow] {
        approval.fieldDiffs.keys.sorted().map { DiffRow(field: $0, value: approval.fieldDiffs[$0] ?? "") }
    }

    private var buttonHitShape: some Shape {
        #if os(iOS)
            Rectangle().inset(by: -9)
        #else
            RoundedRectangle(cornerRadius: 6, style: .continuous)
        #endif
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

            if showsDetail, let detail = inspectableDetail {
                ScrollView {
                    Text(verbatim: detail)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 160)
                .padding(8)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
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
                        .frame(width: 20, height: 20)
                        .contentShape(buttonHitShape)
                }
                .buttonStyle(DismissButtonStyle(isHovered: isDismissHovered, isDark: isDark))
                .onHover { isDismissHovered = $0 }
                .accessibilityLabel(String(localized: "Dismiss"))
                .help(String(localized: "Dismiss"))
                .accessibilityIdentifier("\(accessibilityPrefix)-dismiss")
            }
        }
    }

    private var actionRow: some View {
        HStack(spacing: Self.actionSpacing) {
            if showsPrimary {
                let disabled = primaryDisabled || isResolving
                Button(action: onPrimary) {
                    Text(verbatim: resolvedPrimaryTitle)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 4.5)
                        #if os(iOS)
                            .frame(minHeight: 26)
                        #endif
                        .background(
                            Color.accentColor,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                        .contentShape(buttonHitShape)
                }
                .buttonStyle(.plain)
                .disabled(disabled)
                .opacity(disabled ? 0.45 : 1)
                .accessibilityIdentifier("\(accessibilityPrefix)-allow")
            }

            if inspectableDetail != nil {
                secondaryButton(showsDetail ? String(localized: "Hide") : String(localized: "Details")) {
                    showsDetail.toggle()
                }
                .accessibilityIdentifier("\(accessibilityPrefix)-details")
            }

            ForEach(secondaryActions) { item in
                secondaryButton(item.title, action: item.action)
            }

            secondaryButton(String(localized: "Skip"), action: onSkip)
                .accessibilityIdentifier("\(accessibilityPrefix)-skip")

            Spacer(minLength: 0)

            if approval.isUndoable {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .help("Can be undone")
                    .accessibilityLabel("Can be undone")
            }
        }
        .padding(.top, 1)
    }

    private var diffRows: some View {
        let diffs = sortedDiffs
        return VStack(alignment: .leading, spacing: 3) {
            ForEach(diffs.prefix(Self.maxVisibleDiffs)) { diff in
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
            if diffs.count > Self.maxVisibleDiffs {
                Text("+\(diffs.count - Self.maxVisibleDiffs) more")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .accessibilityElement(children: .combine)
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

    private func secondaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4.5)
                #if os(iOS)
                    .frame(minHeight: 26)
                #endif
                .background(
                    Color.primary.opacity(0.07),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .contentShape(buttonHitShape)
        }
        .buttonStyle(.plain)
        .disabled(isResolving)
        .opacity(isResolving ? 0.5 : 1)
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
        secondaryActions: [SecondaryAction] = [], onPrimary: @escaping () -> Void, onSkip: @escaping () -> Void,
        onDismiss: (() -> Void)? = nil
    ) {
        self.init(
            approval: approval, threadTag: threadTag, queuePositionText: queuePositionText, prompt: prompt,
            subtitle: subtitle, primaryTitle: primaryTitle,
            showsPrimary: showsPrimary, primaryDisabled: primaryDisabled, isResolving: isResolving,
            resolvingMessage: resolvingMessage, errorMessage: errorMessage, isElevated: isElevated,
            usesBuiltInSurface: usesBuiltInSurface, accessibilityPrefix: accessibilityPrefix,
            secondaryActions: secondaryActions, onPrimary: onPrimary,
            onSkip: onSkip, onDismiss: onDismiss, accessory: { EmptyView() })
    }
}
