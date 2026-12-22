import UIKit

// MARK: - Types

/// Where a press on a link is.
enum MobileLinkPressPhase: String, Decodable {
    case began
    /// The press lasted long enough to open Peek.
    case held
    case ended
    case cancelled
}

struct MobileLinkActivationEvent {
    // MARK: - Types

    private struct WirePayload: Decodable {
        let phase: MobileLinkPressPhase
        let pressID: String
        let href: String?
        let minX: Double?
        let minY: Double?
        let width: Double?
        let height: Double?
    }

    // MARK: - Variables

    let phase: MobileLinkPressPhase
    let pressID: String
    let destinationURL: URL?
    let normalizedSourceRect: CGRect?

    // MARK: - Initializers

    init?(body: Any) {
        guard JSONSerialization.isValidJSONObject(body),
            let data = try? JSONSerialization.data(withJSONObject: body),
            let payload = try? JSONDecoder().decode(WirePayload.self, from: data)
        else { return nil }

        phase = payload.phase
        pressID = payload.pressID
        destinationURL = payload.href.flatMap(URL.init(string:))
        if let minX = payload.minX,
            let minY = payload.minY,
            let width = payload.width,
            let height = payload.height
        {
            normalizedSourceRect = CGRect(x: minX, y: minY, width: width, height: height)
        } else {
            normalizedSourceRect = nil
        }
    }

    // MARK: - Actions - Peek

    /// The Peek holding this press on a link opens, from the page described
    /// by `context`.
    func peekRequest(context: BrowserPageNavigationContext?) -> BrowserPeekRequest? {
        guard let destinationURL, ExternalWebLink.accepts(destinationURL), let context else { return nil }
        return BrowserPeekRequest(
            url: destinationURL,
            sourceTabID: context.tabID,
            sourceTitle: context.title,
            spaceAssignment: context.assignment,
            trigger: .longPress
        )
    }
}
