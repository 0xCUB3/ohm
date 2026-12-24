import CryptoKit
import Foundation

/// What a Mac and a device that asks to link say to each other, over the
/// channel they opened with no secret, until both people's screens agreed.
public enum LinkRequestMessage: Codable, Sendable, Equatable {
    /// The device binds itself to a nonce before it sees the Mac's.
    case commitment(Data)
    case hostNonce(Data)
    case deviceNonce(Data)
    /// The person confirmed the number on the device.
    case confirmed
    /// The Mac keeps the device: the person confirmed the number on both.
    case linked
    /// The device keeps the Mac, and calls may follow.
    case ready
    case refused(LinkRefusal)
}

/// Why a Mac turned down a device that asked to link.
public enum LinkRefusal: String, Codable, Sendable, Error {
    /// It is asking about another device.
    case busy
    case canceled
    case expired
    /// It was asked too often, or the person just canceled this device.
    case tooOften
    /// Nobody can answer on this Mac's screen, so it links by invite only.
    case inviteOnly
}

/// Linking by comparing a number, as Bluetooth pairs two screens. The device
/// commits to its nonce before the Mac sends one, so whoever sits between them
/// picks each number blind and matches the two screens one time in a million.
/// The number covers the handshake's transcript: both identities, both
/// ephemeral keys and both handshake nonces.
extension SecureChannel {
    // MARK: - Static Variables

    private static let linkNonceLength = 32
    private static let linkStepTimeout: Duration = .seconds(10)
    /// The Mac gives up after two minutes. This is for one that went away without saying so.
    private static let linkAnswerTimeout: Duration = .seconds(130)

    // MARK: - Actions - Device

    /// Asks the Mac to link this device, and answers the number to compare.
    public func askToLink() async throws -> String {
        let nonce = Self.makeLinkNonce()
        do {
            try await send(.link(.commitment(commitment(to: nonce))))
        } catch {
            // A Mac that refuses at once may have hung up by now. Why it did is still there to read.
            _ = try await receiveLinkMessage(timeout: Self.linkStepTimeout)
            throw error
        }
        guard case .hostNonce(let hostNonce) = try await receiveLinkMessage(timeout: Self.linkStepTimeout),
            hostNonce.count == Self.linkNonceLength
        else { throw DeviceLinkError.invalidFrame("expected the Mac's nonce") }
        try await send(.link(.deviceNonce(nonce)))
        return linkNumber(deviceNonce: nonce, hostNonce: hostNonce)
    }

    /// Tells the Mac that the person saw the same number on both screens.
    public func confirmLink() async throws {
        guard !confirmedLink else { return }
        confirmedLink = true
        try await send(.link(.confirmed))
    }

    /// Waits until the Mac keeps this device. A Mac that says so before the
    /// person confirmed the number here is not believed.
    public func waitUntilLinked() async throws {
        guard case .linked = try await receiveLinkMessage(timeout: Self.linkAnswerTimeout), confirmedLink else {
            throw DeviceLinkError.invalidFrame("linked before the number was confirmed")
        }
        try await send(.link(.ready))
    }

    // MARK: - Actions - Mac

    /// Takes a device's request to link, and answers the number to compare.
    public func takeLinkRequest() async throws -> String {
        guard case .commitment(let commitment) = try await receiveLinkMessage(timeout: Self.linkStepTimeout) else {
            throw DeviceLinkError.invalidFrame("expected a commitment")
        }
        let hostNonce = Self.makeLinkNonce()
        try await send(.link(.hostNonce(hostNonce)))
        guard case .deviceNonce(let nonce) = try await receiveLinkMessage(timeout: Self.linkStepTimeout),
            nonce.count == Self.linkNonceLength, self.commitment(to: nonce) == commitment
        else { throw DeviceLinkError.invalidFrame("the nonce doesn't open the commitment") }
        return linkNumber(deviceNonce: nonce, hostNonce: hostNonce)
    }

    // MARK: - Actions - Messages

    /// The next message about linking, or the Mac's refusal, thrown.
    public func receiveLinkMessage(timeout: Duration? = nil) async throws -> LinkRequestMessage {
        guard case .link(let message) = try await receive(timeout: timeout) else {
            throw DeviceLinkError.invalidFrame("expected a message about linking")
        }
        if case .refused(let refusal) = message { throw refusal }
        return message
    }

    // MARK: - Helpers

    private static func makeLinkNonce() -> Data {
        SymmetricKey(size: .init(bitCount: linkNonceLength * 8)).withUnsafeBytes { Data($0) }
    }

    private func commitment(to nonce: Data) -> Data {
        linkDigest("ohm-link-v2-commitment", nonce)
    }

    private func linkNumber(deviceNonce: Data, hostNonce: Data) -> String {
        let digest = linkDigest("ohm-link-v2-number", deviceNonce, hostNonce)
        let number = digest.prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) } % 1_000_000
        return String(format: "%03d %03d", Int(number / 1000), Int(number % 1000))
    }

    /// Every part has a fixed length but the label, which no other label starts with.
    private func linkDigest(_ label: String, _ nonces: Data...) -> Data {
        Data(SHA256.hash(data: nonces.reduce(Data(label.utf8) + transcriptHash, +)))
    }
}
