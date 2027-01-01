import UIKit

extension OrbitMobileOverviewGridController {
    // MARK: - Actions - Menu

    /// `OrbitMobileTabMenu` for a card, which UIKit has to lift out of the grid with its menu.
    func menu(for tab: TabStateModel, from source: UIView?) -> UIMenu? {
        guard let space = model.browser.shownSpace, !model.selectedSpaceIsLocked else { return nil }
        let actions = OrbitTabMenuActions(tab: tab, space: space, model: model)
        let page = tab.id == model.browser.shownTab?.id ? model.pages.activePage : nil
        let url = tab.surface == .webPage ? page?.live.displayURL ?? tab.url.flatMap(URL.init(string:)) : nil
        return UIMenu(
            children: [
                readerItems(for: page),
                sharingItems(at: url, title: page?.live.title ?? tab.displayTitle, from: source) + [actions.pin],
                url.map { pageItems(for: tab, on: page, at: $0, in: space) } ?? [],
                model.tabMenuItems(for: tab, in: space, offersSplit: model.isWide),
            ].map { items in
                UIMenu(options: .displayInline, children: items.map { Self.element($0, of: actions) })
            })
    }

    /// `item` as UIKit shows it. UIKit keeps an open menu as it was made, so each item asks `actions` again first.
    private static func element(
        _ item: OrbitTabMenuItem, of actions: OrbitTabMenuActions<MobileBrowserRootModel>
    ) -> UIMenuElement {
        let image = UIImage(systemName: item.symbol)
        guard item.children.isEmpty else {
            return UIMenu(title: item.title, image: image, children: item.children.map { element($0, of: actions) })
        }
        var attributes: UIMenuElement.Attributes = item.isDestructive ? .destructive : []
        if !item.isEnabled { attributes.insert(.disabled) }
        return UIAction(title: item.title, image: image, attributes: attributes) { _ in actions.run(item.perform) }
    }

    private func item(
        _ title: String, _ symbol: String, perform: @escaping @MainActor () -> Void
    ) -> OrbitTabMenuItem {
        OrbitTabMenuItem(title: title, symbol: symbol, perform: perform)
    }

    private func readerItems(for page: MobileBrowserPage?) -> [OrbitTabMenuItem] {
        guard let page, page.readerModeState.canToggle else { return [] }
        return [item(String(localized: page.readerModeState.actionTitle), "text.page", perform: page.toggleReaderMode)]
    }

    private func sharingItems(at url: URL?, title: String, from source: UIView?) -> [OrbitTabMenuItem] {
        guard let copied = url.map({ model.browser.core.linkToCopy($0, title: title) }), let link = copied.url else {
            return []
        }
        return [
            item(String(localized: "Share"), "square.and.arrow.up") { [weak self] in
                let sheet = UIActivityViewController(activityItems: [link], applicationActivities: nil)
                sheet.popoverPresentationController?.sourceView = source ?? self?.view
                self?.present(sheet, animated: true)
            },
            item(String(localized: "Copy Link"), "doc.on.doc") { BrowserPageLinkClipboard.copy(copied) },
        ]
    }

    private func pageItems(
        for tab: TabStateModel, on page: MobileBrowserPage?, at url: URL, in space: SpaceModel
    ) -> [OrbitTabMenuItem] {
        var items: [OrbitTabMenuItem] = []
        if let page {
            if !page.readerModeState.isActive { items += translationItems(for: page.translation) }
            items.append(
                // The find bar is the page's, so the page comes back for it.
                item(String(localized: "Find on Page"), "text.page.badge.magnifyingglass") { [model, host] in
                    host.close(to: nil)
                    model.findOnPage()
                })
            if let item = model.websiteModeItem { items.append(item) }
            items.append(
                OrbitTabMenuItem(
                    title: String(localized: "Page Zoom"), symbol: "plus.magnifyingglass",
                    children: [
                        item(String(localized: "Zoom In"), "plus.magnifyingglass") { page.zoomIn() },
                        item(String(localized: "Actual Size"), "1.magnifyingglass") { page.resetZoom() },
                        item(String(localized: "Zoom Out"), "minus.magnifyingglass") { page.zoomOut() },
                    ]))
        }
        if let blocking = SiteContentBlockingSwitch(
            core: model.browser.core, spaceID: space.id, url: page?.live.documentURL ?? url)
        {
            items.append(
                item(blocking.menuTitle, blocking.menuSystemImage) { [model] in
                    Task { await model.toggleAdBlocker(blocking, for: tab.id) }
                })
        }
        if !model.browser.isPrivateBrowsing, OhmAIFeatures.shared.isEnabled {
            items.append(
                item(String(localized: "Ask about Page"), "sparkles") { [model, host] in
                    host.close(to: nil)
                    model.askAboutPage(tabID: tab.id)
                })
        }
        return items
    }

    /// `BrowserTranslationMenuItem` as UIKit's menu shows it.
    private func translationItems(for translation: BrowserPageTranslation) -> [OrbitTabMenuItem] {
        var items: [OrbitTabMenuItem] = []
        if let reason = translation.unavailableReason {
            items.append(OrbitTabMenuItem(title: reason, symbol: "translate", isEnabled: false))
        }
        if translation.isWorking || translation.phase == .translated {
            items.append(
                item(
                    String(localized: translation.actionTitle),
                    translation.isWorking ? "stop.circle" : "arrow.uturn.backward", perform: translation.act))
        }
        return items
            + translation.choices.map { language in
                item(
                    String(localized: "Translate to \(BrowserPageTranslation.name(of: language))"), "translate"
                ) { translation.translate(to: language) }
            }
    }
}
