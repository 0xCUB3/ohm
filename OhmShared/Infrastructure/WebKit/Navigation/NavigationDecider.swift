import Foundation
import WebKit

@MainActor
final class BrowserNavigationDecider {
    func decision(
        for action: WKNavigationAction,
        isAppInitiated: Bool = false
    ) -> BrowserNavigationDecision {
        BrowserNavigationDecision.classify(
            url: action.request.url,
            hasTargetFrame: action.targetFrame != nil,
            shouldPerformDownload: action.shouldPerformDownload,
            isAppInitiated: isAppInitiated,
            navigationType: action.navigationType
        )
    }

    nonisolated static func decidePolicy(
        canShowMIMEType: Bool,
        response: URLResponse? = nil,
        isForMainFrame: Bool = true
    ) -> WKNavigationResponsePolicy {
        switch BrowserNavigationResponseIntent.classify(
            canShowMIMEType: canShowMIMEType,
            response: response,
            isForMainFrame: isForMainFrame
        ) {
        case .display:
            .allow
        case .download:
            .download
        }
    }
}
