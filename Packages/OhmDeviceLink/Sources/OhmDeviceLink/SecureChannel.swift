import CryptoKit
import Foundation
import OhmCore

// MARK: - Transport-Independent End-to-End Encrypted Channel (Noise-Style P-256 + X25519 + ChaChaPoly)

/// Persistent P-256 device signing identity. Stored locally (Keychain in production, in-memory for tests).
public struct DeviceIdentity: Sendable {
    public let deviceID: UUID
    public let name: String
    public let kind: DeviceKind
    public let signingKeyData: Data
    public let publicKeyData: Data
    public let fingerprint: String

    public init(
        deviceID: UUID = UUID(),
        name: String,
        kind: DeviceKind,
        signingKey: P256.Signing.PrivateKey = P256.Signing.PrivateKey()
    ) {
        self.deviceID = deviceID
        self.name = name
        self.kind = kind
        self.signingKeyData = signingKey.rawRepresentation
        self.publicKeyData = signingKey.publicKey.x963Representation
        self.fingerprint = Self.fingerprint(for: self.publicKeyData)
    }

    public init?(deviceID: UUID, name: String, kind: DeviceKind, signingKeyData: Data) {
        guard let key = try? P256.Signing.PrivateKey(rawRepresentation: signingKeyData) else { return nil }
        self.init(deviceID: deviceID, name: name, kind: kind, signingKey: key)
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
        let digest = Data(SHA256.hash(data: publicKeyData))
        return digest.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public var shortFingerprint: String {
        String(fingerprint.prefix(10))
    }
}

/// Handshake hello exchanged in cleartext; the ephemeral ECDH secret + P-256 signatures authenticate
/// both endpoints above ANY untrusted transport (LAN, Tailscale Serve, WebSocket relay, etc.).
private struct HandshakeHello: Codable, Sendable {
    let version: Int
    let deviceID: UUID
    let deviceName: String
    let deviceKind: DeviceKind
    let identityPublicKey: Data
    let ephemeralPublicKey: Data
    let nonce: Data
    /// Signature by `identityPublicKey` over `("ohm-link-v1" || ephemeralPublicKey || nonce || pskBinding)`.
    let signature: Data
}

public struct AuthenticatedPeer: Sendable, Equatable {
    public let deviceID: UUID
    public let name: String
    public let kind: DeviceKind
    public let publicKeyData: Data
    public let fingerprint: String
}

/// End-to-end encrypted, replay-protected bidirectional channel layered above any `LinkPipe`.
/// Uses X25519 ephemeral ECDH + HKDF-SHA256 (mixing optional pairing PSK) + ChaCha20-Poly1305 with
/// directional keys and strictly monotonic 64-bit counters (no nonce reuse, rejects replayed/tampered frames).
public actor SecureChannel {
    private let pipe: any LinkPipe
    private let sendKey: SymmetricKey
    private let recvKey: SymmetricKey
    private var sendCounter: UInt64 = 0
    private var recvCounter: UInt64 = 0
    public nonisolated let peer: AuthenticatedPeer

    private init(pipe: any LinkPipe, sendKey: SymmetricKey, recvKey: SymmetricKey, peer: AuthenticatedPeer) {
        self.pipe = pipe
        self.sendKey = sendKey
        self.recvKey = recvKey
        self.peer = peer
    }

    /// Performs the mutual Noise-style handshake over `pipe`.
    /// - Parameters:
    ///   - isInitiator: `true` for the dialing client, `false` for the accepting host.
    ///   - expectedPeerFingerprint: When reconnecting to an already-paired peer, pins its exact P-256 fingerprint!
    ///   - preSharedSecret: Optional pairing secret / 6-digit code mixed into HKDF + signature binding so a MITM without the code fails!
    public static func establish(
        over pipe: any LinkPipe,
        localIdentity: DeviceIdentity,
        isInitiator: Bool,
        expectedPeerFingerprint: String? = nil,
        preSharedSecret: Data? = nil
    ) async throws -> SecureChannel {
        let ephemeralPrivate = Curve25519.KeyAgreement.PrivateKey()
        let ephemeralPubData = ephemeralPrivate.publicKey.rawRepresentation
        let nonce = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        let pskDigest = preSharedSecret.map { Data(SHA256.hash(data: $0)) } ?? Data()

        let localSignedPayload = transcriptData(
            ephemeralPub: ephemeralPubData,
            nonce: nonce,
            pskDigest: pskDigest
        )
        let localSig = try localIdentity.sign(localSignedPayload)
        let localHello = HandshakeHello(
            version: 1,
            deviceID: localIdentity.deviceID,
            deviceName: localIdentity.name,
            deviceKind: localIdentity.kind,
            identityPublicKey: localIdentity.publicKeyData,
            ephemeralPublicKey: ephemeralPubData,
            nonce: nonce,
            signature: localSig
        )
        let localBytes = try JSONEncoder().encode(localHello)

        let remoteBytes: Data
        if isInitiator {
            try await pipe.sendFrame(localBytes)
            remoteBytes = try await pipe.receiveFrame()
        } else {
            remoteBytes = try await pipe.receiveFrame()
            try await pipe.sendFrame(localBytes)
        }

        let remoteHello: HandshakeHello
        do {
            remoteHello = try JSONDecoder().decode(HandshakeHello.self, from: remoteBytes)
        } catch {
            throw DeviceLinkError.handshakeFailed("malformed hello")
        }
        guard remoteHello.version == 1 else {
            throw DeviceLinkError.handshakeFailed("unsupported protocol version \(remoteHello.version)")
        }

        let remoteFingerprint = DeviceIdentity.fingerprint(for: remoteHello.identityPublicKey)
        if let expected = expectedPeerFingerprint, expected != remoteFingerprint {
            throw DeviceLinkError.handshakeFailed("peer key fingerprint mismatch")
        }

        let remoteSignedPayload = transcriptData(
            ephemeralPub: remoteHello.ephemeralPublicKey,
            nonce: remoteHello.nonce,
            pskDigest: pskDigest
        )
        guard
            DeviceIdentity.verify(
                signature: remoteHello.signature,
                over: remoteSignedPayload,
                publicKeyData: remoteHello.identityPublicKey
            )
        else {
            throw DeviceLinkError.handshakeFailed("invalid identity signature or wrong pairing code")
        }

        let remoteEphemeral = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: remoteHello.ephemeralPublicKey)
        let shared = try ephemeralPrivate.sharedSecretFromKeyAgreement(with: remoteEphemeral)

        // Bind both nonces + PSK into HKDF salt so every session derives fresh directional keys.
        var salt = Data("ohm-link-salt-v1".utf8)
        if isInitiator {
            salt.append(nonce)
            salt.append(remoteHello.nonce)
        } else {
            salt.append(remoteHello.nonce)
            salt.append(nonce)
        }
        salt.append(pskDigest)

        let initToResp = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: salt,
            sharedInfo: Data("ohm-c2s".utf8),
            outputByteCount: 32
        )
        let respToInit = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: salt,
            sharedInfo: Data("ohm-s2c".utf8),
            outputByteCount: 32
        )

        let peer = AuthenticatedPeer(
            deviceID: remoteHello.deviceID,
            name: remoteHello.deviceName,
            kind: remoteHello.deviceKind,
            publicKeyData: remoteHello.identityPublicKey,
            fingerprint: remoteFingerprint
        )

        return SecureChannel(
            pipe: pipe,
            sendKey: isInitiator ? initToResp : respToInit,
            recvKey: isInitiator ? respToInit : initToResp,
            peer: peer
        )
    }

    public func send(_ message: LinkWireMessage) async throws {
        let plaintext = try JSONEncoder().encode(message)
        // Reject frames exceeding the pipe's ceiling before consuming `sendCounter` so an
        // oversized reply fails cleanly without desynchronizing the AEAD counter or reusing a nonce.
        let projectedFrameBytes = 8 + 12 + plaintext.count + 16
        guard projectedFrameBytes <= pipe.maxFrameBytes else {
            throw DeviceLinkError.invalidFrame(
                "frame size \(projectedFrameBytes) exceeds max \(pipe.maxFrameBytes)")
        }
        let counter = sendCounter
        sendCounter += 1
        let nonce = try makeNonce(counter: counter)
        let sealed = try ChaChaPoly.seal(plaintext, using: sendKey, nonce: nonce)
        var frame = Data(capacity: 8 + sealed.combined.count)
        var beCounter = counter.bigEndian
        frame.append(Data(bytes: &beCounter, count: 8))
        frame.append(sealed.combined)
        try await pipe.sendFrame(frame)
    }

    public func receive() async throws -> LinkWireMessage {
        let frame = try await pipe.receiveFrame()
        guard frame.count > 8 + 28 else {
            throw DeviceLinkError.invalidFrame("frame too short")
        }
        let counter = frame.prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard counter == recvCounter else {
            throw DeviceLinkError.invalidFrame("out-of-order or replayed counter \(counter)")
        }
        recvCounter += 1
        let box = try ChaChaPoly.SealedBox(combined: frame.dropFirst(8))
        let plaintext: Data
        do {
            plaintext = try ChaChaPoly.open(box, using: recvKey)
        } catch {
            throw DeviceLinkError.invalidFrame("authentication tag failed")
        }
        return try JSONDecoder().decode(LinkWireMessage.self, from: plaintext)
    }

    public func close() async {
        await pipe.close()
    }

    private func makeNonce(counter: UInt64) throws -> ChaChaPoly.Nonce {
        var bytes = Data(repeating: 0, count: 12)
        var be = counter.bigEndian
        withUnsafeBytes(of: &be) { src in
            bytes.replaceSubrange(4..<12, with: src)
        }
        return try ChaChaPoly.Nonce(data: bytes)
    }

    private static func transcriptData(ephemeralPub: Data, nonce: Data, pskDigest: Data) -> Data {
        var out = Data("ohm-link-v1".utf8)
        out.append(ephemeralPub)
        out.append(nonce)
        out.append(pskDigest)
        return out
    }
}
