import SwiftUI

/// Flyout picker for an Agents model's reasoning effort, beside the model's own.
struct OrbitAskEffortPicker: View {
    // MARK: - Variables

    let efforts: [BrowserAskEffort]
    let selectedEffortID: String?
    let onSelect: (BrowserAskEffort) -> Void
    var onDismiss: (() -> Void)?

    // MARK: - Body

    var body: some View {
        OrbitFlyoutPicker(
            heading: Text("Effort"),
            choices: efforts.map { .init(value: $0, title: $0.title, symbol: $0.gauge(in: efforts)) },
            selection: efforts.first { $0.id == selectedEffortID }, onSelect: onSelect, onDismiss: onDismiss)
    }
}

extension BrowserAskEffort {
    /// The gauge for this level by its place among `efforts`, so any number of levels fills the dial evenly.
    func gauge(in efforts: [BrowserAskEffort]) -> String {
        let place = id == "off" ? 0 : efforts.firstIndex(of: self) ?? 0
        let filled = 100 * place / max(efforts.count - 1, 1)
        let percent = [0, 33, 50, 67, 100].min { abs($0 - filled) < abs($1 - filled) } ?? 0
        return "gauge.with.dots.needle.\(percent)percent"
    }
}

/// One value picked from a short list, over the control that shows it. The arrows move, Return picks, Escape closes,
/// and on the Mac ⌘1 to ⌘9 pick a row outright.
struct OrbitFlyoutPicker<Value: Hashable>: View {
    // MARK: - Types

    struct Choice: Identifiable {
        let value: Value
        let title: String
        let symbol: String

        var id: Value { value }
    }

    // MARK: - Static Variables

    #if os(macOS)
        private static var minWidth: CGFloat { 184 }
        private static var symbolWidth: CGFloat { 18 }
    #else
        private static var minWidth: CGFloat { 220 }
        private static var symbolWidth: CGFloat { 24 }
    #endif

    // MARK: - Variables

    let heading: Text
    let choices: [Choice]
    let selection: Value?
    let onSelect: (Value) -> Void
    /// Goes back to what applies without a value of its own, where there is one to give up.
    var onReset: (() -> Void)?
    /// Closes only this flyout when presented inside another sheet.
    var onDismiss: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    /// The row the arrows or pointer reached, the one after the choices being Reset to Default.
    @State private var reached: Int?
    @FocusState private var isFocused: Bool

    private var rowCount: Int { choices.count + (onReset == nil ? 0 : 1) }
    private var highlighted: Int { reached ?? choices.firstIndex { $0.value == selection } ?? 0 }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                // Cut short rather than widening the rows, as a folder's name can be any length.
                .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .accessibilityAddTraits(.isHeader)
            #if os(macOS)
                rows
            #else
                // A tall message field can leave less room over it than the rows need, so they scroll under the heading.
                ScrollViewReader { proxy in
                    ScrollView { VStack(alignment: .leading, spacing: 0) { rows } }
                        .scrollBounceBehavior(.basedOnSize)
                        .onChange(of: highlighted, initial: true) { _, index in proxy.scrollTo(index) }
                }
            #endif
        }
        .padding(OrbitFlyout.inset)
        .frame(minWidth: Self.minWidth)
        #if os(macOS)
            .fixedSize()
        #else
            .fixedSize(horizontal: true, vertical: false)
        #endif
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        #if os(macOS)
            // On iPhone and iPad this would take the keyboard from the message field.
            .onAppear { isFocused = true }
        #endif
        .onKeyPress(.downArrow) { move(1) }
        .onKeyPress(.upArrow) { move(-1) }
        .onKeyPress(.return) {
            pick(highlighted)
            return .handled
        }
        .onKeyPress(.escape) {
            close()
            return .handled
        }
    }

    @ViewBuilder
    private var rows: some View {
        ForEach(Array(choices.enumerated()), id: \.offset) { index, choice in
            let isSelected = choice.value == selection
            OrbitFlyoutRow(isSelected: isSelected, isHighlighted: index == highlighted) {
                pick(index)
            } leading: {
                label(choice.title, symbol: choice.symbol)
            } trailing: {
                OrbitFlyoutShortcutLabel(index: index)
                if !isSelected { OrbitFlyoutCheckmarkSpace() }
            }
            .keyboardShortcut(OrbitFlyoutShortcutLabel.shortcut(at: index))
            .onHover { if $0 { reached = index } }
        }
        if onReset != nil {
            Divider().padding(.horizontal, 10).padding(.vertical, 4)
            OrbitFlyoutRow(isSelected: false, isHighlighted: choices.count == highlighted, isAction: true) {
                pick(choices.count)
            } leading: {
                label(String(localized: "Reset to Default"), symbol: "arrow.uturn.backward")
            } trailing: {
                EmptyView()
            }
            .id(choices.count)
            .onHover { if $0 { reached = choices.count } }
        }
    }

    private func label(_ title: String, symbol: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol).frame(width: Self.symbolWidth).accessibilityHidden(true)
            Text(verbatim: title).lineLimit(1)
        }
    }

    // MARK: - Actions

    private func move(_ step: Int) -> KeyPress.Result {
        guard rowCount > 0 else { return .ignored }
        reached = (highlighted + step + rowCount) % rowCount
        return .handled
    }

    private func pick(_ index: Int) {
        if choices.indices.contains(index) { onSelect(choices[index].value) } else { onReset?() }
        close()
    }

    private func close() {
        if let onDismiss { onDismiss() } else { dismiss() }
    }
}

/// The ⌘ number that picks a flyout's row on the Mac, for the first nine.
struct OrbitFlyoutShortcutLabel: View {
    // MARK: - Variables

    let index: Int

    // MARK: - Body

    var body: some View {
        #if os(macOS)
            if index < 9 {
                Text(verbatim: "⌘\(index + 1)").font(.caption).foregroundStyle(Color.primary.opacity(0.66))
            }
        #endif
    }

    // MARK: - Actions

    static func shortcut(at index: Int) -> KeyboardShortcut? {
        index < 9 ? KeyboardShortcut(KeyEquivalent(Character("\(index + 1)"))) : nil
    }
}

/// The room a flyout row's checkmark takes, kept where there is none so that what comes before it lines up.
struct OrbitFlyoutCheckmarkSpace: View {
    // MARK: - Body

    var body: some View {
        Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).hidden()
    }
}
