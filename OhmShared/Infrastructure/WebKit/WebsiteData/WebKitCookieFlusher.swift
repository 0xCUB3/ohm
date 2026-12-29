import Foundation
import WebKit

/// Writes a persistent store's cookies to disk soon after they change. WebKit
/// holds a change in memory for over ten seconds, so a crash in that window
/// would bring back a sign-in token the site already replaced.
@MainActor
final class WebKitCookieFlusher: NSObject, WKHTTPCookieStoreObserver {
    // MARK: - Static Variables

    private static let delay: Duration = .seconds(1)

    // MARK: - Variables

    private let store: WKWebsiteDataStore
    private var pending: Task<Void, Never>?

    // MARK: - Initializers

    init(store: WKWebsiteDataStore) {
        self.store = store
        super.init()
        store.httpCookieStore.add(self)
    }

    isolated deinit {
        pending?.cancel()
        store.httpCookieStore.remove(self)
    }

    // MARK: - Actions - Observing

    /// WebKit stops reporting changes once its networking process restarts,
    /// and says nothing when it does. Adding the observer again resumes them.
    func resume() {
        store.httpCookieStore.remove(self)
        store.httpCookieStore.add(self)
    }

    // MARK: - Actions - Flushing

    /// The first change starts the delay and later ones join its flush, so a
    /// page that keeps setting cookies cannot put the flush off.
    func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        guard pending == nil else { return }
        pending = Task { [weak self] in
            do { try await Task.sleep(for: Self.delay) } catch { return }
            guard let self else { return }
            // A change during the flush may miss it, so it starts another.
            pending = nil
            await BrowserWebsiteDataStore.flushCookies(in: store)
        }
    }
}
