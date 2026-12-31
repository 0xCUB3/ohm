#if os(macOS)
    import Foundation
    import OhmCore
    import Synchronization

    /// What a media session shows, which decides whose permission it needs.
    public enum MediaPurpose: Sendable {
        case screenShare
        case livePage

        package func isAllowed(for peer: LinkedDevice) -> Bool {
            guard peer.grantedScope >= .approve else { return false }
            return switch self {
            case .screenShare: peer.allowsScreenSharing
            case .livePage: peer.allowsRemoteTakeover
            }
        }
    }

    /// What carries one session's bytes to its viewer, in order.
    package protocol MediaChannel: AnyObject, Sendable {
        /// How many frames may be under way before the next one waits for an acknowledgment.
        var window: Int { get }
        var maxFrameBytes: Int { get }
        func send(_ frame: Data)
        func cancel()
    }

    /// The writer of one live viewing. Closing it ends that viewing and no other, and once closed it sends nothing more,
    /// whoever still holds it.
    public final class MediaHostSession: Sendable {
        // MARK: - Types

        private struct State {
            var channel: (any MediaChannel)?
            /// The frames sent that the viewer hasn't acknowledged, oldest first.
            var outstanding: [(sequence: UInt32, capturedAtNs: UInt64)] = []
            var isClosed = false
            var hasDelivered = false
        }

        // MARK: - Variables

        public let offer: MediaSessionOffer
        package let peer: PeerContext?
        package let purpose: MediaPurpose
        private let state = Mutex(State())
        private let onConnected: @Sendable () -> Void
        private let onFeedback: @Sendable (MediaFeedback) -> Void
        private let onClosed: @Sendable () -> Void
        private let onEnded: @Sendable (MediaHostSession) -> Void

        /// Whether a viewer is attached and keeps up, so the next frame is worth encoding.
        public var hasCapacity: Bool {
            state.withLock { !$0.isClosed && $0.outstanding.count < ($0.channel?.window ?? 0) }
        }

        /// Whether any video ever reached the viewer.
        public var hasDelivered: Bool { state.withLock { $0.hasDelivered } }

        // MARK: - Initializers

        init(
            offer: MediaSessionOffer, peer: PeerContext?, purpose: MediaPurpose,
            onConnected: @escaping @Sendable () -> Void, onFeedback: @escaping @Sendable (MediaFeedback) -> Void,
            onClosed: @escaping @Sendable () -> Void, onEnded: @escaping @Sendable (MediaHostSession) -> Void
        ) {
            (self.offer, self.peer, self.purpose) = (offer, peer, purpose)
            (self.onConnected, self.onFeedback, self.onClosed, self.onEnded) = (
                onConnected, onFeedback, onClosed, onEnded
            )
        }

        // MARK: - Actions

        /// Sends `frame` after those before it, or answers false when it can't go out. The frames after one that didn't
        /// build on nothing the viewer has, so the next has to be a whole picture.
        @discardableResult
        public func send(_ frame: MediaFrame) -> Bool {
            guard let bytes = frame.encode() else { return false }
            let channel = state.withLock { state -> (any MediaChannel)? in
                guard !state.isClosed, let channel = state.channel, state.outstanding.count < channel.window,
                    bytes.count <= channel.maxFrameBytes
                else { return nil }
                state.outstanding.append((frame.sequence, frame.captureHostTimeNs))
                return channel
            }
            channel?.send(bytes)
            return channel != nil
        }

        /// Ends the session at once. The host ended it, so `onClosed` isn't called.
        public func close() { _ = end(over: nil) }

        /// Whether `channel` is still the way to the viewer, so what waits in it may go out.
        package func carries(_ channel: any MediaChannel) -> Bool { state.withLock { $0.channel === channel } }

        package var isClosed: Bool { state.withLock { $0.isClosed } }

        /// Makes `channel` the way to the viewer. Only the authenticated peer may replace one, as when UDP failed it.
        package func attach(_ channel: any MediaChannel, replacing: Bool) -> Bool {
            let (isAttached, replaced) = state.withLock { state -> (Bool, (any MediaChannel)?) in
                guard !state.isClosed, replacing || state.channel == nil else { return (false, nil) }
                defer { (state.channel, state.outstanding) = (channel, []) }
                return (true, state.channel)
            }
            replaced?.cancel()
            if isAttached { onConnected() }
            return isAttached
        }

        package func take(_ feedback: MediaFeedback, from channel: any MediaChannel) {
            let isCurrent = state.withLock { state in
                guard !state.isClosed, state.channel === channel else { return false }
                if feedback.ackedSequence > 0 {
                    // Only a frame that was sent can have arrived.
                    let index = state.outstanding.firstIndex {
                        $0 == (feedback.ackedSequence, feedback.echoHostTimeNs)
                    }
                    guard let index else { return false }
                    state.outstanding.remove(at: index)
                    state.hasDelivered = true
                }
                return true
            }
            if isCurrent { onFeedback(feedback) }
        }

        /// `channel` went away, which ends the session unless another took its place.
        package func channelEnded(_ channel: any MediaChannel) { if end(over: channel) { onClosed() } }

        /// Ends the session, or only if `departing` is what carries it when one is given. Whether it is and that it ends
        /// are one step, so a channel attached meanwhile is never the one that closes.
        private func end(over departing: (any MediaChannel)?) -> Bool {
            let (isEnding, channel) = state.withLock { state -> (Bool, (any MediaChannel)?) in
                guard !state.isClosed, departing == nil || state.channel === departing else { return (false, nil) }
                defer { (state.isClosed, state.channel) = (true, nil) }
                return (true, state.channel)
            }
            channel?.cancel()
            if isEnding { onEnded(self) }
            return isEnding
        }
    }
#endif
