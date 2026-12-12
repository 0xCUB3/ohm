import Foundation

extension WebsiteDataRead {
    /// A website data reading's end changes no model: `OhmKernel.readWebsiteData`
    /// hears it.
    @MainActor func apply(to state: CoreState) {}

    @MainActor func apply(to core: OhmKernel, in batch: inout CoreChangeBatch) {
        batch.websiteDataRead.append(self)
    }
}
