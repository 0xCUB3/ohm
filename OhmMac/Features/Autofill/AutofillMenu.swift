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
    /// The most accounts that all show at once, and how many show before Show
    /// More where there are more.
    private static let accountLimits = (all: 5, collapsed: 4)
    /// The symbols of the rows that aren't accounts, by their IDs.
    fileprivate static let commandSymbols = [
        "passwords": "key.fill", "strong": "wand.and.stars", "more": "chevron.down",
    ]

    // MARK: - Variables

    private(set) var choices: [AutofillChoice] = []
    private(set) var selectedID: String?
    /// Whether every account shows, once the person asked for more.
    private(set) var showsAll = false
    @ObservationIgnored var chose: ((AutofillChoice) -> Void)?
    /// Told when the list takes on another height.
    @ObservationIgnored var resized: (() -> Void)?
    @ObservationIgnored private var movedAt = ContinuousClock.now
    @ObservationIgnored private lazy var panel = makePanel()
    @ObservationIgnored private var isBuilt = false

    var isShown: Bool { isBuilt && panel.isVisible }

    /// The accounts that show, best first.
    fileprivate private(set) var accounts: ArraySlice<AutofillChoice> = []
    /// Shows the accounts left out, or nil when none are.
    fileprivate private(set) var more: AutofillChoice?
    fileprivate private(set) var commands: [AutofillChoice] = []
    /// The rows as they show, which the arrow keys walk.
    @ObservationIgnored private var rows: [AutofillChoice] = []

    // MARK: - Actions - Showing

    func show(_ choices: [AutofillChoice], selectsFirst: Bool) {
        self.choices = choices
        showsAll = false
        rebuildRows()
        selectedID = selectsFirst ? choices.first?.id : nil
        movedAt = .now
    }

    /// Shows what the field offers now, keeping the selected row.
    func update(_ choices: [AutofillChoice]) {
        self.choices = choices
        rebuildRows()
        if let selectedID, !rows.contains(where: { $0.id == selectedID }) { self.selectedID = nil }
        movedAt = .now
        resized?()
    }

    private func rebuildRows() {
        let allAccounts = choices.filter(\.isAccount)
        let shownAccounts =
            showsAll || allAccounts.count <= Self.accountLimits.all
            ? allAccounts[...] : allAccounts.prefix(Self.accountLimits.collapsed)
        accounts = shownAccounts
        more =
            shownAccounts.count < allAccounts.count
            ? AutofillChoice(id: "more", title: String(localized: "Show More")) { _ in } : nil
        commands = choices.filter { !$0.isAccount }
        rows = Array(shownAccounts) + (more.map { [$0] } ?? []) + commands
    }

    /// Hangs the list from `anchor`, a rect of the screen, over `window`; it
    /// opens above where there is no room below.
    func place(below anchor: CGRect, of window: NSWindow, listsAccounts: Bool) {
        let content = panel.contentView
        content?.layoutSubtreeIfNeeded()
        let size = content?.fittingSize ?? .zero
        // A list of commands overlaps its key button as Safari's does.
        var origin = CGPoint(
            x: anchor.minX - (listsAccounts ? AutofillMenuList.margin : 1),
            y: anchor.minY - size.height + (listsAccounts ? -3 : 3))
        if let screen = window.screen?.visibleFrame {
            origin.x = min(max(origin.x, screen.minX), screen.maxX - size.width)
            if origin.y < screen.minY { origin.y = anchor.maxY + 3 }
        }
        let frame = CGRect(
            x: origin.x.rounded(), y: origin.y.rounded(), width: size.width.rounded(.up),
            height: size.height.rounded(.up))
        if frame != panel.frame {
            movedAt = .now
            panel.setFrame(frame, display: true)
        }
        if panel.parent !== window { window.addChildWindow(panel, ordered: .above) }
        let opens = !panel.isVisible
        panel.orderFront(nil)
        if opens { announceOpening() }
    }

    func close() {
        guard isShown else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        choices = []
        accounts = []
        more = nil
        commands = []
        rows = []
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
        panel.identifier = OhmDesktopShield.hiddenPanel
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
        let rows = rows
        guard !rows.isEmpty else { return }
        let index = rows.firstIndex { $0.id == selectedID }
        let next = index.map { $0 + step } ?? (step > 0 ? 0 : rows.count - 1)
        selectedID = rows[min(max(next, 0), rows.count - 1)].id
        announce([selectionDescription])
    }

    /// Takes the selected row; false when the list stays, as there is none,
    /// it counts not yet, or it only shows more.
    func chooseSelection() -> Bool {
        rows.first { $0.id == selectedID }.map(choose) ?? false
    }

    @discardableResult
    func choose(_ choice: AutofillChoice) -> Bool {
        guard ContinuousClock.now - movedAt >= Self.restingTime else { return false }
        guard choice.id != more?.id else {
            showMore()
            return false
        }
        chose?(choice)
        return true
    }

    /// Shows every account, with the first one left out so far selected.
    private func showMore() {
        let shown = accounts.count
        showsAll = true
        rebuildRows()
        selectedID = accounts[shown].id
        resized?()
        announce([selectionDescription])
    }

    // MARK: - Actions - Announcing

    /// The selected row as VoiceOver reads it: the account, its kind and its place in the list. A row holds no
    /// password or code, so none can be read out.
    private var selectionDescription: String? {
        guard let index = rows.firstIndex(where: { $0.id == selectedID }) else { return nil }
        let place = String(localized: "\(index + 1) of \(rows.count)")
        return [rows[index].title, rows[index].detail, place].compactMap(\.self).joined(separator: ", ")
    }

    private func announceOpening() {
        let count = rows.count
        announce([
            count == 1 ? String(localized: "1 suggestion") : String(localized: "\(count) suggestions"),
            selectionDescription,
        ])
    }

    /// Says `parts` aloud, since the list's window never takes the focus VoiceOver follows.
    private func announce(_ parts: [String?]) {
        let words = parts.compactMap(\.self).joined(separator: ". ")
        guard !words.isEmpty else { return }
        NSAccessibility.post(
            element: NSApp as Any, notification: .announcementRequested,
            userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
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

    /// How far a row's highlight stays from the list's edge.
    static let margin: CGFloat = 5
    private static let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    private static let widths: ClosedRange<CGFloat> = 210...340
    /// The accounts that show before the list scrolls, with half of the next
    /// one to say so.
    private static let shownAccounts: CGFloat = 7.5

    // MARK: - Variables

    let menu: AutofillMenu

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !menu.accounts.isEmpty {
                accounts
                if let more = menu.more { row(more) }
                if !menu.commands.isEmpty {
                    Divider().padding(.horizontal, 7).padding(.vertical, 5)
                }
            }
            ForEach(menu.commands) { row($0) }
        }
        .padding(Self.margin)
        .frame(minWidth: menu.accounts.isEmpty ? nil : Self.widths.lowerBound, maxWidth: Self.widths.upperBound)
        .fixedSize()
        // The list's window is never key, where glass alone turns grey.
        .background(Color(nsColor: .textBackgroundColor).opacity(colorScheme == .dark ? 0.5 : 0.85), in: Self.shape)
        .orbitGlassSurface(in: Self.shape)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("AutoFill")
        .accessibilityIdentifier("ohm-autofill-menu")
    }

    // MARK: - Actions - Rows

    private var accounts: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(menu.accounts) { row($0) }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: AutofillAccountRow.height * min(CGFloat(menu.accounts.count), Self.shownAccounts))
            .onChange(of: menu.selectedID) { _, id in
                if let id { scroll.scrollTo(id) }
            }
        }
    }

    private func row(_ choice: AutofillChoice) -> some View {
        let isSelected = menu.selectedID == choice.id
        return Button {
            menu.choose(choice)
        } label: {
            Group {
                if let mark = choice.mark {
                    AutofillAccountRow(choice: choice, mark: mark)
                } else {
                    HStack(spacing: 7) {
                        if let symbol = AutofillMenu.commandSymbols[choice.id] {
                            Image(systemName: symbol).font(.system(size: 12)).frame(width: 16)
                        }
                        Text(verbatim: choice.title)
                    }
                    .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                }
            }
            .font(.system(size: 13))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(nsColor: .selectedContentBackgroundColor))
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

/// An account of the list: the site's icon, the username, and what it signs
/// in with, in words and as a symbol.
private struct AutofillAccountRow: View {
    static let height: CGFloat = 40

    private static let iconShape = RoundedRectangle(cornerRadius: 6, style: .continuous)

    let choice: AutofillChoice
    let mark: AutofillMark

    /// The site's icon, or the mark on a plain tile for a site without one.
    @ViewBuilder
    private var icon: some View {
        if let image = choice.icon {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .background(.white)
                .clipShape(Self.iconShape)
        } else {
            Image(systemName: mark.symbol)
                .font(.system(size: 13))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .systemGray), in: Self.iconShape)
        }
    }

    var body: some View {
        HStack(spacing: 9) {
            icon.frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: choice.title)
                    .truncationMode(.middle)
                Text(verbatim: choice.detail ?? "")
                    .font(.system(size: 11))
                    .opacity(0.65)
            }
            Spacer(minLength: 12)
            if choice.icon != nil {
                Image(systemName: mark.symbol)
                    .font(.system(size: 13))
                    .opacity(0.65)
            }
        }
        .frame(height: Self.height)
    }
}
