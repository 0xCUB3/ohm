import Foundation
import Network
import OhmCore
import Synchronization
import Testing

@testable import OhmDeviceLink
@testable import OhmDeviceLinkHost

@Suite("Live video transport and rate control")
struct MediaTransportTests {
    // MARK: - Types

    private final class Viewer: Sendable {
        private let received = Mutex<[UInt32]>([])
        private let ready = Mutex(false)
        private let ended = Mutex(false)
        var sequences: [UInt32] { received.withLock { $0 } }
        var isReady: Bool { ready.withLock { $0 } }
        var hasEnded: Bool { ended.withLock { $0 } }

        func open(
            _ offer: MediaSessionOffer, host: String? = "127.0.0.1", link: LinkSession? = nil, shows: Bool = true
        ) -> MediaClient {
            MediaClient(
                host: host, offer: offer, link: link,
                onFrame: { frame in
                    self.received.withLock { $0.append(frame.sequence) }
                    return shows
                }, onReady: { self.ready.withLock { $0 = true } }, onDisconnect: { self.ended.withLock { $0 = true } })
        }
    }

    // MARK: - Actions - Fixtures

    private static func frame(_ sequence: UInt32, isKeyFrame: Bool = false, bytes: Int = 64) -> MediaFrame {
        MediaFrame(
            codec: .h264, isKeyFrame: isKeyFrame, width: 640, height: 360, geometryGeneration: 1, sequence: sequence,
            captureHostTimeNs: 42_000, payload: Data(repeating: UInt8(truncatingIfNeeded: sequence), count: bytes))
    }

    private static func waitUntil(_ limit: Duration = .seconds(5), _ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + limit
        while !condition() {
            guard .now < deadline else { return false }
            try await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    // MARK: - Actions - Wire Codec

    @Test func mediaFrameRoundTripsAndRejectsMalformedPayloads() throws {
        let h264Key = MediaFrame(
            codec: .h264, isKeyFrame: true, textInputFocused: true,
            width: 2560, height: 1440, geometryGeneration: 3, sequence: 1,
            captureHostTimeNs: 123_456_789,
            parameterSets: [Data([0x67, 0x64, 0x00, 0x33]), Data([0x68, 0xEE, 0x3C, 0x80])],
            payload: Data([0x00, 0x00, 0x00, 0x02, 0x65, 0x88]))
        let encodedH264 = try #require(h264Key.encode())
        #expect(MediaFrame.expectedTotalLength(fromHeader: encodedH264) == encodedH264.count)
        #expect(MediaFrame.decode(from: encodedH264) == h264Key)

        let hevcDelta = MediaFrame(
            codec: .hevc, isKeyFrame: false, textInputFocused: false,
            width: 3024, height: 1964, geometryGeneration: 3, sequence: 2,
            captureHostTimeNs: 123_473_000, parameterSets: [],
            payload: Data([0x00, 0x00, 0x00, 0x03, 0x02, 0x01, 0xAA]))
        let encodedHEVC = try #require(hevcDelta.encode())
        #expect(MediaFrame.decode(from: encodedHEVC) == hevcDelta)

        // Truncated, bad magic, zero dimensions, zero sequence all rejected.
        #expect(MediaFrame.decode(from: encodedH264.dropLast(1)) == nil)
        var badMagic = encodedH264
        badMagic[0] = 0xFF
        #expect(MediaFrame.decode(from: badMagic) == nil)
        #expect(
            MediaFrame(
                codec: .h264, isKeyFrame: true, width: 0, height: 720, geometryGeneration: 1,
                sequence: 1, captureHostTimeNs: 0, payload: Data([1])
            ).encode() == nil)
        #expect(
            MediaFrame(
                codec: .h264, isKeyFrame: true, width: 1280, height: 720, geometryGeneration: 1,
                sequence: 0, captureHostTimeNs: 0, payload: Data([1])
            ).encode() == nil)
    }

    @Test func feedbackRoundTripsAndRejectsGarbage() throws {
        let fb = MediaFeedback(ackedSequence: 42, echoHostTimeNs: 987_654_321, dropCount: 3, requestKeyFrame: true)
        let bytes = fb.encode()
        #expect(bytes.count == MediaWire.feedbackBytes)
        #expect(MediaFeedback.decode(from: bytes) == fb)
        #expect(MediaFeedback.decode(from: Data(bytes.dropLast())) == nil)
    }

