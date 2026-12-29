import Foundation

/// The platform's side of this device's link preferences.
///
/// The core owns them: the device store keeps them, the core applies every
/// edit and its rules, answers how a link a page's engine asks about opens,
/// forgets a deleted Space in them, and routes a link another app hands a
/// window. This store reads them from the read model and sends the person's
/// changes as intents. Each window keeps one over its core.
@MainActor
final class BrowserLinkPreferenceStore {
    // MARK: - Variables

    private let core: OhmKernel

    /// The preferences as the core last published them.
    var preferences: LinkPreferences {
        guard let preferences = core.state.linkPreferences else {
            preconditionFailure("The core publishes the link preferences when it initializes.")
        }
        return preferences
    }

    // MARK: - Initializers

    /// A store over `core`.
    init(core: OhmKernel) {
        self.core = core
        if core.state.linkPreferences == nil {
            core.state.linkPreferences = try? core.query(GetLinkPreferences())
        }
    }

    /// A store over a memory-only core of its own, as previews and tests
    /// use, which keeps nothing.
    convenience init() {
        self.init(core: OhmKernel())
    }
}
