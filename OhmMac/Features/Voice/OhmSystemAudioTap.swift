import CoreGraphics
import CoreMedia
@preconcurrency import ScreenCaptureKit

/// Hands what this Mac plays, which in a call is everyone else, to a relay.
///
/// macOS offers that sound through a screen recording, so this makes one with no picture: it takes no frames, and
/// keeps no sound. Nothing exists between `stop` and the next `start`.
@MainActor
final class OhmSystemAudioTap {
    // MARK: - Types

    struct Unavailable: Error {}

    private final class Output: NSObject, SCStreamOutput, SCStreamDelegate {
        private let relay: OhmVoiceRelay
        private let ended: @Sendable () -> Void

        init(relay: OhmVoiceRelay, ended: @escaping @Sendable () -> Void) {
            (self.relay, self.ended) = (relay, ended)
        }

        func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
            if type == .audio, buffer.isValid { relay.hear(buffer) }
        }

        func stream(_ stream: SCStream, didStopWithError error: any Error) { ended() }
    }

    // MARK: - Static Variables

    /// Whether macOS lets Ohm hear other apps. Asking this never shows a prompt.
    static var isAllowed: Bool { CGPreflightScreenCaptureAccess() }

    // MARK: - Variables

    private let relay: OhmVoiceRelay
    /// Called when macOS or the person ended the recording.
    private let lost: @MainActor () -> Void
    private let queue = DispatchQueue(label: "app.ohm.voice.system-audio", qos: .userInitiated)
    private var stream: SCStream?
    /// The stream holds neither of its two listeners.
    private var output: Output?
    private var attempt = 0

    // MARK: - Initializers

    init(relay: OhmVoiceRelay, lost: @escaping @MainActor () -> Void) { (self.relay, self.lost) = (relay, lost) }

    // MARK: - Actions - Listening

    /// Starts to listen, unless `stop` is called before macOS is ready.
    func start() async throws(Unavailable) {
        guard Self.isAllowed else { throw Unavailable() }
        attempt += 1
        let current = attempt
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            guard current == attempt else { return }
            guard let display = content.displays.first else { throw Unavailable() }
            let output = Output(relay: relay) { [weak self] in
                Task { @MainActor in self?.streamDidEnd(of: current) }
            }
            let stream = SCStream(
                filter: SCContentFilter(display: display, excludingApplications: [], exceptingWindows: []),
                configuration: Self.configuration, delegate: output)
            // There is no output for the screen, so no frame ever reaches Ohm.
            try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: queue)
            try await stream.startCapture()
            guard current == attempt else {
                try? await stream.stopCapture()
                return
            }
            (self.stream, self.output) = (stream, output)
        } catch {
            throw Unavailable()
        }
    }

    func stop() {
        attempt += 1
        guard let stream else { return }
        let output = output
        (self.stream, self.output) = (nil, nil)
        Task {
            try? await stream.stopCapture()
            // Kept until macOS sends nothing more.
            withExtendedLifetime(output) {}
        }
    }

    static var configuration: SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = 16_000
        configuration.channelCount = 1
        (configuration.width, configuration.height) = (2, 2)
        configuration.minimumFrameInterval = CMTime(value: 60, timescale: 1)
        configuration.showsCursor = false
        return configuration
    }

    private func streamDidEnd(of ended: Int) {
        guard ended == attempt, stream != nil else { return }
        (stream, output) = (nil, nil)
        lost()
    }
}
