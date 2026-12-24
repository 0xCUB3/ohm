import Foundation

/// Something an exporting app sent that a vault can't hold. An item with nothing else in it isn't
/// imported; an item with a login or passkey beside it is, without this part.
public struct CXFOmission: Hashable, Comparable, Sendable, Identifiable {
    // MARK: - Static Variables

    public static let wifiNetwork = CXFOmission(
        order: 0, id: "wifi", title: "Wi-Fi networks", counted: { "\($0) Wi-Fi" })
    public static let noWebsite = CXFOmission(
        order: 1, id: "noWebsite", title: "No website", counted: { "\($0) without a website" })
    public static let noPassword = CXFOmission(
        order: 2, id: "noPassword", title: "No password", counted: { "\($0) without a password" })
    public static let unsupportedPasskey = CXFOmission(
        order: 3, id: "unsupportedPasskey", title: "Unsupported passkey type",
        counted: { "\($0) with an unsupported passkey" })
    public static let unsupportedCode = CXFOmission(
        order: 4, id: "unsupportedCode", title: "Unsupported verification code",
        counted: { "\($0) with an unsupported verification code" })
    public static let extraCode = CXFOmission(
        order: 5, id: "extraCode", title: "Second verification code",
        counted: { "\($0) with a second verification code" })
    public static let otherKind = CXFOmission(
        order: 6, id: "otherKind", title: "Cards, IDs, keys and custom fields", counted: { "\($0) of another kind" })
    public static let noteOnly = CXFOmission(
        order: 7, id: "noteOnly", title: "Notes without a password", counted: { "\($0) with only a note" })
    public static let longNotes = CXFOmission(
        order: 8, id: "longNotes", title: "End of a very long note", counted: { "\($0) with a very long note" })
    public static let extraWebsites = CXFOmission(
        order: 9, id: "extraWebsites", title: "More than 25 websites", counted: { "\($0) with more than 25 websites" })
    public static let passkeyData = CXFOmission(
        order: 10, id: "passkeyData", title: "Extra data stored with a passkey",
        counted: { "\($0) with extra passkey data" })

    // MARK: - Variables

    private let order: Int
    public let id: String
    public let title: LocalizedStringResource
    /// How many items it kept out, as part of a sentence.
    public let counted: @Sendable (Int) -> LocalizedStringResource

    // MARK: - Initializers

    private init(
        order: Int, id: String, title: LocalizedStringResource,
        counted: @escaping @Sendable (Int) -> LocalizedStringResource
    ) {
        self.order = order
        self.id = id
        self.title = title
        self.counted = counted
    }

    // MARK: - Actions - Comparing

    public static func == (lhs: CXFOmission, rhs: CXFOmission) -> Bool { lhs.id == rhs.id }

    public static func < (lhs: CXFOmission, rhs: CXFOmission) -> Bool { lhs.order < rhs.order }

    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
