import OhmAgentRuntime
@preconcurrency import ScreenCaptureKit

/// Has macOS mark the window an agent works in as shared, as it does in a call: a purple button takes the place of the
/// window's own, says that Ohm is there and stops it.
///
/// macOS marks only what is streamed, so this asks for the smallest picture there is, once a second, and drops it.
@MainActor
final class OhmWindowShare: NSObject, SCStreamDelegate, SCStreamOutput {
    // MARK: - Static Variables

    /// How long an agent may think between two actions with the window still marked.
    private static let patience: Duration = .seconds(30)

    // MARK: - Variables

    private var window: CGWindowID?
    private var stream: SCStream?
    /// The last change, which the next waits for.
    private var change: Task<Void, Never>?
    private var leaving: Task<Void, Never>?
    private let onStop: @MainActor () -> Void

    // MARK: - Initializers

    /// `onStop` hears that the person chose Stop Sharing.
    init(onStop: @escaping @MainActor () -> Void) { self.onStop = onStop }

    // MARK: - Actions

    /// The agent works in `window` now.
    func show(_ window: OhmMacComputerWindow) {
        leaving?.cancel()
        leaving = Task { [weak self] in
            guard (try? await Task.sleep(for: Self.patience)) != nil else { return }
            self?.end()
        }
        guard self.window != window.id else { return }
        self.window = window.id
        follow { share in
            guard share.window == window.id, let filter = try? await OhmWindowPictures.filter(of: window) else {
                return
            }
            if let stream = share.stream, (try? await stream.updateContentFilter(filter)) != nil { return }
            let configuration = SCStreamConfiguration()
            (configuration.width, configuration.height) = (16, 16)
            configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
            configuration.showsCursor = false
            let stream = SCStream(filter: filter, configuration: configuration, delegate: share)
            guard (try? stream.addStreamOutput(share, type: .screen, sampleHandlerQueue: nil)) != nil,
                (try? await stream.startCapture()) != nil
            else { return }
            share.stream = stream
        }
    }

    func end() {
        leaving?.cancel()
        window = nil
        follow { share in
            guard share.window == nil else { return }
            try? await share.stream?.stopCapture()
            share.stream = nil
        }
    }

    private func follow(_ next: @escaping @MainActor (OhmWindowShare) async -> Void) {
        change = Task { [change] in
            await change?.value
            await next(self)
        }
    }

    // MARK: - Actions - Stream

    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        let isPersons = (error as? SCStreamError)?.code == .userStopped
        Task { @MainActor in
            (self.stream, window) = (nil, nil)
            if isPersons { onStop() }
        }
    }

    nonisolated func stream(
        _ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType
    ) {}
}
