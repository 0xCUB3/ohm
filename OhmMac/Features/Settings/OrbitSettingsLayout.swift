import SwiftUI

/// The measurements every Mac Settings pane shares, taken from Safari's Settings.
enum OrbitSettingsMetrics {
    // MARK: - Static Variables

    static let paneWidth: CGFloat = 836
    static let margin: CGFloat = 20
    static let popUpWidth: CGFloat = 299
    static let fieldWidth: CGFloat = 260
    /// What separates two groups of rows beyond the space between any two rows.
    static let groupSpacing: CGFloat = 14
    static let captionWidth: CGFloat = 356
    /// How far a caption under a checkbox stands in, to meet the checkbox's text.
    static let checkboxIndent: CGFloat = 18
    static let listWidth: CGFloat = 205
    static let listSpacing: CGFloat = 10
    static let listHeight: CGFloat = 443
}

// MARK: - Form

/// A pane's rows: right-aligned labels, and controls in one shared column, with the block centered in the window.
struct OrbitSettingsForm<Content: View>: View {
    var margin = OrbitSettingsMetrics.margin
    @ViewBuilder let content: Content

    var body: some View {
        Form { content }
            .formStyle(.columns)
            .fixedSize()
            .padding(margin)
            .frame(maxWidth: .infinity)
    }
}

/// A row whose label ends with a colon, as every label in Safari's Settings does.
struct OrbitSettingsRow<Content: View>: View {
    // MARK: - Variables

    let title: String
    @ViewBuilder let content: Content

    // MARK: - Initializers

    init(_ title: LocalizedStringResource, @ViewBuilder content: () -> Content) {
        self.title = String(localized: title)
        self.content = content()
    }

    var body: some View {
        LabeledContent {
            content
        } label: {
            Text("\(title):")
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
        _ title: LocalizedStringResource,
        selection: Binding<Value>,
        width: CGFloat = OrbitSettingsMetrics.popUpWidth,
        @ViewBuilder options: () -> Options
    ) {
        self.title = title
        self.width = width
        _selection = selection
        self.options = options()
    }

    var body: some View {
        OrbitSettingsRow(title) {
            Picker(selection: $selection) {
                options
            } label: {
                Text(title)
            }
            .labelsHidden()
            .orbitSettingsPopUpWidth(width)
        }
    }
}

/// Picks the Space a pane shows, once there is more than one.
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

/// Small gray text under the control it explains.
struct OrbitSettingsCaption: View {
    // MARK: - Types

    /// Wraps text at a width, and is no wider than the text itself.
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
        self.text = text
        self.underCheckbox = underCheckbox
        self.isError = isError
    }

    /// A failure to report, or nothing.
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
    /// Gives a pop-up button exactly `width`, which macOS 26 otherwise fits to its title.
    @ViewBuilder
    func orbitSettingsPopUpWidth(_ width: CGFloat) -> some View {
        if #available(macOS 26, *) {
            buttonSizing(.flexible).frame(width: width).padding(.vertical, 0.5)
        } else {
            frame(width: width)
        }
    }

    /// Starts a new group of rows.
    func orbitSettingsGroup() -> some View {
        padding(.top, OrbitSettingsMetrics.groupSpacing)
    }

    /// Draws the ground and the edge AppKit gives Safari's lists, which is darker than SwiftUI's bordered style.
    func orbitSettingsBorder() -> some View {
        scrollContentBackground(.hidden)
            .background(Color(nsColor: .controlBackgroundColor))
            .border(Color(nsColor: .controlBackgroundColor))
            .border(Color(nsColor: .tertiaryLabelColor))
    }

    /// A row of an `OrbitSettingsTable`, as close to its neighbors as Safari's feature flags are.
    func orbitSettingsTableRow() -> some View {
        frame(height: 22).listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
    }

    /// The size every icon button under a list shares.
    func orbitSettingsListButton() -> some View {
        labelStyle(OrbitSettingsListButtonLabel())
    }

    /// Borders a list, and says in its middle that it is empty.
    func orbitSettingsList(empty message: LocalizedStringResource?) -> some View {
        orbitSettingsBorder().overlay {
            if let message { Text(message).font(.title3).foregroundStyle(.tertiary) }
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

/// A bordered list on the left, what it selects in a bordered area on the right, and controls below.
struct OrbitSettingsListDetail<Items: View, Detail: View, Footer: View>: View {
    var height = OrbitSettingsMetrics.listHeight
    @ViewBuilder let items: Items
    @ViewBuilder let detail: Detail
    @ViewBuilder let footer: Footer

    var body: some View {
        VStack(alignment: .leading, spacing: OrbitSettingsMetrics.listSpacing) {
            HStack(spacing: OrbitSettingsMetrics.listSpacing) {
                items
                    .listStyle(.bordered)
                    .orbitSettingsBorder()
                    .frame(width: OrbitSettingsMetrics.listWidth)
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .orbitSettingsBorder()
            }
            .frame(height: height)
            HStack { footer }
        }
        .padding(OrbitSettingsMetrics.margin)
    }
}

/// A searchable table that fills its pane, as Safari shows its feature flags.
struct OrbitSettingsTable<Rows: View, Footer: View>: View {
    @Binding var searchText: String
    let emptyMessage: LocalizedStringResource?
    @ViewBuilder let rows: Rows
    @ViewBuilder let footer: Footer

    var body: some View {
        VStack(alignment: .trailing, spacing: OrbitSettingsMetrics.listSpacing) {
            OrbitSettingsSearchField(text: $searchText)
                .frame(width: 182)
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

/// The system search field. An Escape with nothing in it leaves, where there is somewhere to go.
struct OrbitSettingsSearchField: NSViewRepresentable {
    // MARK: - Types

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: OrbitSettingsSearchField

        init(parent: OrbitSettingsSearchField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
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
    var onExit: (() -> Void)?

    // MARK: - Actions - Representing

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.delegate = context.coordinator
        if let accessibilityLabel { field.setAccessibilityLabel(accessibilityLabel) }
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
    }
}

/// A list too long for its pane, or its less common settings, in a sheet with its own actions and Done.
struct OrbitSettingsSheet<Content: View, Actions: View>: View {
    // MARK: - Variables

    /// Nil for rows, which take the height they need.
    let height: CGFloat?
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    @Environment(\.dismiss) private var dismiss

    // MARK: - Initializers

    init(
        height: CGFloat? = 420, @ViewBuilder content: () -> Content, @ViewBuilder actions: () -> Actions
    ) {
        self.height = height
        self.content = content()
        self.actions = actions()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            content.listStyle(.bordered)
            HStack {
                actions
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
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

/// Rows to fill in, in a sheet that Cancel leaves as it was and `action` carries out.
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
                Button(action: action) { Text(title) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isReady)
            }
        }
        .padding(OrbitSettingsMetrics.margin)
        .frame(minWidth: 420)
    }
}
