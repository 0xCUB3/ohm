import CryptoKit
import Foundation
import OhmCore
import Synchronization

// MARK: - Transport-Independent End-to-End Encrypted Channel (Noise-Style P-256 + X25519 + ChaChaPoly)

/// Persistent P-256 device signing identity. Stored locally (Keychain in production, in-memory for tests).
public struct DeviceIdentity: Sendable {
    public let deviceID: UUID
    public let name: String
    public let kind: DeviceKind
    public let signingKeyData: Data
    public let publicKeyData: Data
    public let fingerprint: String
    public let isEphemeralFallback: Bool
    /// Isolated copies find and link only with other isolated copies under a separate service and handshake tag.
    public let isIsolated: Bool

    public var serviceType: String { isIsolated ? "_ohmlink-test._tcp" : "_ohmlink._tcp" }
    public var shortFingerprint: String { String(fingerprint.prefix(10)) }

    public init(
        deviceID: UUID = UUID(), name: String, kind: DeviceKind,
        signingKey: P256.Signing.PrivateKey = P256.Signing.PrivateKey(),
        isEphemeralFallback: Bool = false, isIsolated: Bool = false
    ) {
        let pubKey = signingKey.publicKey.x963Representation
        (self.deviceID, self.name, self.kind, self.signingKeyData, self.publicKeyData) = (
            deviceID, name, kind, signingKey.rawRepresentation, pubKey
        )
        (self.fingerprint, self.isEphemeralFallback, self.isIsolated) = (
            Self.fingerprint(for: pubKey), isEphemeralFallback, isIsolated
        )
    }

    public init?(
        deviceID: UUID, name: String, kind: DeviceKind, signingKeyData: Data, isEphemeralFallback: Bool = false
    ) {
        guard let key = try? P256.Signing.PrivateKey(rawRepresentation: signingKeyData) else { return nil }
        self.init(
            deviceID: deviceID, name: name, kind: kind, signingKey: key, isEphemeralFallback: isEphemeralFallback)
    }

    public func sign(_ data: Data) throws -> Data {
        try P256.Signing.PrivateKey(rawRepresentation: signingKeyData).signature(for: data).rawRepresentation
    }

    public static func verify(signature: Data, over data: Data, publicKeyData: Data) -> Bool {
        guard let pub = try? P256.Signing.PublicKey(x963Representation: publicKeyData),
            let sig = try? P256.Signing.ECDSASignature(rawRepresentation: signature)
        else { return false }
        return pub.isValidSignature(sig, for: data)
    }

    /// Base64url-encoded SHA-256 digest of the P-256 public key.
    public static func fingerprint(for publicKeyData: Data) -> String {
        VaultBase64URL.encode(Data(SHA256.hash(data: publicKeyData)))
    }
}

private struct HandshakeHelloBody: Codable, Sendable {
    let version: Int
    let role: String
    let deviceID: UUID
    let deviceName: String
    let deviceKind: DeviceKind
    let identityPublicKey: Data
    let ephemeralPublicKey: Data
    let nonce: Data
    /// Set by a device that asks to link by comparing a number.
    let asksToLink: Bool?
}

private struct HandshakeHello2: Codable, Sendable {
    let body: HandshakeHelloBody
    let signature: Data
}

private struct HandshakeClientFinish: Codable, Sendable {
    let signature: Data
}

public struct AuthenticatedPeer: Sendable, Equatable {
    public let deviceID: UUID
    public let name: String
    public let kind: DeviceKind
    public let publicKeyData: Data
    public let fingerprint: String

    public var displayName: String {
        let cleaned = Self.displayName(name)
        return cleaned.isEmpty ? (kind.isMac ? "Mac" : kind.rawValue) : cleaned
    }

    /// Sanitizes peer-supplied text onto one line without quotes, control/formatting/private scalars,
    /// capped at 64 scalars, stripping digits if more than 4 could mimic the pairing verification code.
    public static func displayName(_ raw: String) -> String {
        var cleaned = raw.unicodeScalars.compactMap { scalar -> UnicodeScalar? in
            if "\"\u{201C}\u{201D}".unicodeScalars.contains(scalar) || scalar.properties.isWhitespace { return " " }
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned:
                return nil
            default: return scalar
            }
        }
        if cleaned.count(where: { $0.properties.numericType != nil }) > 4 {
            cleaned.removeAll { $0.properties.numericType != nil }
        }
        let words = String(String.UnicodeScalarView(cleaned)).split(separator: " ").joined(separator: " ")
        return String(String.UnicodeScalarView(words.unicodeScalars.prefix(64))).trimmingCharacters(in: .whitespaces)
    }
}

