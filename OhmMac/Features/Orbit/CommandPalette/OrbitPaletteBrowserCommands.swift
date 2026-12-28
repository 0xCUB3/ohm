import Foundation
import SwiftUI

// MARK: - Types

/// A browser action shared by the address bar dropdown and the New Tab composer.
struct OrbitPaletteBrowserCommand: Identifiable {
    let id: String
    let title: String
    let symbol: String
    let keywords: [String]
    var shortcut: String? = nil
    var isOn: Bool = false
    /// Whether it closes or clears something, which a Return meant for a search must never do.
    var isDestructive: Bool = false
    let action: @MainActor () -> Void

    // MARK: - Actions - Matching

    /// How plainly a query names a command, plainest first.
    enum Match: Int, Comparable {
        /// The query opens the title, though it may skip words: "reload chromium" for "Reload in Chromium".
        case opensTitle
        case inTitle
        case inKeywords

        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// Finds each of the query's words by itself, so their order doesn't matter. Nil when one is missing.
    func match(for query: String) -> Match? {
        let queryWords = Self.words(in: query)
        guard let first = queryWords.first else { return nil }
        let titleWords = Self.words(in: title)
        let isInTitle = queryWords.map { Self.finds($0, in: titleWords) }
        if !isInTitle.contains(false) {
            let begins = queryWords.allSatisfy { word in titleWords.contains { $0.hasPrefix(word) } }
            return begins && titleWords.first?.hasPrefix(first) == true ? .opensTitle : .inTitle
        }
        let keywordWords = keywords.flatMap(Self.words(in:))
        let isNamed = zip(queryWords, isInTitle).allSatisfy { $1 || Self.finds($0, in: keywordWords) }
        return isNamed ? .inKeywords : nil
    }

    /// Whether the query is the command's whole name. One word may as well be a search.
    func isTopHit(for query: String) -> Bool {
        let queryWords = Self.words(in: query)
        return !isDestructive && queryWords.count > 1 && queryWords == Self.words(in: title)
    }

    private static func words(in text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// One or two letters only begin a word. More may lie inside one, as "bar" does in "sidebar".
    private static func finds(_ word: String, in words: [String]) -> Bool {
        words.contains { $0.hasPrefix(word) || (word.count > 2 && $0.contains(word)) }
    }
}

/// Catalog of `>` browser commands derived from `ShortcutCommand.all` plus palette-only actions.
enum OrbitPaletteBrowserCommands {
    // MARK: - Static Variables

    private static let windowCommandKinds: Set<ShortcutCommand.Kinds> = [
        .newWindow, .newBlankWindow, .newQuickWindow, .newPrivateWindow, .openPageInPrivateWindow,
    ]
    private static let destructiveCommandKinds: Set<ShortcutCommand.Kinds> = [
        .closeTabOrWindow, .closeWindow, .archiveTab, .clearOtherTabs, .clearAllTabs, .clearSiteCookies,
        .clearSiteCache,
    ]
    /// The panes of Settings with a command of their own, and the other words that find each.
    private static let settingsPanes: [(destination: BrowserSettingsDestination, keywords: [String])] = [
        (.general, ["appearance", "startup"]), (.tabs, ["layout"]), (.passwords, ["autofill", "passkeys"]),
        (.search, ["search engine"]), (.privacy, ["permissions", "history", "cookies"]),
        (.adBlocking, ["adblock", "filter lists"]), (.spaces, ["profiles"]), (.extensions, ["add-ons"]),
        (.ask, ["ai", "agents", "memory"]),
        (.devices, ["sync", "link", "screen sharing", "view screen", "remote desktop"]),
        (.shortcuts, ["keyboard", "keys"]),
        (.advanced, ["import", "export"]),
    ]

    // MARK: - Actions - Matching

    @MainActor
    static func matched(
        query: String,
        allowAllWhenEmpty: Bool,
        model: BrowserRootModel,
        activeWebPage: BrowserPage?,
        windows: BrowserMacWindows? = nil,
        layoutDirection: LayoutDirection = .leftToRight,
        ohm: OhmIntelligenceHost? = nil,
        onToggleSidebar: (() -> Void)? = nil,
        onOpenSettings: ((BrowserSettingsDestination?) -> Void)? = nil
    ) -> [OrbitPaletteBrowserCommand] {
        let commands = allCommands(
            model: model,
            activeWebPage: activeWebPage,
            windows: windows,
            layoutDirection: layoutDirection,
            ohm: ohm,
            onToggleSidebar: onToggleSidebar,
            onOpenSettings: onOpenSettings
        )
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return allowAllWhenEmpty ? commands : []
        }
        return commands.compactMap { command in command.match(for: query).map { (match: $0, command: command) } }
            .sorted { $0.match < $1.match }
            .map(\.command)
    }