    @Test func orderedStreamSplitsIntoFramesWhereverItIsCut() throws {
        let frames = (1...4).map { Self.frame($0, isKeyFrame: $0 == 1, bytes: 300 * Int($0)) }
        let stream = try frames.reduce(into: Data()) { $0.append(try #require($1.encode())) }
        for size in [1, 27, 29, 500, stream.count] {
            var reader = MediaFrameReader()
            var read: [MediaFrame] = []
            for start in stride(from: 0, to: stream.count, by: size) {
                let taken = reader.take(stream[start..<min(stream.count, start + size)])
                read += try #require(taken)
            }
            #expect(read == frames)
        }
        var reader = MediaFrameReader()
        let garbage = reader.take(Data(repeating: 0xFF, count: 64))
        #expect(garbage == nil)
    }

    // MARK: - Actions - Rate Control

    @Test func rateControllerCutsOncePerPauseAndRampsOnCleanFrames() {
        func after(_ ms: UInt64) -> UInt64 { ms * 1_000_000 }
        var rc = MediaRateController(width: 2560, height: 1440, fps: 60)
        let initial = rc.targetBitrate
        func acknowledge(_ sequence: UInt32, rtt: UInt64, at ms: UInt64, drops: UInt16 = 0) -> Bool {
            rc.recordFeedback(
                MediaFeedback(ackedSequence: sequence, echoHostTimeNs: after(ms - rtt), dropCount: drops),
                nowNs: after(ms))
        }
        #expect(acknowledge(1, rtt: 10, at: 1_000, drops: 1))
        #expect(rc.targetBitrate == initial * 3 / 4)
        // The frames already under way say the same thing again, which is no reason to cut again.
        for step in 1...20 { #expect(!acknowledge(2, rtt: 10, at: 1_000 + UInt64(step) * 16, drops: 1)) }
        #expect(acknowledge(3, rtt: 10, at: 1_600, drops: 1))
        let lowered = rc.targetBitrate
        for step in 1...30 { _ = acknowledge(4, rtt: 10, at: 1_600 + UInt64(step) * 16) }
        #expect(rc.targetBitrate > lowered)
        // A connection kept open by a still screen measures nothing.
        let changed = rc.recordFeedback(.keepAlive, nowNs: after(9_000))
        #expect(!changed)
    }

    @Test func aLongRouteIsNoQueueButOneThatFillsUpIs() {
        var rc = MediaRateController(width: 1920, height: 1080, fps: 60)
        let initial = rc.targetBitrate
        func run(rtt: UInt64, from start: UInt64) {
            for step in 0..<120 {
                let now = (start + UInt64(step) * 16) * 1_000_000
                _ = rc.recordFeedback(
                    MediaFeedback(ackedSequence: 1, echoHostTimeNs: now - rtt * 1_000_000), nowNs: now)
            }
        }
        run(rtt: 180, from: 1_000)
        #expect(rc.targetBitrate >= initial)
        let ramped = rc.targetBitrate
        run(rtt: 400, from: 4_000)
        #expect(rc.targetBitrate < ramped)
        #expect(rc.targetBitrate > MediaRateController.minBitrate)
    }

    @Test func normalizedRemoteHostPreservesIPv6LinkLocalScope() throws {
        let linkLocal = try #require(IPv6Address("fe80::1%en0"))
        #expect(NWConnectionPipe.normalizedRemoteHost(.ipv6(linkLocal)) == "fe80::1%en0")

        let mapped = try #require(IPv6Address("::ffff:192.168.1.42"))
        #expect(NWConnectionPipe.normalizedRemoteHost(.ipv6(mapped)) == "192.168.1.42")

        let global = try #require(IPv6Address("2001:db8::1%en0"))
        #expect(NWConnectionPipe.normalizedRemoteHost(.ipv6(global)) == "2001:db8::1")

        let ipv4 = try #require(IPv4Address("10.0.0.7"))
        #expect(NWConnectionPipe.normalizedRemoteHost(.ipv4(ipv4)) == "10.0.0.7")

        #expect(NWConnectionPipe.normalizedRemoteHost(.name("mac.local", nil)) == "mac.local")
    }

    // MARK: - Actions - Sessions

    #if os(macOS)
        private static func openSession(
            for peer: PeerContext? = nil, onFeedback: @escaping @Sendable (MediaFeedback) -> Void = { _ in },
            onClosed: @escaping @Sendable () -> Void = {}
        ) async throws -> MediaHostSession {
            try #require(
                await MediaHost.shared.open(
                    for: peer, purpose: .screenShare, maxFPS: 60, codec: .h264, onFeedback: onFeedback,
                    onClosed: onClosed))
        }

        @Test func quicAuthenticatesDeliversInOrderAndClosesCleanly() async throws {
            let feedback = Mutex<[MediaFeedback]>([])
            let session = try await Self.openSession(onFeedback: { packet in feedback.withLock { $0.append(packet) } })
            defer { session.close() }

            let stranger = Viewer()
            let offer = session.offer
            let badClient = stranger.open(
                MediaSessionOffer(
                    port: offer.port, token: Data(repeating: 0xEE, count: MediaWire.tokenBytes),
                    certSHA256: offer.certSHA256))
            #expect(try await Self.waitUntil { stranger.hasEnded })
            badClient.close()
            #expect(!session.hasCapacity)
            #expect(!session.send(Self.frame(1)))

            let viewer = Viewer()
            let client = viewer.open(offer)
            defer { client.close() }
            #expect(try await Self.waitUntil { session.hasCapacity })
            for sequence in UInt32(1)...40 {
                #expect(try await Self.waitUntil { session.hasCapacity })
                #expect(session.send(Self.frame(sequence, isKeyFrame: sequence == 1, bytes: 40_000)))
            }
            #expect(try await Self.waitUntil { viewer.sequences.count == 40 })
            #expect(viewer.sequences == Array(1...40))
            #expect(try await Self.waitUntil { feedback.withLock { $0.last?.ackedSequence == 40 } })

            session.close()
            #expect(!session.send(Self.frame(41)))
            #expect(try await Self.waitUntil { viewer.hasEnded })
        }

        @Test func aFrameThatCannotBeShownAsksForAWholePicture() async throws {
            let feedback = Mutex<[MediaFeedback]>([])
            let session = try await Self.openSession(onFeedback: { packet in feedback.withLock { $0.append(packet) } })
            defer { session.close() }
            let client = Viewer().open(session.offer, shows: false)
            defer { client.close() }
            #expect(try await Self.waitUntil { session.hasCapacity })
            #expect(session.send(Self.frame(1)))
            #expect(session.send(Self.frame(2)))
            #expect(try await Self.waitUntil { feedback.withLock { $0.count == 2 } })
            #expect(feedback.withLock { $0.map(\.requestKeyFrame) } == [true, false])
        }

        /// A session that was replaced, whose capture may still be running, reaches neither the viewer after it nor
        /// that viewer's session.
        @Test func aReplacedSessionNeitherSendsIntoNorEndsTheNext() async throws {
            let oldEnded = Mutex(false)
            let newEnded = Mutex(false)
            let old = try await Self.openSession(onClosed: { oldEnded.withLock { $0 = true } })
            let oldViewer = Viewer()
            let oldClient = oldViewer.open(old.offer)
            defer { oldClient.close() }
            #expect(try await Self.waitUntil { old.hasCapacity })

            let new = try await Self.openSession(onClosed: { newEnded.withLock { $0 = true } })
            defer { new.close() }
            #expect(new.offer.token != old.offer.token)
            old.close()
            #expect(!old.send(Self.frame(1, isKeyFrame: true)))
            let newViewer = Viewer()
            let newClient = newViewer.open(new.offer)
            defer { newClient.close() }
            #expect(try await Self.waitUntil { new.hasCapacity })
            old.close()
            #expect(!old.send(Self.frame(2, isKeyFrame: true)))
            #expect(new.send(Self.frame(7, isKeyFrame: true)))
            #expect(try await Self.waitUntil { newViewer.sequences == [7] })
            #expect(try await Self.waitUntil { oldViewer.hasEnded })
            #expect(oldViewer.sequences.isEmpty && !newViewer.hasEnded)
            #expect(!oldEnded.withLock { $0 } && !newEnded.withLock { $0 })

            newClient.close()
            #expect(try await Self.waitUntil { newEnded.withLock { $0 } })
        }

        @Test func aStillScreenOutlivesTheIdleTimeout() async throws {
            let ended = Mutex(false)
            let session = try await Self.openSession(onClosed: { ended.withLock { $0 = true } })
            defer { session.close() }
            let viewer = Viewer()
            let client = viewer.open(session.offer)
            defer { client.close() }
            #expect(try await Self.waitUntil { session.hasCapacity })
            try await Task.sleep(for: .milliseconds(MediaClient.idleTimeout + 6_000))
            #expect(!viewer.hasEnded && !ended.withLock { $0 })
            #expect(session.send(Self.frame(1, isKeyFrame: true)))
            #expect(try await Self.waitUntil { viewer.sequences == [1] })
        }

        /// With no way through for UDP the same frames come over the paired connection, for as long as the peer may see
        /// them and to nobody else.
        @Test func videoFallsBackToTheAuthenticatedLink() async throws {
            let identity = DeviceIdentity(name: "Mac", kind: .macDesktop)
            let remote = DeviceIdentity(name: "Phone", kind: .iPhone)
            let paired = LockedBox(
                LinkedDevice(
                    id: remote.deviceID, name: remote.name, kind: remote.kind,
                    publicKeyFingerprint: remote.fingerprint, publicKeyData: remote.publicKeyData,
                    grantedScope: .approve, allowsScreenSharing: true))
            let listener = InMemoryListenerTransport()
            let server = DeviceLinkHostServer(
                identity: identity, transport: listener, lookupPeer: { _ in paired.value }, onPeerPaired: { _ in })
            let caller = PeerCatcher()
            await server.register(caller)
            await server.register(MediaLinkCapability(server: server))
            await server.startHosting()
            defer { Task { await server.stopHosting() } }
            let (pipe, incoming) = await InMemoryLinkPipe.makePair()
            listener.yield(incoming)
            let link = LinkSession(
                channel: try await SecureChannel.establish(
                    over: pipe, localIdentity: remote, isInitiator: true,
                    expectedPeerFingerprint: identity.fingerprint), grantedScope: .approve)
            await link.start()
            _ = try await link.invoke(capability: caller.id, method: "hello")
            let peer = try #require(caller.peer.withLock { $0 })

            // A session offered to another connection stays out of reach, even with its token.
            let other = try await Self.openSession(
                for: PeerContext(
                    peerID: peer.peerID, peerName: peer.peerName, peerKind: peer.peerKind,
                    publicKeyFingerprint: peer.publicKeyFingerprint, effectiveScope: .approve))
            defer { other.close() }
            let intruder = Viewer()
            let intruding = intruder.open(other.offer, host: nil, link: link)
            #expect(try await Self.waitUntil { intruder.hasEnded })
            intruding.close()

            let ended = Mutex(false)
            let session = try await Self.openSession(for: peer, onClosed: { ended.withLock { $0 = true } })
            defer { session.close() }
            let blocked = MediaSessionOffer(port: 9, token: session.offer.token, certSHA256: session.offer.certSHA256)
            let viewer = Viewer()
            let client = viewer.open(blocked, link: link)
            defer { client.close() }
            #expect(try await Self.waitUntil { session.hasCapacity })
            for sequence in UInt32(1)...12 {
                #expect(try await Self.waitUntil { session.hasCapacity })
                #expect(session.send(Self.frame(sequence, isKeyFrame: sequence == 1, bytes: 200_000)))
            }
            #expect(try await Self.waitUntil { viewer.sequences == Array(1...12) })

            paired.mutate { $0.allowsScreenSharing = false }
            #expect(try await Self.waitUntil { session.hasCapacity })
            _ = session.send(Self.frame(13))
            #expect(try await Self.waitUntil { ended.withLock { $0 } })
            #expect(viewer.sequences.count == 12)
            await link.close()
            #expect(try await Self.waitUntil { viewer.hasEnded })
        }
    #endif
}

private final class PeerCatcher: LinkCapability {
    let id = "test.peer"
    let peer = Mutex<PeerContext?>(nil)

    func minimumScope(for method: String) -> DeviceLinkScope { .tabsOnly }

    func serve(_ call: LinkCall, peer: PeerContext) async throws -> LinkReply {
        self.peer.withLock { $0 = peer }
        return LinkReply(callID: call.callID)
    }
}