/// End-to-end encrypted, replay-protected bidirectional channel layered above any `LinkPipe`.
/// Uses a 3-message transcript-bound P-256 + X25519 + HKDF-SHA256 + ChaCha20-Poly1305 handshake
/// with directional keys, AAD-bound strictly monotonic 64-bit counters, and serialized wire sends.
public actor SecureChannel {
    // MARK: - Static Variables

    private static let protocolVersion = 2
    private static let handshakeTimeout: Duration = .seconds(10)
    private static let handshakeNonceLength = 16
    private static let clientRole = "client"
    private static let hostRole = "host"

    // MARK: - Variables

    private let pipe: any LinkPipe
    private let sendKey: SymmetricKey
    private let recvKey: SymmetricKey
    private var sendCounter: UInt64 = 0
    private var recvCounter: UInt64 = 0
    private var isSending = false
    private var sendWaiters: [CheckedContinuation<Void, Never>] = []
    public nonisolated let peer: AuthenticatedPeer
    public nonisolated let asksToLink: Bool
    public nonisolated let usesSecret: Bool
    public nonisolated var remoteHost: String? { pipe.remoteHost }
    let transcriptHash: Data
    var confirmedLink = false

    // MARK: - Initializers

    private init(
        pipe: any LinkPipe, sendKey: SymmetricKey, recvKey: SymmetricKey, peer: AuthenticatedPeer, asksToLink: Bool,
        usesSecret: Bool, transcriptHash: Data
    ) {
        (self.pipe, self.sendKey, self.recvKey, self.peer, self.asksToLink, self.usesSecret, self.transcriptHash) = (
            pipe, sendKey, recvKey, peer, asksToLink, usesSecret, transcriptHash
        )
    }

    // MARK: - Handshake

    /// Runs `establish` within `timeout`, past which it throws `DeviceLinkError.timeout`. Closes `pipe` when it fails.
    public static func establish(
        over pipe: any LinkPipe, localIdentity: DeviceIdentity, isInitiator: Bool,
        expectedPeerFingerprint: String? = nil, preSharedSecret: Data?, asksToLink: Bool = false, timeout: Duration,
        resolvePSK: (@Sendable (_ peerFingerprint: String) async -> Data)? = nil
    ) async throws -> SecureChannel {
        let wentSilent = Mutex(false)
        let watchdog = Task {
            try await Task.sleep(for: timeout)
            wentSilent.withLock { $0 = true }
            await pipe.close()
        }
        defer { watchdog.cancel() }
        do {
            let channel = try await establish(
                over: pipe, localIdentity: localIdentity, isInitiator: isInitiator,
                expectedPeerFingerprint: expectedPeerFingerprint, preSharedSecret: preSharedSecret,
                asksToLink: asksToLink, resolvePSK: resolvePSK)
            guard !wentSilent.withLock({ $0 }) else { throw DeviceLinkError.timeout }
            return channel
        } catch {
            await pipe.close()
            throw wentSilent.withLock { $0 } ? DeviceLinkError.timeout : error
        }
    }

    /// Performs the 3-message transcript-bound mutual handshake (`ohm-link-v2`) over `pipe`.
    public static func establish(
        over pipe: any LinkPipe, localIdentity: DeviceIdentity, isInitiator: Bool,
        expectedPeerFingerprint: String? = nil, preSharedSecret: Data? = nil, asksToLink: Bool = false,
        resolvePSK: (@Sendable (_ peerFingerprint: String) async -> Data)? = nil
    ) async throws -> SecureChannel {
        let ephemeralPrivate = Curve25519.KeyAgreement.PrivateKey()
        let nonce = SymmetricKey(size: .init(bitCount: handshakeNonceLength * 8)).withUnsafeBytes { Data($0) }
        let localBody = HandshakeHelloBody(
            version: protocolVersion, role: isInitiator ? clientRole : hostRole, deviceID: localIdentity.deviceID,
            deviceName: localIdentity.name, deviceKind: localIdentity.kind,
            identityPublicKey: localIdentity.publicKeyData,
            ephemeralPublicKey: ephemeralPrivate.publicKey.rawRepresentation, nonce: nonce,
            asksToLink: isInitiator && asksToLink ? true : nil)
        let domainTag = localIdentity.isIsolated ? "ohm-link-v2-test" : "ohm-link-v2"
        let (remoteBody, transcriptHash, pskDigest, remoteFingerprint): (HandshakeHelloBody, Data, Data, String)

        if isInitiator {
            try await pipe.sendFrame(try DeviceLinkCodec.encode(localBody))
            let hello2 = try decodeFrame(
                HandshakeHello2.self, from: try await pipe.receiveFrame(timeout: handshakeTimeout), label: "hello2")
            remoteFingerprint = try validateRemoteHello(
                hello2.body, expectedRole: hostRole, expectedFingerprint: expectedPeerFingerprint)
            let resolvedPSK: Data? = if let resolvePSK { await resolvePSK(remoteFingerprint) } else { preSharedSecret }
            pskDigest = pskDigestData(for: resolvedPSK)
            transcriptHash = computeTranscriptHash(
                hello1: localBody, hello2: hello2.body, pskDigest: pskDigest, tag: domainTag)
            guard
                DeviceIdentity.verify(
                    signature: hello2.signature,
                    over: roleSignedPayload(role: hostRole, transcriptHash: transcriptHash, tag: domainTag),
                    publicKeyData: hello2.body.identityPublicKey)
            else { throw DeviceLinkError.handshakeFailed("invalid host signature or invite") }
            let clientSig = try localIdentity.sign(
                roleSignedPayload(role: clientRole, transcriptHash: transcriptHash, tag: domainTag))
            try await pipe.sendFrame(try DeviceLinkCodec.encode(HandshakeClientFinish(signature: clientSig)))
            remoteBody = hello2.body
        } else {
            let hello1 = try decodeFrame(
                HandshakeHelloBody.self, from: try await pipe.receiveFrame(timeout: handshakeTimeout), label: "hello1")
            remoteFingerprint = try validateRemoteHello(
                hello1, expectedRole: clientRole, expectedFingerprint: expectedPeerFingerprint)
            let resolvedPSK: Data? =
                if hello1.asksToLink == true {
                    nil
                } else if let resolvePSK {
                    await resolvePSK(remoteFingerprint)
                } else {
                    preSharedSecret
                }
            pskDigest = pskDigestData(for: resolvedPSK)
            transcriptHash = computeTranscriptHash(
                hello1: hello1, hello2: localBody, pskDigest: pskDigest, tag: domainTag)
            let hostSig = try localIdentity.sign(
                roleSignedPayload(role: hostRole, transcriptHash: transcriptHash, tag: domainTag))
            try await pipe.sendFrame(
                try DeviceLinkCodec.encode(HandshakeHello2(body: localBody, signature: hostSig)))
            let finish = try decodeFrame(
                HandshakeClientFinish.self, from: try await pipe.receiveFrame(timeout: handshakeTimeout),
                label: "client finish")
            guard
                DeviceIdentity.verify(
                    signature: finish.signature,
                    over: roleSignedPayload(role: clientRole, transcriptHash: transcriptHash, tag: domainTag),
                    publicKeyData: hello1.identityPublicKey)
            else { throw DeviceLinkError.handshakeFailed("invalid client signature or invite") }
            remoteBody = hello1
        }

        let remoteEphemeral = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: remoteBody.ephemeralPublicKey)
        let shared = try ephemeralPrivate.sharedSecretFromKeyAgreement(with: remoteEphemeral)
        let saltPrefix = "\(domainTag)-salt"
        var salt = Data(capacity: saltPrefix.utf8.count + transcriptHash.count)
        salt.append(contentsOf: saltPrefix.utf8)
        salt.append(transcriptHash)
        let initToResp = deriveDirectionalKey(
            shared, salt: salt, infoPrefix: "\(domainTag)-keys:c2s", transcriptHash: transcriptHash,
            pskDigest: pskDigest)
        let respToInit = deriveDirectionalKey(
            shared, salt: salt, infoPrefix: "\(domainTag)-keys:s2c", transcriptHash: transcriptHash,
            pskDigest: pskDigest)
        let peer = AuthenticatedPeer(
            deviceID: remoteBody.deviceID, name: remoteBody.deviceName, kind: remoteBody.deviceKind,
            publicKeyData: remoteBody.identityPublicKey, fingerprint: remoteFingerprint)
        return SecureChannel(
            pipe: pipe, sendKey: isInitiator ? initToResp : respToInit, recvKey: isInitiator ? respToInit : initToResp,
            peer: peer, asksToLink: (isInitiator ? localBody : remoteBody).asksToLink == true,
            usesSecret: !pskDigest.isEmpty, transcriptHash: transcriptHash)
    }

    // MARK: - Transport Actions

    public func send(_ message: LinkWireMessage) async throws {
        let plaintext = try DeviceLinkCodec.encode(message)
        // Reject oversized frames before consuming `sendCounter` so the AEAD counter stays synchronized.
        let projectedFrameBytes = 8 + 12 + plaintext.count + 16
        guard projectedFrameBytes <= pipe.maxFrameBytes else {
            throw DeviceLinkError.frameTooLarge(size: projectedFrameBytes, max: pipe.maxFrameBytes)
        }
        // Serialize counter assignment and pipe write across actor reentrancy.
        if isSending { await withCheckedContinuation { sendWaiters.append($0) } }
        isSending = true
        defer { if !sendWaiters.isEmpty { sendWaiters.removeFirst().resume() } else { isSending = false } }

        let counter = sendCounter
        sendCounter += 1
        var beCounter = counter.bigEndian
        let nonce = try makeNonce(counter: counter)
        let sealed = try withUnsafeBytes(of: &beCounter) {
            try ChaChaPoly.seal(plaintext, using: sendKey, nonce: nonce, authenticating: $0)
        }
        var frame = Data(capacity: 8 + sealed.combined.count)
        withUnsafeBytes(of: &beCounter) { frame.append(contentsOf: $0) }
        frame.append(sealed.combined)
        try await pipe.sendFrame(frame)
    }

    /// The next message. Past `timeout`, the channel closes.
    public func receive(timeout: Duration? = nil) async throws -> LinkWireMessage {
        let frame =
            if let timeout { try await pipe.receiveFrame(timeout: timeout) } else { try await pipe.receiveFrame() }
        guard frame.count > 8 + 28 else { throw DeviceLinkError.invalidFrame("frame too short") }
        let header = frame.prefix(8)
        let counter = header.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard counter == recvCounter else {
            throw DeviceLinkError.invalidFrame("out-of-order or replayed counter \(counter)")
        }
        let expectedNonce = try makeNonce(counter: recvCounter)
        let combinedBox = try ChaChaPoly.SealedBox(combined: frame.dropFirst(8))
        guard combinedBox.nonce.elementsEqual(expectedNonce) else {
            throw DeviceLinkError.invalidFrame("nonce mismatch for counter \(counter)")
        }
        let box = try ChaChaPoly.SealedBox(
            nonce: expectedNonce, ciphertext: combinedBox.ciphertext, tag: combinedBox.tag)
        let plaintext: Data
        do {
            plaintext = try ChaChaPoly.open(box, using: recvKey, authenticating: header)
        } catch {
            throw DeviceLinkError.invalidFrame("authentication tag failed")
        }
        recvCounter += 1
        return try DeviceLinkCodec.decode(LinkWireMessage.self, from: plaintext)
    }

    public func close() async { await pipe.close() }

    // MARK: - Helpers

    private func makeNonce(counter: UInt64) throws -> ChaChaPoly.Nonce {
        var bytes: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (
            0, 0, 0, 0,
            UInt8(truncatingIfNeeded: counter >> 56), UInt8(truncatingIfNeeded: counter >> 48),
            UInt8(truncatingIfNeeded: counter >> 40), UInt8(truncatingIfNeeded: counter >> 32),
            UInt8(truncatingIfNeeded: counter >> 24), UInt8(truncatingIfNeeded: counter >> 16),
            UInt8(truncatingIfNeeded: counter >> 8), UInt8(truncatingIfNeeded: counter)
        )
        return try withUnsafeBytes(of: &bytes) { try ChaChaPoly.Nonce(data: $0) }
    }

    private static func decodeFrame<T: Decodable>(_ type: T.Type, from data: Data, label: String) throws -> T {
        do {
            return try DeviceLinkCodec.decode(type, from: data)
        } catch {
            throw DeviceLinkError.handshakeFailed("malformed \(label)")
        }
    }

    private static func validateRemoteHello(
        _ body: HandshakeHelloBody, expectedRole: String, expectedFingerprint: String?
    ) throws -> String {
        guard body.version == protocolVersion else {
            throw DeviceLinkError.handshakeFailed("unsupported protocol version \(body.version)")
        }
        guard body.role == expectedRole else {
            throw DeviceLinkError.handshakeFailed("unexpected peer role \(body.role)")
        }
        guard body.nonce.count == handshakeNonceLength else {
            throw DeviceLinkError.handshakeFailed("invalid handshake nonce length")
        }
        let remoteFingerprint = DeviceIdentity.fingerprint(for: body.identityPublicKey)
        if let expectedFingerprint, expectedFingerprint != remoteFingerprint {
            throw DeviceLinkError.handshakeFailed("peer key fingerprint mismatch")
        }
        return remoteFingerprint
    }

    private static func deriveDirectionalKey(
        _ shared: SharedSecret, salt: Data, infoPrefix: String, transcriptHash: Data, pskDigest: Data
    ) -> SymmetricKey {
        var info = Data(capacity: infoPrefix.utf8.count + transcriptHash.count + pskDigest.count)
        info.append(contentsOf: infoPrefix.utf8)
        info.append(transcriptHash)
        info.append(pskDigest)
        return shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt, sharedInfo: info, outputByteCount: 32)
    }

    private static func pskDigestData(for secret: Data?) -> Data {
        guard let secret, !secret.isEmpty else { return Data() }
        return Data(SHA256.hash(data: secret))
    }

    private static func roleSignedPayload(role: String, transcriptHash: Data, tag: String) -> Data {
        let prefix = "\(tag):\(role)"
        var out = Data(capacity: prefix.utf8.count + transcriptHash.count)
        out.append(contentsOf: prefix.utf8)
        out.append(transcriptHash)
        return out
    }

    private static func computeTranscriptHash(
        hello1: HandshakeHelloBody, hello2: HandshakeHelloBody, pskDigest: Data, tag: String
    ) -> Data {
        var out = Data(tag.utf8)
        appendLengthPrefixed(canonicalBytes(for: hello1), to: &out)
        appendLengthPrefixed(canonicalBytes(for: hello2), to: &out)
        appendLengthPrefixed(pskDigest, to: &out)
        return Data(SHA256.hash(data: out))
    }

    private static func canonicalBytes(for body: HandshakeHelloBody) -> Data {
        var out = Data()
        var beVersion = UInt32(body.version).bigEndian
        withUnsafeBytes(of: &beVersion) { out.append(contentsOf: $0) }
        appendLengthPrefixed(body.role.utf8, to: &out)
        appendLengthPrefixed(body.deviceID.uuidString.utf8, to: &out)
        appendLengthPrefixed(body.deviceName.utf8, to: &out)
        appendLengthPrefixed(body.deviceKind.rawValue.utf8, to: &out)
        appendLengthPrefixed(body.identityPublicKey, to: &out)
        appendLengthPrefixed(body.ephemeralPublicKey, to: &out)
        appendLengthPrefixed(body.nonce, to: &out)
        if body.asksToLink == true { appendLengthPrefixed("asksToLink".utf8, to: &out) }
        return out
    }

    private static func appendLengthPrefixed(_ bytes: some Collection<UInt8>, to buffer: inout Data) {
        var length = UInt32(bytes.count).bigEndian
        withUnsafeBytes(of: &length) { buffer.append(contentsOf: $0) }
        buffer.append(contentsOf: bytes)
    }
}
