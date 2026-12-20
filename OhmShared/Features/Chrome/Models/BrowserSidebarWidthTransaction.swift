import CoreGraphics

/// Keeps resize updates local until the interaction commits.
struct BrowserSidebarWidthTransaction: Equatable {
    // MARK: - Variables

    private(set) var width: CGFloat
    private(set) var persistedWidth: CGFloat

    // MARK: - Initializers

    init(persistedWidth: CGFloat) {
        let width = BrowserChromeLayout.clampedSidebarWidth(persistedWidth)
        self.width = width
        self.persistedWidth = width
    }

    // MARK: - Mutators

    mutating func resize(to proposedWidth: CGFloat) {
        width = BrowserChromeLayout.clampedSidebarWidth(proposedWidth)
    }

    mutating func commit() -> CGFloat? {
        guard width != persistedWidth else { return nil }
        persistedWidth = width
        return width
    }

    mutating func restore(persistedWidth: CGFloat) {
        let width = BrowserChromeLayout.clampedSidebarWidth(persistedWidth)
        self.width = width
        self.persistedWidth = width
    }
}
