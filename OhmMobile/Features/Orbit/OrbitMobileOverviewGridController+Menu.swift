import UIKit

extension OrbitMobileOverviewGridController {
    // MARK: - Actions - Menu

    /// `OrbitMobileTabMenu` for a card, which UIKit has to lift out of the grid with its menu.
    func menu(for tab: TabStateModel, from source: UIView?) -> UIMenu? {
        guard let space = model.browser.shownSpace, !model.selectedSpaceIsLocked else { return nil }
        let page = tab.id == model.browser.shownTab?.id ? model.pages.activePage : nil
        let url = tab.surface == .webPage ? page?.live.displayURL ?? tab.url.flatMap(URL.init(string:)) : nil
        return UIMenu(
            children: [
                readerItems(for: page),
                sharingItems(at: url, title: page?.live.title ?? tab.displayTitle, from: source)
                    + [element(OrbitTabMenuActions(tab: tab, space: space, model: model).pin)],
                url.map { pageItems(for: tab, on: page, at: $0, in: space) } ?? [],
                model.tabMenuItems(for: tab, in: space, offersSplit: model.isWide).map(element),
            ].map { UIMenu(options: .displayInline, children: $0) })
    }

    private func item(
        _ title: String, _ symbol: String, attributes: UIMenuElement.Attributes = [], perform: @escaping () -> Void
    ) -> UIAction {
        UIAction(title: title, image: UIImage(systemName: symbol), attributes: attributes) { _ in perform() }
    }

    private func element(_ item: OrbitTabMenuItem) -> UIMenuElement {
        guard item.children.isEmpty else {
            return UIMenu(
                title: item.title, image: UIImage(systemName: item.symbol), children: item.children.map(element))
        }
        return self.item(
            item.title, item.symbol, attributes: item.isDestructive ? .destructive : [], perform: item.perform)
    }

    private func readerItems(for page: MobileBrowserPage?) -> [UIMenuElement] {
        guard let page, page.readerModeState.canToggle else { return [] }
        return [item(String(localized: page.readerModeState.actionTitle), "text.page", perform: page.toggleReaderMode)]
    }

    private func sharingItems(at url: URL?, title: String, from source: UIView?) -> [UIMenuElement] {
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
    ) -> [UIMenuElement] {
        var items: [UIMenuElement] = []
        if let page {
            if !page.readerModeState.isActive { items += translationItems(for: page.translation) }
            items.append(
                // The find bar is the page's, so the page comes back for it.
                item(String(localized: "Find on Page"), "text.page.badge.magnifyingglass") { [model] in
                    model.overview.close()
                    model.findOnPage()
                })
            items.append(
                UIMenu(
                    title: String(localized: "Page Zoom"), image: UIImage(systemName: "plus.magnifyingglass"),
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
                item(String(localized: "Ask about Page"), "sparkles") { [model] in
                    model.overview.close()
                    model.askAboutPage(tabID: tab.id)
                })
        }
        return items
    }

    /// `BrowserTranslationMenuItem` as UIKit's menu shows it.
    private func translationItems(for translation: BrowserPageTranslation) -> [UIMenuElement] {
        var items: [UIMenuElement] = []
        if let reason = translation.unavailableReason {
            items.append(item(reason, "translate", attributes: .disabled) {})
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
