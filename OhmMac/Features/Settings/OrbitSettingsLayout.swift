import SwiftUI

/// Shared measurements for Mac Settings panes (aligned with Safari's Settings).
enum OrbitSettingsMetrics {
    // MARK: - Static Variables

    static let paneWidth: CGFloat = 836
    static let margin: CGFloat = 20
    static let popUpWidth: CGFloat = 299
    static let fieldWidth: CGFloat = 260
    static let groupSpacing: CGFloat = 14
    static let captionWidth: CGFloat = 356
    static let checkboxIndent: CGFloat = 18
    static let listWidth: CGFloat = 205
    static let listSpacing: CGFloat = 10
    static let listHeight: CGFloat = 443
    static let borderRadius: CGFloat = 6
    static let labelWidth: CGFloat = 190
}

// MARK: - Form

extension EnvironmentValues {
    @Entry fileprivate var orbitSettingsLabelWidth: CGFloat? = nil
}

struct OrbitSettingsForm<Content: View>: View {
    var margin = OrbitSettingsMetrics.margin
    var labelWidth: CGFloat? = nil
    @ViewBuilder let content: Content
    var body: some View {
        Form { content }
            .formStyle(.columns)
            .fixedSize()
            .environment(\.orbitSettingsLabelWidth, labelWidth)
            .padding(margin)
            .frame(maxWidth: .infinity, alignment: labelWidth == nil ? .center : .leading)
    }
}

struct OrbitSettingsRow<Content: View>: View {
    // MARK: - Variables

    let title: String
    @ViewBuilder let content: Content
    @Environment(\.orbitSettingsLabelWidth) private var labelWidth

    // MARK: - Initializers

    init(_ title: LocalizedStringResource, @ViewBuilder content: () -> Content) {
        self.title = String(localized: title)
        self.content = content()
    }
    var body: some View {
        LabeledContent {
            content
        } label: {
            if let labelWidth {
                Text("\(title):").frame(width: labelWidth, alignment: .trailing)
            } else {
                Text("\(title):")
            }
        }
    }
}

struct OrbitSettingsPopUp<Value: Hashable, Options: View>: View {
    // MARK: - Variables

    let title: LocalizedStringResource
    let width: CGFloat
    @Binding var selection: Value
    @ViewBuilder let options: Options

    // MARK: - Initializers

    init(
        _ title: LocalizedStringResource, selection: Binding<Value>,
        width: CGFloat = OrbitSettingsMetrics.popUpWidth, @ViewBuilder options: () -> Options
    ) {
        (self.title, self.width, _selection, self.options) = (title, width, selection, options())
    }
    var body: some View {
        OrbitSettingsRow(title) {
            Picker(selection: $selection) {
                options
            } label: {
                Text(title)
            }
            .labelsHidden().orbitSettingsPopUpWidth(width)
        }
    }
}

struct OrbitSettingsSpacePopUp: View {
    let spaces: [SpaceModel]
    @Binding var selection: UUID?
    var body: some View {
        if spaces.count > 1 {
            OrbitSettingsPopUp("Space", selection: $selection) {
                ForEach(spaces) { Text(verbatim: $0.settings.name).tag(Optional($0.id)) }
            }
        }
    }
}

struct OrbitSettingsCaption: View {
    // MARK: - Types

    private struct Wrapping: Layout {
        let width: CGFloat
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            subviews.first?.sizeThatFits(.init(width: min(width, proposal.width ?? width), height: nil)) ?? .zero
        }
        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, proposal: .init(bounds.size))
        }
    }

    // MARK: - Variables

    let text: Text
    let underCheckbox: Bool
    let isError: Bool

    // MARK: - Initializers

    init(_ text: Text, underCheckbox: Bool = false, isError: Bool = false) {
        (self.text, self.underCheckbox, self.isError) = (text, underCheckbox, isError)
    }
    init?(failure: String?) {
        guard let failure else { return nil }
        self.init(Text(verbatim: failure), isError: true)
    }
    var body: some View {
        Wrapping(width: OrbitSettingsMetrics.captionWidth) { text }
            .font(.subheadline)
            .foregroundStyle(isError ? AnyShapeStyle(OhmStatusTone.danger.color) : AnyShapeStyle(.secondary))
            .padding(.leading, underCheckbox ? OrbitSettingsMetrics.checkboxIndent : 0)
    }
}

extension View {
    /// Forces a fixed pop-up width on macOS 26+, which otherwise sizes to the title.
    @ViewBuilder
    func orbitSettingsPopUpWidth(_ width: CGFloat) -> some View {
        if #available(macOS 26, *) {
            buttonSizing(.flexible).frame(width: width).padding(.vertical, 0.5)
        } else {
            frame(width: width)
        }
    }
    func orbitSettingsGroup() -> some View { padding(.top, OrbitSettingsMetrics.groupSpacing) }
    func orbitSettingsBorder() -> some View {
        let shape = RoundedRectangle(cornerRadius: OrbitSettingsMetrics.borderRadius, style: .continuous)
        return scrollContentBackground(.hidden)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(shape)
            // A bordered list draws a square line of its own, which lies under the background here.
            .overlay { shape.strokeBorder(Color(nsColor: .controlBackgroundColor)).allowsHitTesting(false) }
            .overlay { shape.strokeBorder(.separator).allowsHitTesting(false) }
    }
    func orbitSettingsTableRow() -> some View {
        frame(height: 22).listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
    }
    func orbitSettingsListButton() -> some View { labelStyle(OrbitSettingsListButtonLabel()) }
    func orbitSettingsList(empty message: LocalizedStringResource?) -> some View {
        orbitSettingsBorder().overlay {
            if let message { Text(message).font(.title3).foregroundStyle(.secondary) }
        }
    }
}

