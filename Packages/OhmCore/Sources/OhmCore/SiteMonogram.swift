import Foundation

/// Deterministic site monogram and harmonious Ohm-inspired badge palette for tabs and Favorite tiles.
public enum SiteMonogram {
    public struct Badge: Sendable, Equatable, Hashable {
        public let letters: String
        public let badgeHex: UInt32

        public init(letters: String, badgeHex: UInt32) {
            self.letters = letters
            self.badgeHex = badgeHex
        }
    }

    /// Warm, high-contrast Ohm badge colors (terracotta, cobalt, sage, ochre, plum, teal, indigo, bronze).
    private static let palette: [UInt32] = [
        0xC85A3C, // terracotta
        0x3664A8, // warm cobalt
        0x3B7A57, // forest sage
        0xB87D2B, // ochre gold
        0x8F4368, // plum rose
        0x2D7A7E, // deep teal
        0x51549E, // royal indigo
        0x8B5E3C, // warm bronze
    ]

    /// Returns a crisp 1-character uppercase monogram and deterministic warm badge hex color
    /// for a host and page title. The letter and color come from the registrable domain, so
    /// `news.ycombinator.com` gets "Y" and every subdomain of a site shares one badge.
    /// Never uses process-random `String.hashValue`.
    public static func forHost(_ host: String, title: String = "") -> (letters: String, badgeHex: UInt32) {
        let site = PublicSuffix.etldPlusOne(for: host)
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)

        let letterSource = !site.isEmpty ? site : trimmedTitle
        let firstChar = letterSource.first { $0.isLetter || $0.isNumber }
        let letters = firstChar.map { String($0).uppercased() } ?? "O"

        let hashKey = !site.isEmpty ? site : trimmedTitle.lowercased()
        let index = Int(fnv1a32(hashKey) % UInt32(palette.count))
        return (letters, palette[index])
    }

    public static func badge(for host: String, title: String = "") -> Badge {
        let result = forHost(host, title: title)
        return Badge(letters: result.letters, badgeHex: result.badgeHex)
    }

    private static func fnv1a32(_ text: String) -> UInt32 {
        var hash: UInt32 = 2_166_136_261
        for byte in text.utf8 {
            hash ^= UInt32(byte)
            hash &*= 16_777_619
        }
        return hash
    }
}
