import Observation
import WebKit

/// Find on Page through the system's own find bar, which searches, counts and
/// highlights in WebKit.
@Observable
@MainActor
final class MobilePageFind {
    // MARK: - Static Variables

    /// How often to look for the bar once it is up. UIKit tells only the web
    /// view that owns the bar when the person closes it.
    private static let watchInterval: Duration = .milliseconds(150)

    // MARK: - Variables

    private(set) var isPresented = false
    @ObservationIgnored private weak var webView: WKWebView?
    @ObservationIgnored private var watch: Task<Void, Never>?

    private var interaction: UIFindInteraction? { webView?.findInteraction }

    /// Whether there is something to find again.
    var canFindAgain: Bool { interaction?.searchText?.isEmpty == false }

    // MARK: - Initializers

    init(webView: WKWebView) {
        self.webView = webView
        webView.isFindInteractionEnabled = true
    }

    // MARK: - Actions

    /// Brings the bar up, looking for `text` when given.
    func present(searchingFor text: String? = nil) {
        guard let webView, webView.url != nil, let interaction else { return }
        if let text { interaction.searchText = text }
        isPresented = true
        watch?.cancel()
        watch = Task { [weak self] in
            // The keyboard another field held has to leave before the bar can
            // take it.
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            interaction.presentFindNavigator(showingReplace: false)
            repeat {
                try? await Task.sleep(for: Self.watchInterval)
                guard !Task.isCancelled else { return }
            } while interaction.isFindNavigatorVisible
            self?.isPresented = false
        }
    }

    func findAgain(_ direction: BrowserFindDirection) {
        guard canFindAgain, let interaction else { return }
        guard isPresented else {
            present()
            return
        }
        if direction == .backward { interaction.findPrevious() } else { interaction.findNext() }
    }

    func dismiss() {
        watch?.cancel()
        interaction?.dismissFindNavigator()
        isPresented = false
    }
}
