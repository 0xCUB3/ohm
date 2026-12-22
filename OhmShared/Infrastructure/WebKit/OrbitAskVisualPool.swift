import Foundation

/// The few live pages every Ask visual shares.
///
/// Each page is a process of its own, so a chat full of visuals keeps only the
/// ones on screen live. A visual that leaves the screen hands its page back,
/// and the next one draws in it instead of starting another.
@MainActor
final class OrbitAskVisualPool {
    // MARK: - Static Variables

    static let shared = OrbitAskVisualPool()
    static let limit = 4
    /// How long a page no visual needs is kept for the next one.
    private static let idleTime = Duration.seconds(20)

    // MARK: - Variables

    /// The visuals with a page, least recently shown first.
    private var live: [OrbitAskVisualModel] = []
    private var idle: OrbitAskVisualDocument?
    private var expiry: Task<Void, Never>?

    var liveCount: Int { live.count }
    var hasIdlePage: Bool { idle != nil }

    // MARK: - Actions

    /// A page for `model`, taken from the visual shown longest ago when all are in use.
    func page(for model: OrbitAskVisualModel) -> OrbitAskVisualDocument {
        live.removeAll { $0 === model }
        if live.count >= Self.limit, let oldest = live.first {
            live.removeFirst()
            Task { await oldest.putAway() }
        }
        live.append(model)
        expiry?.cancel()
        defer { idle = nil }
        return idle ?? OrbitAskVisualDocument()
    }

    /// Notes that the person is using `model`, so another gives its page up first.
    func touch(_ model: OrbitAskVisualModel) {
        guard let index = live.firstIndex(where: { $0 === model }) else { return }
        live.append(live.remove(at: index))
    }

    /// Takes back the page `model` drew in.
    func take(_ page: OrbitAskVisualDocument, from model: OrbitAskVisualModel) {
        live.removeAll { $0 === model }
        page.clear()
        guard idle == nil else { return }
        idle = page
        expiry?.cancel()
        expiry = Task {
            try? await Task.sleep(for: Self.idleTime)
            if !Task.isCancelled { idle = nil }
        }
    }
}
