import Foundation
import Network
import Synchronization
import Testing

@testable import OhmDeviceLink

@Suite("QUIC binary media transport and rate control")
struct MediaTransportTests {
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

    // MARK: - Actions - Rate Control & Reordering

    @Test func rateControllerBacksOffOnLossAndRampsOnCleanFrames() {
        var rc = MediaRateController(width: 2560, height: 1440, fps: 60)
        let initial = rc.targetBitrate
        let backoff = rc.recordFeedback(
            MediaFeedback(ackedSequence: 1, echoHostTimeNs: 1_000_000, dropCount: 1), nowNs: 20_000_000)
        #expect(backoff.bitrateChanged && rc.targetBitrate < initial)

        let lowered = rc.targetBitrate
        for i in 2...31 {
            _ = rc.recordFeedback(
                MediaFeedback(ackedSequence: UInt32(i), echoHostTimeNs: 1_000_000, dropCount: 0), nowNs: 10_000_000)
        }
        #expect(rc.targetBitrate > lowered)
    }

    @Test func reorderGateProtectsReferenceChainsAcrossStreams() {
        var gate = MediaReorderGate()
        func frame(_ seq: UInt32, key: Bool = false, gen: UInt32 = 1) -> MediaFrame {
            MediaFrame(
                codec: .h264, isKeyFrame: key, width: 640, height: 360,
                geometryGeneration: gen, sequence: seq, captureHostTimeNs: 0, payload: Data([1]))
        }

        // Delta before keyframe is dropped and requests a keyframe.
        let r0 = gate.ingest(frame(1, key: false))
        #expect(r0.ready.isEmpty && r0.requestKeyFrame)

        // Keyframe opens the chain.
        let r1 = gate.ingest(frame(2, key: true))
        #expect(r1.ready.map(\.sequence) == [2] && !r1.requestKeyFrame)

        // Frame 4 arrives before frame 3 -> buffered, requests keyframe immediately.
        let r2 = gate.ingest(frame(4))
        #expect(r2.ready.isEmpty && r2.requestKeyFrame)

        // Frame 3 arrives -> emits [3, 4] in exact decode order.
        let r3 = gate.ingest(frame(3))
        #expect(r3.ready.map(\.sequence) == [3, 4] && !r3.requestKeyFrame)

        // Late duplicate/older frame is dropped silently.
        let r4 = gate.ingest(frame(2))
        #expect(r4.ready.isEmpty && !r4.requestKeyFrame)

        // Generation bump resets and demands a fresh keyframe.
        let r5 = gate.ingest(frame(1, key: false, gen: 2))
        #expect(r5.ready.isEmpty && r5.requestKeyFrame)
        let r6 = gate.ingest(frame(2, key: true, gen: 2))
        #expect(r6.ready.map(\.sequence) == [2] && r6.ready.first?.geometryGeneration == 2)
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

    // MARK: - Actions - Loopback QUIC End-to-End

    #if os(macOS)
        @Test func quicLoopbackAuthenticatesPinsAndClosesCleanly() async throws {
            let connected = Mutex(false)
            let gotFeedback = Mutex<MediaFeedback?>(nil)
            let offer = try #require(
                await MediaQUICHost.shared.openSession(
                    maxFPS: 60, codec: .h264,
                    onConnected: { connected.withLock { $0 = true } },
                    onFeedback: { fb in gotFeedback.withLock { $0 = fb } }))
            defer { MediaQUICHost.shared.closeSession() }

            // Wrong token must NOT authenticate.
            let badOffer = MediaSessionOffer(
                version: offer.version, port: offer.port,
                token: Data(repeating: 0xEE, count: MediaWire.tokenBytes),
                certSHA256: offer.certSHA256, maxFPS: offer.maxFPS, codec: offer.codec)
            let badClient = MediaQUICClient(host: "127.0.0.1", offer: badOffer, onFrame: { _ in })
            try await Task.sleep(for: .milliseconds(200))
            badClient.close()
            #expect(!connected.withLock { $0 })

            // Valid token + exact pinned cert connects and exchanges frame + feedback.
            let received = Mutex<[MediaFrame]>([])
            let ready = Mutex(false)
            let client = MediaQUICClient(
                host: "127.0.0.1", offer: offer,
                onFrame: { frame in received.withLock { $0.append(frame) } },
                onReady: { ready.withLock { $0 = true } })
            defer { client.close() }

            for _ in 0..<200 where !(ready.withLock({ $0 }) && connected.withLock({ $0 })) {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(ready.withLock { $0 } && connected.withLock { $0 })

            let sample = MediaFrame(
                codec: .h264, isKeyFrame: true, width: 1280, height: 720,
                geometryGeneration: 1, sequence: 1, captureHostTimeNs: 42_000,
                parameterSets: [Data([0x67, 0x64]), Data([0x68, 0xEE])],
                payload: Data(repeating: 0xAB, count: 16_384))
            #expect(MediaQUICHost.shared.sendFrame(sample))

            for _ in 0..<200 where received.withLock({ $0.isEmpty }) {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(received.withLock { $0 } == [sample])

            for _ in 0..<200 where gotFeedback.withLock({ $0 == nil }) {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(gotFeedback.withLock { $0?.ackedSequence } == 1)

            // Closing synchronously stops further frame delivery.
            MediaQUICHost.shared.closeSession()
            #expect(!MediaQUICHost.shared.sendFrame(sample))
        }
    #endif
}
