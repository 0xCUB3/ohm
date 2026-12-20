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
    let action: @MainActor () -> Void
}

/// Single source of truth for `>` browser commands across Command Bar surfaces.
enum OrbitPaletteBrowserCommands {
    // MARK: - Actions - Matching

    @MainActor
    static func matched(
        query: String,
        allowAllWhenEmpty: Bool,
        model: BrowserRootModel,
        activeWebPage: BrowserPage?,
        onToggleSidebar: (() -> Void)? = nil,
        onOpenSettings: ((BrowserSettingsDestination?) -> Void)? = nil
    ) -> [OrbitPaletteBrowserCommand] {
        let commands = allCommands(
            model: model,
            activeWebPage: activeWebPage,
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
                if command.keywords.contains(where: { $0.contains(needle) || needle.contains($0) }) {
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
        onToggleSidebar: (() -> Void)?,
        onOpenSettings: ((BrowserSettingsDestination?) -> Void)?
    ) -> [OrbitPaletteBrowserCommand] {
        var list: [OrbitPaletteBrowserCommand] = []
        let space = model.browser.shownSpace
        let actions = model.commandActions(windows: nil, layoutDirection: .leftToRight)

        if let page = activeWebPage, page.live.documentURL != nil {
            list.append(
                OrbitPaletteBrowserCommand(
                    id: "cmd-copy-clean-link",
                    title: "Copy Clean Link",
                    symbol: "link",
                    keywords: ["copy link", "clean link", "copy url", "share link", "super copy"],
                    action: { [model] in copyCleanLink(of: page, chrome: model.chrome) }
                ))
            list.append(
                OrbitPaletteBrowserCommand(
                    id: "cmd-reader-focus",
                    title: "Toggle Reader Focus",
                    symbol: "text.alignleft",
                    keywords: ["reader", "reader focus", "focus", "reading"],
                    action: { [model] in
                        NotificationCenter.default.post(
                            name: .orbitToggleReaderFocus,
                            object: model.windowID
                        )
                    }
                ))
        }

        if let assignment = model.browser.shownTabAssignment,
            let session = model.pages.mediaSession(matching: assignment)
        {
            let isMuted = session.isMuted
            list.append(
                OrbitPaletteBrowserCommand(
                    id: "cmd-mute-tab",
                    title: isMuted ? "Unmute Tab" : "Mute Tab",
                    symbol: isMuted ? "speaker.wave.2" : "speaker.slash",
                    keywords: ["mute tab", "unmute", "silence"],
                    action: { [model] in model.pages.setMuted(!isMuted, matching: assignment) }
                ))
        }

        if let tab = model.browser.shownTab, !tab.isStartPage {
            let isPinned = tab.placement == .pinned
            list.append(
                OrbitPaletteBrowserCommand(
                    id: "cmd-pin-tab",
                    title: isPinned ? "Unpin Tab" : "Pin Tab",
                    symbol: isPinned ? "pin.slash" : "pin",
                    keywords: ["pin tab", "unpin", "favorite"],
                    action: { actions.toggleSelectedTabPinned() }
                ))
        }

        if actions.canPerform(.reopenClosedTab) {
            list.append(
                OrbitPaletteBrowserCommand(
                    id: "cmd-reopen-closed-tab",
                    title: "Reopen Closed Tab",
                    symbol: "arrow.uturn.backward",
                    keywords: ["reopen", "reopen tab", "undo close", "closed tab"],
                    action: { actions.reopenClosedTab() }
                ))
        }

        if let space, let pageURL = activeWebPage?.live.documentURL,
            let adBlockAction = OrbitAdBlockAction(core: model.browser.core, spaceID: space.id, url: pageURL)
        {
            list.append(
                OrbitPaletteBrowserCommand(
                    id: "cmd-adblock-site",
                    title: adBlockAction.title,
                    symbol: adBlockAction.systemImage,
                    keywords: ["adblock", "ad blocker", "pause", "resume", "shield", "ads"],
                    action: { [model] in
                        adBlockAction.perform(core: model.browser.core, pages: model.pages, targetPage: activeWebPage)
                    }
                ))
        }

        list.append(
            OrbitPaletteBrowserCommand(
                id: "cmd-toggle-sidebar",
                title: "Toggle Sidebar / Topbar",
                symbol: "sidebar.left",
                keywords: ["sidebar", "topbar", "layout", "toggle sidebar"],
                action: {
                    if let onToggleSidebar {
                        onToggleSidebar()
                    } else {
                        actions.toggleSidebar()
                    }
                }
            ))

        if actions.canPerform(.splitWithNextTab) {
            list.append(
                OrbitPaletteBrowserCommand(
                    id: "cmd-new-split",
                    title: "New Split Pane",
                    symbol: "rectangle.split.2x1",
                    keywords: ["split", "split pane", "new split", "side by side"],
                    action: { actions.splitWithNextTab() }
                ))
        }

        if let page = activeWebPage, !page.corePage.otherEngines.isEmpty {
            let siteOrigin = page.corePage.currentSiteOrigin
            let isPrivate = page.corePage.isInPrivateWorkspace
            for otherEngine in page.corePage.otherEngines {
                let engineName = String(localized: otherEngine.title)
                let engineKeyword = engineName.lowercased()
                list.append(
                    OrbitPaletteBrowserCommand(
                        id: "cmd-switch-engine-page-\(otherEngine.name)",
                        title: "Open Page in \(engineName)",
                        symbol: "arrow.triangle.2.circlepath",
                        keywords: ["engine", "switch engine", "tab", "page", "webkit", "chromium", engineKeyword],
                        action: { page.corePage.move(to: otherEngine) }
                    ))
                if let siteOrigin {
                    let siteName = siteOrigin.shortDisplayName
                    list.append(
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
                        ))
                }
            }
            if let rule = page.corePage.savedSiteEngineRule {
                let siteName = rule.origin.shortDisplayName
                list.append(
                    OrbitPaletteBrowserCommand(
                        id: "cmd-forget-engine-site",
                        title: "Use Default Engine for \(siteName)",
                        symbol: "arrow.uturn.backward",
                        keywords: [
                            "engine", "default engine", "reset", "site", "webkit", "chromium", siteName.lowercased(),
                        ],
                        action: { page.corePage.forgetSavedSiteEngineRule() }
                    ))
            }
        }

        if let onOpenSettings {
            list.append(
                OrbitPaletteBrowserCommand(
                    id: "cmd-settings",
                    title: "Settings",
                    symbol: "gearshape",
                    keywords: ["settings", "preferences", "options", "extensions", "devices"],
                    action: { onOpenSettings(nil) }
                ))
        }

        return list
    }

    // MARK: - Actions - Helpers

    @MainActor
    private static func copyCleanLink(of page: BrowserPage, chrome: BrowserChromeState) {
        let original = page.live.documentURL
        let cleaned = page.linkToCopy?.url
        guard page.copyPageLink() else {
            chrome.showNotice(.failure("Couldn’t copy this page’s link."))
            return
        }
        let removed = removedParameterCount(from: original, to: cleaned)
        let message =
            switch removed {
            case 0: "Copied clean link"
            case 1: "Copied clean link · 1 tracker removed"
            default: "Copied clean link · \(removed) trackers removed"
            }
        chrome.showNotice(BrowserNotice(message: message, systemImage: "link"))
    }

    private static func removedParameterCount(from original: URL?, to cleaned: URL?) -> Int {
        guard let original, let cleaned, original.host() == cleaned.host() else { return 0 }
        let before = URLComponents(url: original, resolvingAgainstBaseURL: false)?.queryItems?.count ?? 0
        let after = URLComponents(url: cleaned, resolvingAgainstBaseURL: false)?.queryItems?.count ?? 0
        return max(0, before - after)
    }
}
