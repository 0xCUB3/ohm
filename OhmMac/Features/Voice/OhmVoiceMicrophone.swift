import AVFoundation

/// Hands what the microphone hears to a relay. The audio engine exists only between `start` and `stop`.
@MainActor
final class OhmVoiceMicrophone {
    // MARK: - Types

    struct Unavailable: Error {}

    // MARK: - Variables

    private let relay: OhmVoiceRelay
    /// Called once no microphone is left to listen to.
    private let lost: @MainActor () -> Void
    private var engine: AVAudioEngine?
    private var routeChange: (any NSObjectProtocol)?

    // MARK: - Initializers

    init(relay: OhmVoiceRelay, lost: @escaping @MainActor () -> Void) { (self.relay, self.lost) = (relay, lost) }

    // MARK: - Actions - Listening

    func start() throws(Unavailable) {
        stop()
        let engine = AVAudioEngine()
        let format = engine.inputNode.outputFormat(forBus: 0)
        // Installing a tap without a device to listen to raises an exception that Swift can't catch.
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Unavailable() }
        Self.tap(engine.inputNode, format: format, into: relay)
        engine.prepare()
        do { try engine.start() } catch {
            engine.inputNode.removeTap(onBus: 0)
            throw Unavailable()
        }
        self.engine = engine
        // Dispatch asynchronously off the notification thread so tearing down AVAudioEngine never deadlocks.
        routeChange = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.deviceDidChange() }
        }
    }

    func stop() {
        if let routeChange { NotificationCenter.default.removeObserver(routeChange) }
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        (engine, routeChange) = (nil, nil)
    }

    /// Off the main actor, since the buffers arrive on the audio thread.
    private nonisolated static func tap(_ input: AVAudioInputNode, format: AVAudioFormat, into relay: OhmVoiceRelay) {
        input.installTap(onBus: 0, bufferSize: 4_096, format: format) { buffer, _ in relay.hear(buffer) }
    }

    /// Listens to the new device after the person changed it.
    private func deviceDidChange() {
        guard engine != nil else { return }
        do { try start() } catch { lost() }
    }
}
