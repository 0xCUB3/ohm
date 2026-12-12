import Foundation

extension PlatformActionRequested {
    /// Shows the retry notice from a deferred link route.
    @MainActor func apply(to state: CoreState) {
        guard case .showRejectionNotice(let notice) = action,
            case .linkRouteUnavailable = notice.rejection,
            let message = notice.rejection.message
        else { return }
        BrowserNoticeCenter.shared.post(.failure(String(localized: message)))
    }
}
