import SwiftUI

/// A tile of the Passwords sidebar: the saved items it holds, and the symbol and color the Passwords app
/// gives it. There is one for each kind of item Ohm can tell apart.
struct OrbitPasswordCategory: Identifiable, Hashable, Sendable {
    // MARK: - Static Variables

    static let all = OrbitPasswordCategory(
        id: "all", title: "All", symbol: "key.fill", tint: .blue, includes: { _ in true })
    static let passkeys = OrbitPasswordCategory(
        id: "passkeys", title: "Passkeys", symbol: "person.badge.key.fill", tint: .green, includes: \.isPasskey)
    static let codes = OrbitPasswordCategory(
        id: "codes", title: "Codes", symbol: "lock.badge.clock.fill", tint: .yellow, includes: \.hasCode)
    static let offered = [all, passkeys, codes]

    // MARK: - Variables

    let id: String
    let title: LocalizedStringResource
    let symbol: String
    let tint: Color
    let includes: @Sendable (VaultListItem) -> Bool

    // MARK: - Actions - Comparing

    static func == (left: OrbitPasswordCategory, right: OrbitPasswordCategory) -> Bool { left.id == right.id }

    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
