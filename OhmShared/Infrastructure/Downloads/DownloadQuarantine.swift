import Foundation

struct BrowserDownloadQuarantine {
    // MARK: - Variables

    let sourceLink: BrowserCopiedLink?
    let timestamp: Date
    let agentName: String
    let agentBundleIdentifier: String

    var sourceURL: URL? { sourceLink?.url }

    // MARK: - Initializers

    init(
        sourceLink: BrowserCopiedLink?,
        timestamp: Date = .now,
        agentName: String = ProductIdentity.name,
        agentBundleIdentifier: String =
            Bundle.main.bundleIdentifier ?? ProductIdentity.bundleIdentifier
    ) {
        self.sourceLink = sourceLink
        self.timestamp = timestamp
        self.agentName = agentName
        self.agentBundleIdentifier = agentBundleIdentifier
    }
}