// MARK: - Lists

private struct OrbitSettingsListButtonLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        Label {
            configuration.title
        } icon: {
            configuration.icon.frame(width: 12, height: 16)
        }
        .labelStyle(.iconOnly)
    }
}

struct OrbitSettingsListDetail<Items: View, Detail: View, Footer: View>: View {
    @ViewBuilder let items: Items
    @ViewBuilder let detail: Detail
    @ViewBuilder let footer: Footer
    var body: some View {
        VStack(alignment: .leading, spacing: OrbitSettingsMetrics.listSpacing) {
            HStack(spacing: OrbitSettingsMetrics.listSpacing) {
                items.listStyle(.bordered).orbitSettingsBorder().frame(width: OrbitSettingsMetrics.listWidth)
                detail.frame(maxWidth: .infinity, maxHeight: .infinity).orbitSettingsBorder()
            }
            .frame(height: OrbitSettingsMetrics.listHeight)
            HStack { footer }
        }
        .padding(OrbitSettingsMetrics.margin)
    }
}

struct OrbitSettingsTable<Rows: View, Footer: View>: View {
    @Binding var searchText: String
    let emptyMessage: LocalizedStringResource?
    @ViewBuilder let rows: Rows
    @ViewBuilder let footer: Footer
    var body: some View {
        VStack(alignment: .trailing, spacing: OrbitSettingsMetrics.listSpacing) {
            OrbitSettingsSearchField(text: $searchText).frame(width: 182)
            List { rows }
                .listStyle(.inset(alternatesRowBackgrounds: true))
                .environment(\.defaultMinListRowHeight, 22)
                .orbitSettingsList(empty: emptyMessage)
                .frame(height: 396)
            HStack { footer }
        }
        .padding(OrbitSettingsMetrics.margin)
    }
}

/// System search field that takes the keyboard on ⌘F, invokes `onExit` on Escape when empty, and hands ↓ to
/// `onMoveDown`.
struct OrbitSettingsSearchField: NSViewRepresentable {
    // MARK: - Types

    final class Field: NSSearchField {
        var takesFind = true

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard takesFind, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                event.charactersIgnoringModifiers?.lowercased() == "f", !isHiddenOrHasHiddenAncestor, isEnabled,
                let window, window.isKeyWindow, window.attachedSheet == nil
            else { return super.performKeyEquivalent(with: event) }
            return window.makeFirstResponder(self)
        }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: OrbitSettingsSearchField
        init(parent: OrbitSettingsSearchField) { self.parent = parent }
        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSSearchField { parent.text = field.stringValue }
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.moveDown(_:)), let onMoveDown = parent.onMoveDown {
                onMoveDown()
                return true
            }
            guard selector == #selector(NSResponder.cancelOperation(_:)), parent.text.isEmpty,
                let onExit = parent.onExit
            else { return false }
            onExit()
            return true
        }
    }

    // MARK: - Variables

    @Binding var text: String
    var accessibilityLabel: String?
    /// Whether ⌘F goes to the field. Off beside something else that finds.
    var takesFind = true
    var onExit: (() -> Void)?
    var onMoveDown: (() -> Void)?

    // MARK: - Actions - Representing

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.delegate = context.coordinator
        if let accessibilityLabel { field.setAccessibilityLabel(accessibilityLabel) }
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return field
    }
    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        field.takesFind = takesFind
        if field.stringValue != text { field.stringValue = text }
    }
}

struct OrbitSettingsSheet<Content: View, Actions: View>: View {
    // MARK: - Variables

    /// Nil lets content determine sheet height.
    let height: CGFloat?
    /// Whether Return closes the sheet. A sheet with an action of its own gives Return to that, and Escape closes it.
    let closesOnReturn: Bool
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions
    @Environment(\.dismiss) private var dismiss

    // MARK: - Initializers

    init(
        height: CGFloat? = 420, closesOnReturn: Bool = true, @ViewBuilder content: () -> Content,
        @ViewBuilder actions: () -> Actions
    ) {
        (self.height, self.closesOnReturn, self.content, self.actions) = (height, closesOnReturn, content(), actions())
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            content.listStyle(.bordered)
            HStack {
                actions
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(closesOnReturn ? .defaultAction : .cancelAction)
            }
        }
        .padding(OrbitSettingsMetrics.margin)
        .frame(width: 560, height: height)
    }
}

extension OrbitSettingsSheet where Actions == EmptyView {
    init(height: CGFloat? = 420, @ViewBuilder content: () -> Content) {
        self.init(height: height, content: content) {}
    }
}

struct OrbitSettingsFormSheet<Content: View>: View {
    // MARK: - Variables

    let title: LocalizedStringResource
    let isReady: Bool
    let action: () -> Void
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: OrbitSettingsMetrics.margin) {
            OrbitSettingsForm(margin: 0) { content }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(action: action) { Text(title) }.keyboardShortcut(.defaultAction).disabled(!isReady)
            }
        }
        .padding(OrbitSettingsMetrics.margin)
        .frame(minWidth: 420)
    }
}
