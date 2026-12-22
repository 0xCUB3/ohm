import SwiftUI

/// The turn a visual belongs to, as far as the visual needs it.
struct OrbitAskVisualHost {
    // MARK: - Variables

    /// Whether the turn is still writing, so an open fence is a visual on its way.
    var isStreaming = false
    /// Puts a follow-up in the message field for the person to read and send.
    var ask: ((String) -> Void)?
    /// Runs the turn again.
    var retry: (() -> Void)?
    /// The video page the turn's times are about.
    var videoPage: () -> URL? = { nil }
}

/// Where a visual saved as a page opens, on a platform that opens files in tabs.
struct OrbitAskVisualTabs {
    var open: ((URL) -> Void)?
}

extension EnvironmentValues {
    @Entry var orbitAskVisualHost = OrbitAskVisualHost()
    @Entry var orbitAskVisualTabs = OrbitAskVisualTabs()
}
