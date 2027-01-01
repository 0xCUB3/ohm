import AppKit

/// A command the menu bar offers beside Ohm's shortcut commands, which the
/// shell runs, under the application's menu.
@MainActor
struct BrowserMacApplicationAction: Hashable {
    // MARK: - Static Variables

    static let about = BrowserMacApplicationAction(name: "about", title: "About Ohm", symbol: "info.circle") {
        $0.showAbout()
    }
    static let updates = BrowserMacApplicationAction(
        name: "updates", title: "Check for Updates…", symbol: "arrow.triangle.2.circlepath",
        isEnabled: { $0.canCheckForUpdates }, perform: { $0.checkForUpdates() })
    static let settings = BrowserMacApplicationAction(
        name: "settings", title: "Settings…", symbol: "gearshape", keyEquivalent: ","
    ) { $0.openSettings() }
    static let passwords = BrowserMacApplicationAction(name: "passwords", title: "Passwords…", symbol: "key") {
        $0.openPasswords()
    }
    static let reportProblem = BrowserMacApplicationAction(
        name: "reportProblem", title: "Report a Problem…", symbol: "exclamationmark.bubble",
        isEnabled: { $0.activeActions?.browser.core.state.setupCompleted != false }, perform: { $0.reportProblem() })
    static let commandLineAgents = BrowserMacApplicationAction(
        name: "commandLineAgents", title: "Stop Command Line Agents", symbol: "stop.circle", keyEquivalent: ".",
        modifiers: [.command, .option],
        titled: { $0.commandLine?.isStopped == true ? "Let Command Line Agents Continue" : nil },
        isEnabled: { $0.commandLine?.isListening == true },
        perform: {
            guard let agents = $0.commandLine else { return }
            if agents.isStopped { agents.letAgentsContinue() } else { Task { await agents.stopAgents() } }
        })

    // MARK: - Variables

    /// The action's name, which identifies it.
    nonisolated let name: String
    private let title: LocalizedStringResource
    /// The symbol its menu item shows, or none.
    let symbol: String?
    /// The key that runs it with `modifiers`, or none.
    let keyEquivalent: String
    let modifiers: NSEvent.ModifierFlags
    private let otherTitle: @MainActor (BrowserMacShell) -> LocalizedStringResource?
    private let availability: @MainActor (BrowserMacShell) -> Bool
    private let run: @MainActor (BrowserMacShell) -> Void

    // MARK: - Initializers

    private init(
        name: String, title: LocalizedStringResource, symbol: String? = nil, keyEquivalent: String = "",
        modifiers: NSEvent.ModifierFlags = .command,
        titled: @escaping @MainActor (BrowserMacShell) -> LocalizedStringResource? = { _ in nil },
        isEnabled: @escaping @MainActor (BrowserMacShell) -> Bool = { _ in true },
        perform: @escaping @MainActor (BrowserMacShell) -> Void
    ) {
        self.name = name
        self.title = title
        self.symbol = symbol
        self.keyEquivalent = keyEquivalent
        self.modifiers = modifiers
        otherTitle = titled
        availability = isEnabled
        run = perform
    }

    // MARK: - Actions - Running

    /// What its menu item says now.
    func title(in shell: BrowserMacShell) -> String { String(localized: otherTitle(shell) ?? title) }

    /// Whether `shell` can run the action now.
    func isEnabled(in shell: BrowserMacShell) -> Bool {
        availability(shell)
    }

    /// Runs the action in `shell`.
    func perform(in shell: BrowserMacShell) {
        run(shell)
    }
}

// MARK: - Hashable

extension BrowserMacApplicationAction {
    nonisolated static func == (lhs: BrowserMacApplicationAction, rhs: BrowserMacApplicationAction) -> Bool {
        lhs.name == rhs.name
    }

    nonisolated func hash(into hasher: inout Hasher) {
        hasher.combine(name)
    }
}
