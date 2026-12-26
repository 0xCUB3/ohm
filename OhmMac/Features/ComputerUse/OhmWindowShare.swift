import OSLog
import OhmAgentRuntime
@preconcurrency import ScreenCaptureKit

protocol WindowShareStream: AnyObject, Sendable {
    func updateContentFilter(_ contentFilter: SCContentFilter) async throws
    func stopCapture() async throws
}

extension SCStream: WindowShareStream {}

/// Has macOS mark the window an agent works in as shared, as it does in a call: a purple button takes the place of the
/// window's own, says that Ohm is there and stops it.
///
/// macOS marks only what is streamed, so this asks for the smallest picture there is, once a second, and drops it,
/// holding the stream active until the turn ends or the person stops sharing.
@MainActor
final class OhmWindowShare: NSObject, SCStreamDelegate, SCStreamOutput {
    // MARK: - Static Variables

    private nonisolated static let logger = Logger(subsystem: "app.ohm.browser", category: "WindowShare")

    // MARK: - Variables

    private nonisolated let sampleQueue = DispatchQueue(label: "app.ohm.window-share.samples", qos: .utility)
    private(set) var window: CGWindowID?
    private(set) var stream: (any WindowShareStream)?
    /// The last change, which the next waits for.
    private var change: Task<Void, Never>?
    private let onStop: @MainActor () -> Void

    // MARK: - Initializers

    /// `onStop` hears that the person chose Stop Sharing.
    init(onStop: @escaping @MainActor () -> Void) { self.onStop = onStop }

    // MARK: - Actions

    /// The agent works in `window` now.
    func show(_ window: OhmMacComputerWindow) {
        // The window is reserved before filter creation, including while startCapture is suspended.
        guard self.window != window.id else { return }
        self.window = window.id
        follow { share in
            guard share.window == window.id else { return }
            let filter: SCContentFilter
            do {
                filter = try await OhmWindowPictures.filter(of: window)
            } catch {
                Self.logger.error("Failed to build share filter for window \(window.id): \(error.localizedDescription)")
                if share.window == window.id { share.window = nil }
                return
            }
            guard share.window == window.id else { return }
            if let stream = share.stream {
                do {
                    try await stream.updateContentFilter(filter)
                    return
                } catch {
                    Self.logger.error(
                        "Failed to update share filter for window \(window.id): \(error.localizedDescription)")
                    share.stream = nil
                    try? await stream.stopCapture()
                }
            }
            guard share.window == window.id else { return }
            let configuration = SCStreamConfiguration()
            (configuration.width, configuration.height) = (16, 16)
            configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
            configuration.showsCursor = false
            let stream = SCStream(filter: filter, configuration: configuration, delegate: share)
            do {
                try stream.addStreamOutput(share, type: .screen, sampleHandlerQueue: share.sampleQueue)
                try await stream.startCapture()
                guard share.window == window.id else {
                    try? await stream.stopCapture()
                    return
                }
                share.stream = stream
            } catch {
                Self.logger.error("Failed to start share stream for window \(window.id): \(error.localizedDescription)")
                if share.window == window.id { share.window = nil }
            }
        }
    }

    func end() {
        window = nil
        follow { share in
            guard share.window == nil, let stream = share.stream else { return }
            share.stream = nil
            do {
                try await stream.stopCapture()
            } catch {
                Self.logger.error("Failed to stop share stream: \(error.localizedDescription)")
            }
        }
    }

    func handleStreamStop(_ stoppedStream: any WindowShareStream, isUserStopped: Bool) {
        guard self.stream === stoppedStream else { return }
        (self.stream, window) = (nil, nil)
        if isUserStopped { onStop() }
    }

    func installStream(_ stream: any WindowShareStream, for windowID: CGWindowID) {
        self.window = windowID
        self.stream = stream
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
        if !isPersons {
            Self.logger.error("Share stream stopped with error: \(error.localizedDescription)")
        }
        Task { @MainActor in
            self.handleStreamStop(stream, isUserStopped: isPersons)
        }
    }

    nonisolated func stream(
        _ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType
    ) {}
}
