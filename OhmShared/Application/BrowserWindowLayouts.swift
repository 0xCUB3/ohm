import Foundation

/// Every window's sidebar layout on this device, kept in `defaults`, or in
/// memory without them.
///
/// The set limits itself: every unrestored iOS scene comes back under a fresh
/// window identity, so each force-quit would otherwise leave a record behind.
/// Sixteen is comfortably more windows than iPadOS shows at once, and the
/// window used longest ago is forgotten first.
@MainActor
final class BrowserWindowLayouts {
    // MARK: - Variables

    static let maximumCount = 16
    private static let key = "ohm.windowLayouts.v1"

    private let defaults: UserDefaults?
    /// Oldest use first.
    private var layouts: [BrowserWindowState]

    // MARK: - Initializers

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        layouts =
            defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([BrowserWindowState].self, from: $0) }
            ?? []
    }

    // MARK: - Actions - Layouts

    func layout(for id: UUID) -> BrowserWindowState? {
        layouts.first { $0.id == id }
    }

    /// Stores one window's layout as the most recently used.
    func save(_ layout: BrowserWindowState) {
        layouts.removeAll { $0.id == layout.id }
        layouts.append(layout)
        if layouts.count > Self.maximumCount { layouts.removeFirst(layouts.count - Self.maximumCount) }
        write()
    }

    func remove(id: UUID) {
        guard layouts.contains(where: { $0.id == id }) else { return }
        layouts.removeAll { $0.id == id }
        write()
    }

    private func write() {
        guard let defaults, let data = try? JSONEncoder().encode(layouts) else { return }
        defaults.set(data, forKey: Self.key)
    }
}
