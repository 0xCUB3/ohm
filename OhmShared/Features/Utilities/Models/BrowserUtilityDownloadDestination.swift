import Foundation

/// Where a finished download can go from its row.
struct BrowserUtilityDownloadDestination: Hashable, Identifiable, Sendable {
    // MARK: - Static Variables

    static let quickLook = BrowserUtilityDownloadDestination(
        name: "quickLook", title: "Quick Look", symbol: "eye",
        delivery: { opener, fileURL in opener.previewFile(fileURL) })
    static let share = BrowserUtilityDownloadDestination(
        name: "share", title: "Share…", symbol: "square.and.arrow.up",
        delivery: { opener, fileURL in opener.shareFile(fileURL) })
    static let files = BrowserUtilityDownloadDestination(
        name: "files", title: "Save to Files…", symbol: "folder.badge.plus",
        delivery: { opener, fileURL in opener.saveFileToFiles(fileURL) })

    // MARK: - Variables

    let name: String
    let title: LocalizedStringResource
    let symbol: String

    /// Each destination hands the file to a different part of the system,
    /// which the shell's opener reaches.
    private let delivery: @MainActor @Sendable (any BrowserFileDestinationOpener, URL) -> Void

    var id: String { name }

    // MARK: - Initializers

    private init(
        name: String, title: LocalizedStringResource, symbol: String,
        delivery: @escaping @MainActor @Sendable (any BrowserFileDestinationOpener, URL) -> Void
    ) {
        self.name = name
        self.title = title
        self.symbol = symbol
        self.delivery = delivery
    }

    // MARK: - Actions - Sending

    /// Hands the file at `fileURL` to this destination through `opener`.
    @MainActor func send(_ fileURL: URL, to opener: some BrowserFileDestinationOpener) {
        delivery(opener, fileURL)
    }

    // MARK: - Actions - Identity

    static func == (lhs: BrowserUtilityDownloadDestination, rhs: BrowserUtilityDownloadDestination) -> Bool {
        lhs.name == rhs.name
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(name)
    }
}
