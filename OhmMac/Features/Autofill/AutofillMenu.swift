import AppKit
import Observation
import SwiftUI

/// The list of suggestions under a field, in a window of its own as Safari's
/// is, so it can reach past the page's edge. It never takes the keyboard: the
/// page script hands it the arrows, Return and Escape.
@Observable
@MainActor
final class AutofillMenu {
    // MARK: - Static Variables

    /// How long the list stays put before a choice counts, so a page that
    /// moves a field under the pointer can't have a row taken.
    private static let restingTime = Duration.milliseconds(250)
    /// The widths a list of accounts takes on, from its field's.
    private static let accountWidths: ClosedRange<CGFloat> = 240...420

    // MARK: - Variables

    private(set) var choices: [AutofillChoice] = []
    private(set) var selectedID: String?
    fileprivate var width: CGFloat?
    @ObservationIgnored var chose: ((AutofillChoice) -> Void)?
    @ObservationIgnored private var movedAt = ContinuousClock.now
    @ObservationIgnored private lazy var panel = makePanel()
    @ObservationIgnored private var isBuilt = false

    var isShown: Bool { isBuilt && panel.isVisible }

    // MARK: - Actions - Showing

    func show(_ choices: [AutofillChoice], selectsFirst: Bool) {
        self.choices = choices
        selectedID = selectsFirst ? choices.first?.id : nil
        movedAt = .now
    }

    /// Hangs the list from `anchor`, a rect of the screen, over `window`; it
    /// opens above where there is no room below.
    func place(below anchor: CGRect, of window: NSWindow, matchesWidth: Bool) {
        let fitted =
            matchesWidth ? min(max(anchor.width, Self.accountWidths.lowerBound), Self.accountWidths.upperBound) : nil
        if width != fitted { width = fitted }
        let content = panel.contentView
        content?.layoutSubtreeIfNeeded()
        let size = content?.fittingSize ?? .zero
        // A list of commands overlaps its key button as Safari's does.
        var origin = CGPoint(
            x: anchor.minX - (matchesWidth ? 0 : 1), y: anchor.minY - size.height + (matchesWidth ? -2 : 3))
        if let screen = window.screen?.visibleFrame {
            origin.x = min(max(origin.x, screen.minX), screen.maxX - size.width)
            if origin.y < screen.minY { origin.y = anchor.maxY + 2 }
        }
        let frame = CGRect(
            x: origin.x.rounded(), y: origin.y.rounded(), width: size.width.rounded(.up),
            height: size.height.rounded(.up))
        if frame != panel.frame {
            movedAt = .now
            panel.setFrame(frame, display: true)
        }
        if panel.parent !== window { window.addChildWindow(panel, ordered: .above) }
        panel.orderFront(nil)
    }

    func close() {
        guard isShown else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        choices = []
        selectedID = nil
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.animationBehavior = .none
        panel.contentView = AutofillMenuHost(rootView: AutofillMenuList(menu: self))
        isBuilt = true
        return panel
    }

    // MARK: - Actions - Selecting

    func select(_ choice: AutofillChoice) {
        selectedID = choice.id
    }

    /// Moves the selection `step` rows, stopping at either end.
    func move(by step: Int) {
        guard !choices.isEmpty else { return }
        let index = choices.firstIndex { $0.id == selectedID }
        let next = index.map { $0 + step } ?? (step > 0 ? 0 : choices.count - 1)
        selectedID = choices[min(max(next, 0), choices.count - 1)].id
    }

    /// Takes the selected row; false when there is none, or it counts not yet.
    func chooseSelection() -> Bool {
        choices.first { $0.id == selectedID }.map(choose) ?? false
    }

    @discardableResult
    func choose(_ choice: AutofillChoice) -> Bool {
        guard ContinuousClock.now - movedAt >= Self.restingTime else { return false }
        chose?(choice)
        return true
    }
}

/// Takes the first click though its window is never the key one.
private final class AutofillMenuHost: NSHostingView<AutofillMenuList> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - Views

/// The rows of the list, at the sizes Safari draws its own.
private struct AutofillMenuList: View {
    // MARK: - Static Variables

    private static let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
    /// The accounts that show before the list scrolls.
    private static let shownAccounts: CGFloat = 6

    // MARK: - Variables

    let menu: AutofillMenu

    @Environment(\.colorScheme) private var colorScheme

    private var accounts: [AutofillChoice] { menu.choices.filter(\.isAccount) }
    private var commands: [AutofillChoice] { menu.choices.filter { !$0.isAccount } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !accounts.isEmpty {
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(accounts) { row($0) }
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(
                        height: AutofillAccountRow.height * min(CGFloat(accounts.count), Self.shownAccounts)
                    )
                    .onChange(of: menu.selectedID) { _, id in
                        if let id { scroll.scrollTo(id) }
                    }
                }
            }
            ForEach(commands) { row($0) }
        }
        .padding(.vertical, 8)
        .frame(width: menu.width)
        .fixedSize()
        // The list's window is never key, where glass alone turns grey.
        .background(Color(nsColor: .textBackgroundColor).opacity(colorScheme == .dark ? 0.5 : 0.85), in: Self.shape)
        .orbitGlassSurface(in: Self.shape)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("AutoFill")
        .accessibilityIdentifier("ohm-autofill-menu")
    }

    // MARK: - Actions - Rows

    private func row(_ choice: AutofillChoice) -> some View {
        let isSelected = menu.selectedID == choice.id
        return Button {
            menu.choose(choice)
        } label: {
            Group {
                if choice.isAccount {
                    AutofillAccountRow(choice: choice)
                } else {
                    Text(verbatim: choice.title)
                        .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                }
            }
            .font(.system(size: 13))
            .lineLimit(1)
            .padding(.horizontal, 14)
            .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(nsColor: .selectedContentBackgroundColor))
                        .padding(.horizontal, 5)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(choice.id)
        .onHover { if $0 { menu.select(choice) } }
        .accessibilityLabel(choice.title)
        .accessibilityValue(choice.detail ?? "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// An account of the list: the site's icon with Ohm's in its corner, the
/// username, and what filling it uses.
private struct AutofillAccountRow: View {
    static let height: CGFloat = 44

    private static let iconShape = RoundedRectangle(cornerRadius: 7, style: .continuous)

    let choice: AutofillChoice

    /// The site's icon, or a key on a plain tile for a site without one.
    @ViewBuilder
    private var icon: some View {
        if let image = choice.icon {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .clipShape(Self.iconShape)
        } else {
            Self.iconShape
                .fill(Color(nsColor: .quaternarySystemFill))
                .overlay {
                    Image(systemName: "key.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                }
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            icon
                .frame(width: 32, height: 32)
                .overlay(alignment: .bottomTrailing) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 20, height: 20)
                        .offset(x: 4, y: 4)
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: choice.title)
                    .truncationMode(.middle)
                Text(verbatim: choice.detail ?? "")
                    .font(.system(size: 11))
                    .opacity(0.65)
            }
            Spacer(minLength: 0)
        }
        .frame(height: Self.height)
    }
}
