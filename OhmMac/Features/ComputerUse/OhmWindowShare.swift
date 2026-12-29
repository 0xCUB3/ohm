import OSLog
@preconcurrency import ScreenCaptureKit

/// Marks the window an agent works in with macOS's own sharing indicator by holding a tiny 16×16 1 fps
/// `SCStream`. Stopping it from macOS's menu bar calls `onStop`, which stops the agent.
@MainActor
final class OhmWindowShare: NSObject, SCStreamDelegate, SCStreamOutput {
    // MARK: - Static Variables

    private nonisolated static let logger = Logger(subsystem: "app.ohm.browser", category: "WindowShare")

    // MARK: - Variables

    private nonisolated let sampleQueue = DispatchQueue(label: "app.ohm.window-share.samples", qos: .utility)
    private(set) var window: CGWindowID?
    private var stream: SCStream?
    private var change: Task<Void, Never>?
    private let onStop: @MainActor () -> Void

    // MARK: - Initializers

    init(onStop: @escaping @MainActor () -> Void) { self.onStop = onStop }

    // MARK: - Actions

    func show(_ target: OhmMacComputerWindow) {
        guard window != target.id else { return }
        window = target.id
        enqueue { share in
            guard share.window == target.id else { return }
            let filter: SCContentFilter
            do { filter = try await OhmWindowPictures.filter(of: target) } catch {
                if share.window == target.id { share.window = nil }
                return
            }
            guard share.window == target.id else { return }
            if let stream = share.stream {
                if (try? await stream.updateContentFilter(filter)) != nil { return }
                share.stream = nil
                try? await stream.stopCapture()
            }
            guard share.window == target.id else { return }
            let cfg = SCStreamConfiguration()
            (cfg.width, cfg.height) = (16, 16)
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: 1)
            cfg.showsCursor = false
            let stream = SCStream(filter: filter, configuration: cfg, delegate: share)
            do {
                try stream.addStreamOutput(share, type: .screen, sampleHandlerQueue: share.sampleQueue)
                try await stream.startCapture()
                guard share.window == target.id else {
                    try? await stream.stopCapture()
                    return
                }
                share.stream = stream
            } catch {
                Self.logger.error("Failed to start share stream for \(target.id): \(error.localizedDescription)")
                if share.window == target.id { share.window = nil }
            }
        }
    }

    func end() {
        window = nil
        enqueue { share in
            guard share.window == nil, let stream = share.stream else { return }
            share.stream = nil
            try? await stream.stopCapture()
        }
    }

    private func enqueue(_ next: @escaping @MainActor (OhmWindowShare) async -> Void) {
        change = Task { [change] in
            await change?.value
            await next(self)
        }
    }

    // MARK: - Actions - Stream

    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        let userStopped = (error as? SCStreamError)?.code == .userStopped
        Task { @MainActor in
            guard self.stream === stream else { return }
            (self.stream, self.window) = (nil, nil)
            if userStopped { self.onStop() }
        }
    }

    nonisolated func stream(
        _ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType
    ) {}
}
