import Foundation

/// Something the person hid on a page, as they would name it: the words it
/// shows, or else what kind of thing it is, as the page's cosmetic bridge
/// finds it in the document.
struct BrowserHiddenElement: Decodable, Equatable, Sendable {
    // MARK: - Types

    /// What kind of thing the bridge found.
    struct Kind: Hashable, Decodable, Sendable {
        // MARK: - Static Variables

        static let section = Kind(name: "section", title: "Section", symbol: "rectangle.dashed")
        static let all: [Kind] = [
            section,
            Kind(name: "image", title: "Image", symbol: "photo"),
            Kind(name: "video", title: "Video", symbol: "play.rectangle"),
            Kind(name: "frame", title: "Embedded Content", symbol: "macwindow"),
            Kind(name: "button", title: "Button", symbol: "button.horizontal"),
            Kind(name: "link", title: "Link", symbol: "link"),
            Kind(name: "form", title: "Form", symbol: "list.bullet.rectangle"),
            Kind(name: "menu", title: "Menu", symbol: "list.bullet"),
            Kind(name: "header", title: "Header", symbol: "rectangle.topthird.inset.filled"),
            Kind(name: "footer", title: "Footer", symbol: "rectangle.bottomthird.inset.filled"),
            Kind(name: "sidebar", title: "Sidebar", symbol: "sidebar.right"),
            Kind(name: "dialog", title: "Dialog", symbol: "rectangle.center.inset.filled"),
        ]

        // MARK: - Variables

        /// The bridge's name for the kind.
        let name: String
        let title: LocalizedStringResource
        let symbol: String

        // MARK: - Initializers

        private init(name: String, title: LocalizedStringResource, symbol: String) {
            self.name = name
            self.title = title
            self.symbol = symbol
        }

        init(from decoder: any Decoder) throws {
            let name = try decoder.singleValueContainer().decode(String.self)
            self = Self.all.first { $0.name == name } ?? .section
        }

        static func == (lhs: Kind, rhs: Kind) -> Bool { lhs.name == rhs.name }

        func hash(into hasher: inout Hasher) { hasher.combine(name) }
    }

    // MARK: - Variables

    let kind: Kind
    let words: String

    /// What the person reads as its name.
    var title: String { words.isEmpty ? String(localized: kind.title) : words }
}
