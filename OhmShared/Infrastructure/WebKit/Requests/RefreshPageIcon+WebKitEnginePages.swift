import Foundation

extension RefreshPageIcon {
    /// Ohm fetches its WebKit pages' icons itself.
    @MainActor func answer(on pages: WebKitEnginePages) -> Answer {
        false
    }
}
