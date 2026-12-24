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
    /// Whether this is a copy of Ohm that keeps to itself, as one under test
    /// does. It finds, and links with, only others like it: they meet under a
    /// name and a handshake of their own, so not even an invite links one with
    /// a person's own Ohm.
    public let isIsolated: Bool

    /// What it is found nearby by.
    public var serviceType: String { isIsolated ? "_ohmlink-test._tcp" : "_ohmlink._tcp" }

    public init(
        deviceID: UUID = UUID(),
        name: String,
        kind: DeviceKind,
        signingKey: P256.Signing.PrivateKey = P256.Signing.PrivateKey(),
        isEphemeralFallback: Bool = false,
        isIsolated: Bool = false
    ) {
        self.deviceID = deviceID
        self.name = name
        self.kind = kind
        self.signingKeyData = signingKey.rawRepresentation
        self.publicKeyData = signingKey.publicKey.x963Representation
        self.fingerprint = Self.fingerprint(for: self.publicKeyData)
        self.isEphemeralFallback = isEphemeralFallback
        self.isIsolated = isIsolated
    }

    public init?(
        deviceID: UUID,
        name: String,
        kind: DeviceKind,
        signingKeyData: Data,
        isEphemeralFallback: Bool = false
    ) {
        guard let key = try? P256.Signing.PrivateKey(rawRepresentation: signingKeyData) else { return nil }
        self.init(
            deviceID: deviceID,
            name: name,
            kind: kind,
            signingKey: key,
            isEphemeralFallback: isEphemeralFallback
        )
    }

    public func sign(_ data: Data) throws -> Data {
        let key = try P256.Signing.PrivateKey(rawRepresentation: signingKeyData)
        return try key.signature(for: data).rawRepresentation
    }

    public static func verify(signature: Data, over data: Data, publicKeyData: Data) -> Bool {
        guard let pub = try? P256.Signing.PublicKey(x963Representation: publicKeyData),
            let sig = try? P256.Signing.ECDSASignature(rawRepresentation: signature)
        else {
            return false
        }
        return pub.isValidSignature(sig, for: data)
    }

    /// Base64url-encoded SHA-256 digest of the P-256 public key (compact, URL-safe, unambiguous).
    public static func fingerprint(for publicKeyData: Data) -> String {
        VaultBase64URL.encode(Data(SHA256.hash(data: publicKeyData)))
    }

    public var shortFingerprint: String {
        String(fingerprint.prefix(10))
    }
}

/// Handshake hello body exchanged in cleartext; the ephemeral ECDH secret + P-256 signatures over the
/// full transcript authenticate both endpoints and their metadata above any untrusted transport.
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

/// Host's second handshake message binding `body` and the host's signature over the transcript hash.
private struct HandshakeHello2: Codable, Sendable {
    let body: HandshakeHelloBody
    let signature: Data
}

/// Client's final handshake message proving possession of its identity key over the shared transcript hash.
private struct HandshakeClientFinish: Codable, Sendable {
    let signature: Data
}

public struct AuthenticatedPeer: Sendable, Equatable {
    public let deviceID: UUID
    public let name: String
    public let kind: DeviceKind
    public let publicKeyData: Data
    public let fingerprint: String

    /// The name the device gave itself, fit to show.
    public var displayName: String {
        let cleaned = Self.displayName(name)
        return cleaned.isEmpty ? (kind.isMac ? "Mac" : kind.rawValue) : cleaned
    }

    /// `raw`, text another device chose, on one line, without quotes, control,
    /// formatting or private characters, and at most 64 characters long. It
    /// loses its digits when it has enough of them to pass for the number two
    /// screens compare.
    public static func displayName(_ raw: String) -> String {
        var cleaned = raw.unicodeScalars.compactMap { scalar -> UnicodeScalar? in
            if "\"\u{201C}\u{201D}".unicodeScalars.contains(scalar) || scalar.properties.isWhitespace { return " " }
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned:
                return nil
            default: return scalar
            }
        }
        let digits = cleaned.count { $0.properties.numericType != nil }
        if digits > 4 { cleaned.removeAll { $0.properties.numericType != nil } }
        let words = String(String.UnicodeScalarView(cleaned)).split(separator: " ").joined(separator: " ")
        return String(String.UnicodeScalarView(words.unicodeScalars.prefix(64)))
            .trimmingCharacters(in: .whitespaces)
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
    /// Whether the device that opened the channel asks to link by comparing a number.
    public nonisolated let asksToLink: Bool
    /// Whether an invite's secret went into the keys.
    public nonisolated let usesSecret: Bool
    let transcriptHash: Data
    /// Whether the person confirmed the number on this device.
    var confirmedLink = false

