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
    let action: @MainActor () -> Void
}

/// Catalog of `>` browser commands derived from `ShortcutCommand.all` plus palette-only actions.
enum OrbitPaletteBrowserCommands {
    // MARK: - Static Variables

    private static let windowCommandKinds: Set<ShortcutCommand.Kinds> = [
        .newWindow, .newBlankWindow, .newPrivateWindow, .newQuickWindow, .openPageInPrivateWindow,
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
        onToggleSidebar: (() -> Void)? = nil,
        onOpenSettings: ((BrowserSettingsDestination?) -> Void)? = nil
    ) -> [OrbitPaletteBrowserCommand] {
        let commands = allCommands(
            model: model,
            activeWebPage: activeWebPage,
            windows: windows,
            layoutDirection: layoutDirection,
            onToggleSidebar: onToggleSidebar,
            onOpenSettings: onOpenSettings
        )
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return allowAllWhenEmpty ? commands : [] }

        return commands.compactMap { command -> (score: Int, command: OrbitPaletteBrowserCommand)? in
            let titleLower = command.title.lowercased()
            if titleLower.hasPrefix(needle) { return (0, command) }
            if titleLower.contains(needle) { return (1, command) }
            if command.keywords.contains(where: { $0.contains(needle) }) { return (2, command) }
            return nil
        }
        .sorted { $0.score < $1.score }
        .map(\.command)
    }

    // MARK: - Actions - Catalog

    @MainActor
    private static func allCommands(
        model: BrowserRootModel,
        activeWebPage: BrowserPage?,
        windows: BrowserMacWindows?,
        layoutDirection: LayoutDirection,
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

        if let page = activeWebPage, !page.corePage.otherEngines.isEmpty {
            let siteOrigin = page.corePage.currentSiteOrigin
            let isPrivate = page.corePage.isInPrivateWorkspace
            for other in page.corePage.otherEngines {
                let engineName = String(localized: other.title)
                let engineKey = engineName.lowercased()
                appendUnique(
                    OrbitPaletteBrowserCommand(
                        id: "cmd-switch-engine-page-\(other.name)",
                        title: "Open Page in \(engineName)",
                        symbol: "arrow.triangle.2.circlepath",
                        keywords: ["engine", "switch engine", "tab", "page", "webkit", "chromium", engineKey],
                        action: { page.corePage.move(to: other) }
                    )
                )
                if let siteOrigin {
                    let site = siteOrigin.shortDisplayName
                    appendUnique(
                        OrbitPaletteBrowserCommand(
                            id: "cmd-switch-engine-site-\(other.name)",
                            title: isPrivate
                                ? "Use \(engineName) for \(site) This Session"
                                : "Always Open \(site) in \(engineName)",
                            symbol: "globe",
                            keywords: [
                                "engine", "switch engine", "site", "always", "webkit", "chromium",
                                engineKey, site.lowercased(),
                            ],
                            action: { page.corePage.openCurrentSite(on: other) }
                        )
                    )
                }
            }
            if let rule = page.corePage.savedSiteEngineRule {
                let site = rule.origin.shortDisplayName
                appendUnique(
                    OrbitPaletteBrowserCommand(
                        id: "cmd-forget-engine-site",
                        title: "Use Default Engine for \(site)",
                        symbol: "arrow.uturn.backward",
                        keywords: [
                            "engine", "default engine", "reset", "site", "webkit", "chromium", site.lowercased(),
                        ],
                        action: { page.corePage.forgetSavedSiteEngineRule() }
                    )
                )
            }
        }

        let currentSpaceID = model.browser.shownSpace?.id
        for candidate in model.browser.spaceModels
        where candidate.id != currentSpaceID && !model.spaceAccess.isLocked(candidate) {
            let spaceID = candidate.id
            let name = candidate.settings.name
            appendUnique(
                OrbitPaletteBrowserCommand(
                    id: "cmd-switch-space-\(spaceID.uuidString)",
                    title: String(localized: "Switch to \(name)"),
                    symbol: "square.stack",
                    keywords: ["space", "switch space", name.lowercased()],
                    action: { actions.selectSpace(spaceID) }
                )
            )
        }

        if let onOpenSettings {
            appendUnique(
                OrbitPaletteBrowserCommand(
                    id: "cmd-settings",
                    title: "Settings",
                    symbol: "gearshape",
                    keywords: ["settings", "preferences", "options", "extensions", "devices"],
                    action: { onOpenSettings(nil) }
                )
            )
        }

        return list
    }
}