    // MARK: - Actions - Catalog

    @MainActor
    private static func allCommands(
        model: BrowserRootModel,
        activeWebPage: BrowserPage?,
        windows: BrowserMacWindows?,
        layoutDirection: LayoutDirection,
        ohm: OhmIntelligenceHost?,
        onToggleSidebar: (() -> Void)?,
        onOpenSettings: ((BrowserSettingsDestination?) -> Void)?
    ) -> [OrbitPaletteBrowserCommand] {
        var list: [OrbitPaletteBrowserCommand] = []
        var seenIDs = Set<String>()
        var seenTitles = Set<String>()
        let actions = model.commandActions(windows: windows, layoutDirection: layoutDirection)

        func appendUnique(_ command: OrbitPaletteBrowserCommand) {
            let key = command.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard seenIDs.insert(command.id).inserted, seenTitles.insert(key).inserted else { return }
            list.append(command)
        }

        for command in ShortcutCommand.all {
            guard command.offersInPalette,
                windows != nil || !windowCommandKinds.contains(command.kind),
                let macCommand = BrowserMacCommand.of(command),
                command.isOffered(in: model.browser.core.state),
                actions.canPerform(command)
            else { continue }

            let title = String(localized: actions.menuTitle(of: command) ?? command.menuTitle ?? command.title)
            let shortcut = model.browser.core.state.shortcuts[command]?.keys
                .flatMap(BrowserShortcut.init(boundKeys:))?
                .displayString
            var keywords = command.searchTerms.map { [String(localized: $0).lowercased()] } ?? []
            switch command.kind {
            case .toggleSidebar: keywords.append("topbar layout sidebar")
            case .copyPageLink: keywords.append("clean link copy url super copy")
            case .toggleContentBlocking: keywords.append("adblock ad blocker shield ads pause resume")
            default: break
            }

            appendUnique(
                OrbitPaletteBrowserCommand(
                    id: "cmd-\(command.name)",
                    title: title,
                    symbol: command.symbol,
                    keywords: keywords,
                    shortcut: shortcut,
                    isOn: macCommand.isOn(actions) == true,
                    isDestructive: destructiveCommandKinds.contains(command.kind),
                    action: {
                        if command.kind == .toggleSidebar, let onToggleSidebar {
                            actions.chrome.dismissCommandPalette()
                            onToggleSidebar()
                        } else {
                            _ = actions.performFromPalette(command)
                        }
                    }
                )
            )
        }

        if let controller = actions.pictureInPicture, controller.canTogglePictureInPicture {
            appendUnique(
                OrbitPaletteBrowserCommand(
                    id: "cmd-picture-in-picture", title: controller.commandTitle, symbol: controller.commandSymbol,
                    keywords: ["pip", "float video"], action: actions.togglePictureInPicture))
        }

        if let assignment = model.browser.shownTabAssignment,
            let session = model.pages.mediaSession(matching: assignment)
        {
            let isMuted = session.isMuted
            appendUnique(
                OrbitPaletteBrowserCommand(
                    id: "cmd-mute-tab",
                    title: isMuted ? "Unmute Tab" : "Mute Tab",
                    symbol: isMuted ? "speaker.wave.2" : "speaker.slash",
                    keywords: ["mute tab", "unmute", "silence"],
                    action: { [model] in model.pages.setMuted(!isMuted, matching: assignment) }
                )
            )
        }

        if OhmAIFeatures.shared.isEnabled, !model.browser.isPrivateBrowsing, let page = activeWebPage,
            page.offersElements
        {
            appendUnique(
                OrbitPaletteBrowserCommand(
                    id: "cmd-pick-element",
                    title: String(localized: "Pick Element"),
                    symbol: "scope",
                    keywords: ["ask about element", "inspect", "select element", "component", "selector"],
                    action: { page.askAboutElement(at: nil) }
                )
            )
        }

        // The titles name the engines, so a page on Chromium doesn't offer "Reload in WebKit" for "reload chromium".
        for row in activeWebPage?.corePage.engineRows ?? [] {
            appendUnique(
                OrbitPaletteBrowserCommand(
                    id: "cmd-engine-\(row.id)",
                    title: row.title,
                    symbol: row.symbol,
                    keywords: ["compatibility engine", "switch engine", "default engine", "open page in"],
                    isOn: row.isOn == true,
                    action: { activeWebPage?.choose(row.choice) }
                )
            )
        }

        let currentSpaceID = model.browser.shownSpace?.id
        if let space = model.browser.shownSpace, model.spaceAccess.canLock(space) {
            appendUnique(
                OrbitPaletteBrowserCommand(
                    id: "cmd-lock-space",
                    title: String(localized: "Lock Space"),
                    symbol: "lock.fill",
                    keywords: ["space", "protect", space.settings.name.lowercased()],
                    action: { [model] in model.spaceAccess.lock(space.id) }
                )
            )
        }
        // A locked Space shows locked in the window, where the person unlocks it.
        for candidate in model.browser.availableSpaces where candidate.id != currentSpaceID {
            let spaceID = candidate.id
            let name = candidate.settings.name
            appendUnique(
                OrbitPaletteBrowserCommand(
                    id: "cmd-switch-space-\(spaceID.uuidString)",
                    title: String(localized: "Switch to \(name)"),
                    symbol: model.spaceAccess.isLocked(candidate) ? "lock.fill" : "square.stack",
                    keywords: ["space", "switch space", name.lowercased()],
                    action: { actions.selectSpace(spaceID) }
                )
            )
        }

        let isSpaceLocked = model.browser.shownSpace.map(model.spaceAccess.isLocked) ?? false
        if let ohm, !model.browser.isPrivateBrowsing, !isSpaceLocked {
            for device in ohm.intelligence?.deviceLink.pairedMacs ?? [] where device.isReachable {
                let macID = device.id
                let macName = device.name
                let windowID = model.windowID
                appendUnique(
                    OrbitPaletteBrowserCommand(
                        id: "cmd-view-screen-\(macID.uuidString)",
                        title: String(localized: "View \(macName)’s Screen"),
                        symbol: "display",
                        keywords: [
                            "screen share",
                            "screen sharing",
                            "share screen",
                            "view screen",
                            "remote desktop",
                            "display",
                            macName.lowercased(),
                        ],
                        action: {
                            actions.chrome.dismissCommandPalette()
                            ohm.activate().ask.takeover.viewScreen(
                                of: macID,
                                named: macName,
                                in: windowID
                            )
                        }
                    )
                )
            }
        }

        appendUnique(
            OrbitPaletteBrowserCommand(
                id: "cmd-device-simulator",
                title: "Device Simulator",
                symbol: "iphone",
                keywords: ["simulator", "emulator", "ios", "android", "device", "iphone"],
                shortcut: "⇧⌘D",
                action: { [windowID = model.windowID] in
                    actions.chrome.dismissCommandPalette()
                    NotificationCenter.default.post(name: .orbitDeviceDockToggle, object: windowID)
                }
            )
        )

        appendUnique(
            OrbitPaletteBrowserCommand(
                id: "cmd-report-problem",
                title: String(localized: "Report a Problem"),
                symbol: "exclamationmark.bubble",
                keywords: ["bug", "issue", "feedback", "help", "broken"],
                action: { actions.reportProblem() }
            )
        )

        if let onOpenSettings {
            appendUnique(
                OrbitPaletteBrowserCommand(
                    id: "cmd-settings",
                    title: "Settings",
                    symbol: "gearshape",
                    keywords: ["settings", "preferences", "options"],
                    shortcut: "⌘,",
                    action: { onOpenSettings(nil) }
                )
            )
            let offered = OrbitSettingsView.SectionID.panes(
                offersExtensions: model.browser.core.state.offers(.extensions), showsFeatureFlags: false)
            for (destination, keywords) in settingsPanes {
                let pane = OrbitSettingsView.SectionID.from(destination)
                guard offered.contains(pane) else { continue }
                appendUnique(
                    OrbitPaletteBrowserCommand(
                        id: "cmd-settings-\(pane.rawValue)",
                        title: String(localized: "\(pane.title) Settings"),
                        symbol: pane.symbol,
                        keywords: ["preferences", "options"] + keywords,
                        action: { onOpenSettings(destination) }
                    )
                )
            }
        }

        return list
    }
}