    // MARK: - Initializers

    private init(
        pipe: any LinkPipe, sendKey: SymmetricKey, recvKey: SymmetricKey, peer: AuthenticatedPeer, asksToLink: Bool,
        usesSecret: Bool, transcriptHash: Data
    ) {
        self.pipe = pipe
        self.asksToLink = asksToLink
        self.usesSecret = usesSecret
        self.transcriptHash = transcriptHash
        self.sendKey = sendKey
        self.recvKey = recvKey
        self.peer = peer
    }

    // MARK: - Handshake

    /// Runs `establish` within `timeout`, past which it throws `DeviceLinkError.timeout`. Closes `pipe` when it fails.
    public static func establish(
        over pipe: any LinkPipe,
        localIdentity: DeviceIdentity,
        isInitiator: Bool,
        expectedPeerFingerprint: String? = nil,
        preSharedSecret: Data?,
        asksToLink: Bool = false,
        timeout: Duration,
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
    /// - Parameters:
    ///   - isInitiator: `true` for the dialing client, `false` for the accepting host.
    ///   - expectedPeerFingerprint: When reconnecting to an already-paired peer, pins its exact P-256 fingerprint.
    ///   - preSharedSecret: Optional invite secret mixed into the transcript and HKDF keys.
    ///   - asksToLink: Whether the dialing client asks to link by comparing a number, which takes no secret.
    ///   - resolvePSK: Optional host-side resolver invoked after receiving the client's `Hello1` fingerprint so
    ///     already-paired peers can reconnect with an empty `Data()` secret even while a pairing invite is active.
    public static func establish(
        over pipe: any LinkPipe,
        localIdentity: DeviceIdentity,
        isInitiator: Bool,
        expectedPeerFingerprint: String? = nil,
        preSharedSecret: Data? = nil,
        asksToLink: Bool = false,
        resolvePSK: (@Sendable (_ peerFingerprint: String) async -> Data)? = nil
    ) async throws -> SecureChannel {
        let ephemeralPrivate = Curve25519.KeyAgreement.PrivateKey()
        let ephemeralPubData = ephemeralPrivate.publicKey.rawRepresentation
        let nonce = Data((0..<handshakeNonceLength).map { _ in UInt8.random(in: 0...255) })
        let localBody = HandshakeHelloBody(
            version: protocolVersion,
            role: isInitiator ? clientRole : hostRole,
            deviceID: localIdentity.deviceID,
            deviceName: localIdentity.name,
            deviceKind: localIdentity.kind,
            identityPublicKey: localIdentity.publicKeyData,
            ephemeralPublicKey: ephemeralPubData,
            nonce: nonce,
            asksToLink: isInitiator && asksToLink ? true : nil
        )

        let domainTag = localIdentity.isIsolated ? "ohm-link-v2-test" : "ohm-link-v2"
        let encoder = DeviceLinkCodec.encoder
        let decoder = DeviceLinkCodec.decoder
        let remoteBody: HandshakeHelloBody
        let transcriptHash: Data
        let pskDigest: Data

        if isInitiator {
            try await pipe.sendFrame(try encoder.encode(localBody))
            let hello2Bytes = try await pipe.receiveFrame(timeout: handshakeTimeout)
            let hello2: HandshakeHello2
            do {
                hello2 = try decoder.decode(HandshakeHello2.self, from: hello2Bytes)
            } catch {
                throw DeviceLinkError.handshakeFailed("malformed hello2")
            }
            try validateHelloBody(hello2.body, expectedRole: hostRole)

            let remoteFingerprint = DeviceIdentity.fingerprint(for: hello2.body.identityPublicKey)
            if let expected = expectedPeerFingerprint, expected != remoteFingerprint {
                throw DeviceLinkError.handshakeFailed("peer key fingerprint mismatch")
            }

            let resolvedPSK: Data? =
                if let resolvePSK {
                    await resolvePSK(remoteFingerprint)
                } else {
                    preSharedSecret
                }
            pskDigest = pskDigestData(for: resolvedPSK)
            transcriptHash = computeTranscriptHash(
                hello1: localBody, hello2: hello2.body, pskDigest: pskDigest, tag: domainTag)

            guard
                DeviceIdentity.verify(
                    signature: hello2.signature,
                    over: roleSignedPayload(role: hostRole, transcriptHash: transcriptHash, tag: domainTag),
                    publicKeyData: hello2.body.identityPublicKey
                )
            else {
                throw DeviceLinkError.handshakeFailed("invalid host signature or invite")
            }

            let clientSig = try localIdentity.sign(
                roleSignedPayload(role: clientRole, transcriptHash: transcriptHash, tag: domainTag))
            try await pipe.sendFrame(try encoder.encode(HandshakeClientFinish(signature: clientSig)))
            remoteBody = hello2.body
        } else {
            let hello1Bytes = try await pipe.receiveFrame(timeout: handshakeTimeout)
            let hello1: HandshakeHelloBody
            do {
                hello1 = try decoder.decode(HandshakeHelloBody.self, from: hello1Bytes)
            } catch {
                throw DeviceLinkError.handshakeFailed("malformed hello1")
            }
            try validateHelloBody(hello1, expectedRole: clientRole)

            let remoteFingerprint = DeviceIdentity.fingerprint(for: hello1.identityPublicKey)
            if let expected = expectedPeerFingerprint, expected != remoteFingerprint {
                throw DeviceLinkError.handshakeFailed("peer key fingerprint mismatch")
            }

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
            try await pipe.sendFrame(try encoder.encode(HandshakeHello2(body: localBody, signature: hostSig)))

            let finishBytes = try await pipe.receiveFrame(timeout: handshakeTimeout)
            let finish: HandshakeClientFinish
            do {
                finish = try decoder.decode(HandshakeClientFinish.self, from: finishBytes)
            } catch {
                throw DeviceLinkError.handshakeFailed("malformed client finish")
            }
            guard
                DeviceIdentity.verify(
                    signature: finish.signature,
                    over: roleSignedPayload(role: clientRole, transcriptHash: transcriptHash, tag: domainTag),
                    publicKeyData: hello1.identityPublicKey
                )
            else {
                throw DeviceLinkError.handshakeFailed("invalid client signature or invite")
            }
            remoteBody = hello1
        }

        let remoteFingerprint = DeviceIdentity.fingerprint(for: remoteBody.identityPublicKey)
        let remoteEphemeral = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: remoteBody.ephemeralPublicKey)
        let shared = try ephemeralPrivate.sharedSecretFromKeyAgreement(with: remoteEphemeral)

        var salt = Data("\(domainTag)-salt".utf8)
        salt.append(transcriptHash)

        var c2sInfo = Data("\(domainTag)-keys:c2s".utf8)
        c2sInfo.append(transcriptHash)
        c2sInfo.append(pskDigest)

        var s2cInfo = Data("\(domainTag)-keys:s2c".utf8)
        s2cInfo.append(transcriptHash)
        s2cInfo.append(pskDigest)

        let initToResp = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: salt,
            sharedInfo: c2sInfo,
            outputByteCount: 32
        )
        let respToInit = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: salt,
            sharedInfo: s2cInfo,
            outputByteCount: 32
        )

        let peer = AuthenticatedPeer(
            deviceID: remoteBody.deviceID,
            name: remoteBody.deviceName,
            kind: remoteBody.deviceKind,
            publicKeyData: remoteBody.identityPublicKey,
            fingerprint: remoteFingerprint
        )

        return SecureChannel(
            pipe: pipe,
            sendKey: isInitiator ? initToResp : respToInit,
            recvKey: isInitiator ? respToInit : initToResp,
            peer: peer,
            asksToLink: (isInitiator ? localBody : remoteBody).asksToLink == true,
            usesSecret: !pskDigest.isEmpty,
            transcriptHash: transcriptHash
        )
    }

    // MARK: - Transport Actions

    public func send(_ message: LinkWireMessage) async throws {
        let plaintext = try DeviceLinkCodec.encode(message)
        // Reject frames exceeding the pipe's ceiling before consuming `sendCounter` so an
        // oversized reply fails cleanly without desynchronizing the AEAD counter or reusing a nonce.
        let projectedFrameBytes = 8 + 12 + plaintext.count + 16
        guard projectedFrameBytes <= pipe.maxFrameBytes else {
            throw DeviceLinkError.frameTooLarge(size: projectedFrameBytes, max: pipe.maxFrameBytes)
        }

        // Serialize counter assignment AND pipe write across actor reentrancy so concurrent
        // callers cannot overtake each other on the wire and desynchronize counters.
        if isSending {
            await withCheckedContinuation { cont in
                sendWaiters.append(cont)
            }
        }
        isSending = true
        defer {
            if !sendWaiters.isEmpty {
                sendWaiters.removeFirst().resume()
            } else {
                isSending = false
            }
        }

        let counter = sendCounter
        sendCounter += 1
        var beCounter = counter.bigEndian
        let nonce = try makeNonce(counter: counter)
        let sealed = try withUnsafeBytes(of: &beCounter) { counterBytes in
            try ChaChaPoly.seal(plaintext, using: sendKey, nonce: nonce, authenticating: counterBytes)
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
        guard frame.count > 8 + 28 else {
            throw DeviceLinkError.invalidFrame("frame too short")
        }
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
            nonce: expectedNonce,
            ciphertext: combinedBox.ciphertext,
            tag: combinedBox.tag
        )
        let plaintext: Data
        do {
            plaintext = try ChaChaPoly.open(box, using: recvKey, authenticating: header)
        } catch {
            throw DeviceLinkError.invalidFrame("authentication tag failed")
        }
        recvCounter += 1
        return try DeviceLinkCodec.decode(LinkWireMessage.self, from: plaintext)
    }

    public func close() async {
        await pipe.close()
    }

    // MARK: - Helpers

    private func makeNonce(counter: UInt64) throws -> ChaChaPoly.Nonce {
        var bytes: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (
            0, 0, 0, 0,
            UInt8(truncatingIfNeeded: counter >> 56),
            UInt8(truncatingIfNeeded: counter >> 48),
            UInt8(truncatingIfNeeded: counter >> 40),
            UInt8(truncatingIfNeeded: counter >> 32),
            UInt8(truncatingIfNeeded: counter >> 24),
            UInt8(truncatingIfNeeded: counter >> 16),
            UInt8(truncatingIfNeeded: counter >> 8),
            UInt8(truncatingIfNeeded: counter)
        )
        return try withUnsafeBytes(of: &bytes) { try ChaChaPoly.Nonce(data: $0) }
    }

    private static func validateHelloBody(_ body: HandshakeHelloBody, expectedRole: String) throws {
        guard body.version == protocolVersion else {
            throw DeviceLinkError.handshakeFailed("unsupported protocol version \(body.version)")
        }
        guard body.role == expectedRole else {
            throw DeviceLinkError.handshakeFailed("unexpected peer role \(body.role)")
        }
        guard body.nonce.count == handshakeNonceLength else {
            throw DeviceLinkError.handshakeFailed("invalid handshake nonce length")
        }
    }

    private static func pskDigestData(for secret: Data?) -> Data {
        guard let secret, !secret.isEmpty else { return Data() }
        return Data(SHA256.hash(data: secret))
    }

    private static func roleSignedPayload(role: String, transcriptHash: Data, tag: String) -> Data {
        var out = Data("\(tag):\(role)".utf8)
        out.append(transcriptHash)
        return out
    }

    private static func computeTranscriptHash(
        hello1: HandshakeHelloBody,
        hello2: HandshakeHelloBody,
        pskDigest: Data,
        tag: String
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
        appendLengthPrefixed(Data(body.role.utf8), to: &out)
        appendLengthPrefixed(Data(body.deviceID.uuidString.utf8), to: &out)
        appendLengthPrefixed(Data(body.deviceName.utf8), to: &out)
        appendLengthPrefixed(Data(body.deviceKind.rawValue.utf8), to: &out)
        appendLengthPrefixed(body.identityPublicKey, to: &out)
        appendLengthPrefixed(body.ephemeralPublicKey, to: &out)
        appendLengthPrefixed(body.nonce, to: &out)
        if body.asksToLink == true { appendLengthPrefixed(Data("asksToLink".utf8), to: &out) }
        return out
    }

    private static func appendLengthPrefixed(_ value: Data, to buffer: inout Data) {
        var length = UInt32(value.count).bigEndian
        withUnsafeBytes(of: &length) { buffer.append(contentsOf: $0) }
        buffer.append(value)
    }
}
