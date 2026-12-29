import Foundation
import Testing

@testable import OhmDeviceLink

@Suite("Screen sharing frame boundaries")
struct ScreenShareTests {
    // MARK: - Actions - Media

    @Test func wireAndViewerRejectInvalidOrReplayedSequences() throws {
        for sequence in [-1, 0, Int.max] {
            let invalid = frame(sequence: sequence)
            #expect(try ScreenShareWire.decode(ScreenShareWire.encodeFrame(invalid)) == nil)
            #expect(!invalid.follows(0))
        }
        let last = frame(sequence: Int.max - 1)
        #expect(try ScreenShareWire.decode(ScreenShareWire.encodeFrame(last)) == .frame(last))
        #expect(last.follows(Int.max - 2))
        #expect(!last.follows(Int.max - 1))
        #expect(!frame(sequence: 1).follows(Int.max))
    }

    @Test func rejectsMalformedSlicesAndInBandParameterReplacement() {
        let slice: [UInt8] = [0, 0, 0, 2, 0x41, 0x80]
        #expect(frame(payload: slice + slice).hasValidAVCC)
        for bytes in [
            [], [0, 0, 0], [0, 0, 0, 0], [0xff, 0xff, 0xff, 0xff, 1], [0, 0, 0, 3, 0x41, 0x80],
            slice + [0], slice + [0, 0, 0, 2, 0x67, 1], [0, 0, 0, 2, 0x65, 0x80],
        ] {
            #expect(!frame(payload: bytes).hasValidAVCC)
        }
        for size in [0, -1, 8193, Int.max] {
            #expect(!frame(width: size).hasValidAVCC)
            #expect(!frame(height: size).hasValidAVCC)
        }
    }

    private func frame(
        sequence: Int = 1, width: Int = 1280, height: Int = 720, payload: [UInt8] = [0, 0, 0, 2, 0x41, 0x80]
    ) -> TakeoverFrameEvent {
        .init(
            takeoverID: UUID(), sequence: sequence, geometryGeneration: 1, encoding: .h264AVCC,
            isKeyFrame: false, width: width, height: height, payload: Data(payload))
    }
}
