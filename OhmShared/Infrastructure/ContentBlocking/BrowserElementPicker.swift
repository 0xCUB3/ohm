import Observation

/// The element picker of one page, as its bar shows it: whether it runs, and
/// what the person hid with it that can be undone or redone. The person
/// clicks what to hide in the page itself; the page's cosmetic bridge reports
/// it, and the bar's commands go back to the bridge.
@MainActor
@Observable
final class BrowserElementPicker {
    // MARK: - Types

    /// A command for the picker, by the bridge's name for it.
    enum Command: String {
        case undo
        case redo
        case escape
        case refuse
        case cancel
        case done
    }

    /// What the page's cosmetic bridge reports about the running picker.
    struct Report: Decodable, Sendable {
        let active: Bool?
        let hidden: Int?
        let canRedo: Bool?
    }

    // MARK: - Variables

    private(set) var isActive = false
    /// How many things the person hid since the picker started.
    private(set) var hiddenCount = 0
    private(set) var canRedo = false
    /// The core could not keep the last thing the person hid, which shows
    /// again.
    private(set) var couldNotHide = false
    var canUndo: Bool { hiddenCount > 0 }
    /// Gives the page's bridge a command, about what a selector hides when it
    /// names one; the page's cosmetic session sets it.
    @ObservationIgnored var send: ((Command, String?) -> Void)?

    // MARK: - Actions - Commands

    func undo() {
        guard isActive, canUndo else { return }
        send?(.undo, nil)
    }

    func redo() {
        guard isActive, canRedo else { return }
        send?(.redo, nil)
    }

    /// Escape: a drag goes back to the item it began on, then lets it go;
    /// otherwise the picker stops, keeping what it hid.
    func escape() {
        guard isActive else { return }
        send?(.escape, nil)
    }

    /// Shows what `selector` hides again, whose rule the core refused.
    func refuse(_ selector: String) {
        couldNotHide = true
        send?(.refuse, selector)
    }

    /// Stops and shows everything hidden since the picker started again.
    func revert() {
        guard isActive else { return }
        send?(.cancel, nil)
    }

    /// Stops at once, keeping what it hid; the bridge confirms as it closes.
    func finish() {
        send?(.done, nil)
        end()
    }

    // MARK: - Mutators

    /// What the bridge reports, `report`, read once here.
    func apply(_ report: Report) {
        guard report.active == true else { return end() }
        let hidden = report.hidden ?? 0
        if hidden > hiddenCount { couldNotHide = false }
        isActive = true
        hiddenCount = hidden
        canRedo = report.canRedo == true
    }

    /// The picker stopped, or its document went away.
    func end() {
        isActive = false
        hiddenCount = 0
        canRedo = false
        couldNotHide = false
    }
}
