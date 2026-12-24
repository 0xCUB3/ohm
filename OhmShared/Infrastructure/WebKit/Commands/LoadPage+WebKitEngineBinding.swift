import Foundation

extension LoadPage {
    /// A page the core asked to load the address of a window its document
    /// asked for, which the core kept in the page, loads the window's own
    /// request, as its document made it. The entry the load commits takes
    /// the core's `entryID` when it names one.
    @MainActor func perform(on binding: WebKitEngineBinding) {
        guard let address = URL(address: url), let page = binding.page(pageID) else { return }
        let request =
            binding.offers.values.first(where: { $0.sourcePageID == pageID && $0.request.url == address })?.request
            ?? URLRequest(url: address)
        let startLoad: @MainActor () -> Void = { [weak page] in
            guard let page else { return }
            page.engine.history.expectEntry(entryID)
            page.load(request)
        }
        if !page.isPrivate, let restore = binding.pendingSessionRestores[page.profileID] {
            Task { @MainActor in
                await restore.value
                startLoad()
            }
        } else {
            startLoad()
        }
    }
}
