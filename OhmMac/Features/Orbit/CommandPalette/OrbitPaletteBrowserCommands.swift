import Foundation
import SwiftUI

// MARK: - Types

/// A browser action shared by the Command Bar and the Universal New Tab omnibox.
struct OrbitPaletteBrowserCommand: Identifiable {
    // MARK: - Variables

    let id: String
    let title: String
    let symbol: String
    let keywords: [String]
    var shortcut: String? = nil
    var isOn: Bool = false
    let action: @MainActor () -> Void
}

/// Single source of truth for `>` browser commands across Command Bar surfaces,
/// derived directly from `BrowserMacCommand.all` plus palette-only actions.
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
        if needle.isEmpty {
            return allowAllWhenEmpty ? commands : []
        }
        return
            commands
            .compactMap { command -> (score: Int, command: OrbitPaletteBrowserCommand)? in
                let titleLower = command.title.lowercased()
                if titleLower.hasPrefix(needle) { return (0, command) }
                if titleLower.contains(needle) { return (1, command) }
                if command.keywords.contains(where: { $0.contains(needle) }) {
                    return (2, command)
                }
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
            let normalizedTitle = command.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard seenIDs.insert(command.id).inserted,
                seenTitles.insert(normalizedTitle).inserted
            else { return }
            list.append(command)
        }

        // Derive available menu commands directly from the shared Mac command registry.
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
            var keywords: [String] = []
            if let searchTerms = command.searchTerms {
                keywords.append(String(localized: searchTerms).lowercased())
            }
            if command.kind == .toggleSidebar {
                keywords.append("topbar layout sidebar")
            } else if command.kind == .copyPageLink {
                keywords.append("clean link copy url super copy")
            } else if command.kind == .toggleContentBlocking {
                keywords.append("adblock ad blocker shield ads pause resume")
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

        // Palette-only: active tab mute toggle when a media session exists.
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

        // Palette-only: engine switching for the active page and site.
        if let page = activeWebPage, !page.corePage.otherEngines.isEmpty {
            let siteOrigin = page.corePage.currentSiteOrigin
            let isPrivate = page.corePage.isInPrivateWorkspace
            for otherEngine in page.corePage.otherEngines {
                let engineName = String(localized: otherEngine.title)
                let engineKeyword = engineName.lowercased()
                appendUnique(
                    OrbitPaletteBrowserCommand(
                        id: "cmd-switch-engine-page-\(otherEngine.name)",
                        title: "Open Page in \(engineName)",
                        symbol: "arrow.triangle.2.circlepath",
                        keywords: ["engine", "switch engine", "tab", "page", "webkit", "chromium", engineKeyword],
                        action: { page.corePage.move(to: otherEngine) }
                    )
                )
                if let siteOrigin {
                    let siteName = siteOrigin.shortDisplayName
                    appendUnique(
                        OrbitPaletteBrowserCommand(
                            id: "cmd-switch-engine-site-\(otherEngine.name)",
                            title: isPrivate
                                ? "Use \(engineName) for \(siteName) This Session"
                                : "Always Open \(siteName) in \(engineName)",
                            symbol: "globe",
                            keywords: [
                                "engine", "switch engine", "site", "always", "webkit", "chromium",
                                engineKeyword, siteName.lowercased(),
                            ],
                            action: { page.corePage.openCurrentSite(on: otherEngine) }
                        )
                    )
                }
            }
            if let rule = page.corePage.savedSiteEngineRule {
                let siteName = rule.origin.shortDisplayName
                appendUnique(
                    OrbitPaletteBrowserCommand(
                        id: "cmd-forget-engine-site",
                        title: "Use Default Engine for \(siteName)",
                        symbol: "arrow.uturn.backward",
                        keywords: [
                            "engine", "default engine", "reset", "site", "webkit", "chromium", siteName.lowercased(),
                        ],
                        action: { page.corePage.forgetSavedSiteEngineRule() }
                    )
                )
            }
        }

        // Palette-only: switching to other unlocked Spaces.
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

        // Palette-only: open Settings.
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
