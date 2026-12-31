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

    /// Runs a controller for `seconds` on a route whose round trip `rtt` gives for the bitrate it sends at.
    private static func run(
        _ rc: inout MediaRateController, from start: UInt64, seconds: Int, rtt: (Int) -> Double
    ) -> (lowest: Int, end: UInt64) {
        var (lowest, now) = (rc.targetBitrate, start)
        for _ in 0..<(seconds * 60) {
            now += 16_666_667
            _ = rc.recordFeedback(
                MediaFeedback(ackedSequence: 1, echoHostTimeNs: now - UInt64(rtt(rc.targetBitrate) * 1_000_000)),
                nowNs: now)
            lowest = min(lowest, rc.targetBitrate)
        }
        return (lowest, now)
    }

    @Test func aRouteThatGetsLongerWithoutLossKeepsItsBitrate() {
        for rtt in [130.0, 180, 300] {
            var rc = MediaRateController(width: 1920, height: 1080, fps: 120)
            let (_, warm) = Self.run(&rc, from: 5_000_000_000, seconds: 1) { _ in 20 }
            let before = rc.targetBitrate
            let (lowest, _) = Self.run(&rc, from: warm, seconds: 5) { _ in rtt }
            #expect(rc.targetBitrate >= before, "\(rtt) ms")
            #expect(lowest > before / 2, "\(rtt) ms")
        }
        var distant = MediaRateController(width: 1920, height: 1080, fps: 60)
        let initial = distant.targetBitrate
        #expect(Self.run(&distant, from: 5_000_000_000, seconds: 5) { _ in 180 }.lowest == initial)
    }

    /// Eight frames wait their turn on a link too slow for them, so each takes as long as those before it.
    @Test func framesThatPileUpBringTheBitrateDownToWhatFits() {
        for capacity in [3_000_000.0, 6_000_000] {
            var rc = MediaRateController(width: 1920, height: 1080, fps: 120)
            #expect(Double(rc.targetBitrate) > capacity * 2)
            // The first frames find the link empty.
            _ = rc.recordFeedback(
                MediaFeedback(ackedSequence: 1, echoHostTimeNs: 4_980_000_000), nowNs: 5_000_000_000)
            _ = Self.run(&rc, from: 5_000_000_000, seconds: 12) { bitrate in
                20 + (Double(bitrate) > capacity ? 8 * Double(bitrate) / 60 / capacity * 1_000 : 0)
            }
            #expect(Double(rc.targetBitrate) < capacity * 1.4)
            #expect(rc.targetBitrate > MediaRateController.minBitrate)
        }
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
            #expect(!session.hasDelivered)
            for sequence in UInt32(1)...40 {
                #expect(try await Self.waitUntil { session.hasCapacity })
                #expect(session.send(Self.frame(sequence, isKeyFrame: sequence == 1, bytes: 40_000)))
            }
            #expect(try await Self.waitUntil { viewer.sequences.count == 40 })
            #expect(viewer.sequences == Array(1...40))
            #expect(try await Self.waitUntil { feedback.withLock { $0.last?.ackedSequence == 40 } })
            #expect(session.hasDelivered)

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

        private final class FakeChannel: MediaChannel {
            let window = 8
            let maxFrameBytes = Int.max
            func send(_ frame: Data) {}
            func cancel() {}
        }

        /// A viewer can't say it saw what was never sent, nor the same frame twice.
        @Test func onlyAFrameThatIsUnderWayCountsAsDelivered() async throws {
            let heard = Mutex(0)
            let session = try await Self.openSession(onFeedback: { _ in heard.withLock { $0 += 1 } })
            defer { session.close() }
            let channel = FakeChannel()
            #expect(session.attach(channel, replacing: false))
            func acknowledge(_ sequence: UInt32, capturedAt time: UInt64 = 42_000) {
                session.take(MediaFeedback(ackedSequence: sequence, echoHostTimeNs: time), from: channel)
            }
            acknowledge(1)
            #expect(!session.hasDelivered)
            for sequence in UInt32(1)...8 { #expect(session.send(Self.frame(sequence))) }
            #expect(!session.hasCapacity)
            acknowledge(9)
            // The number of one that is under way, but the picture of another, as from before a resize.
            acknowledge(1, capturedAt: 41_000)
            session.take(.keepAlive, from: channel)
            #expect(!session.hasDelivered && !session.hasCapacity)
            acknowledge(1)
            #expect(session.hasDelivered && session.hasCapacity)
            #expect(session.send(Self.frame(9)))
            acknowledge(1)
            #expect(!session.hasCapacity)
            // The keepalive and the one frame that arrived.
            #expect(heard.withLock { $0 } == 2)
        }

        /// QUIC that goes away as the Device Link connection takes over ends either nothing or everything, and never the
        /// session its successor was just let into.
        @Test func aDepartingChannelNeverClosesTheOneThatReplacedIt() {
            let offer = MediaSessionOffer(
                port: 1, token: Data(repeating: 1, count: MediaWire.tokenBytes), certSHA256: Data(count: 32))
            for _ in 0..<20_000 {
                let closed = Mutex(false)
                let session = MediaHostSession(
                    offer: offer, peer: nil, purpose: .screenShare, onConnected: {}, onFeedback: { _ in },
                    onClosed: { closed.withLock { $0 = true } }, onEnded: { _ in })
                let (old, new) = (FakeChannel(), FakeChannel())
                _ = session.attach(old, replacing: false)
                let isAttached = Mutex(false)
                let arrived = Atomic(0)
                DispatchQueue.concurrentPerform(iterations: 2) { side in
                    // Both start at once, to meet in the middle, unless one thread has to run them in turn.
                    arrived.add(1, ordering: .sequentiallyConsistent)
                    for _ in 0..<10_000 where arrived.load(ordering: .sequentiallyConsistent) < 2 {}
                    if side == 0 {
                        session.channelEnded(old)
                    } else {
                        let isLetIn = session.attach(new, replacing: true)
                        isAttached.withLock { $0 = isLetIn }
                    }
                }
                let isLetIn = isAttached.withLock { $0 }
                guard session.hasCapacity == isLetIn, closed.withLock({ $0 }) != isLetIn else {
                    Issue.record("A session closed under the channel it was just given.")
                    return
                }
            }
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
            let isHeld = Mutex(false)
            let server = DeviceLinkHostServer(
                identity: identity, transport: listener,
                lookupPeer: { _ in
                    while isHeld.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(5)) }
                    return paired.value
                }, onPeerPaired: { _ in })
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

            // Frames that still wait when their session closes are never sent.
            let short = try await Self.openSession(for: peer)
            let shortViewer = Viewer()
            let shortClient = shortViewer.open(short.offer, host: nil, link: link)
            defer { shortClient.close() }
            #expect(try await Self.waitUntil { short.hasCapacity })
            isHeld.withLock { $0 = true }
            for sequence in UInt32(1)...3 { #expect(short.send(Self.frame(sequence, isKeyFrame: true))) }
            try await Task.sleep(for: .milliseconds(50))
            short.close()
            isHeld.withLock { $0 = false }
            try await Task.sleep(for: .milliseconds(200))
            #expect(shortViewer.sequences.count <= 1)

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
