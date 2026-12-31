#if os(macOS)
    import Foundation
    import OhmCore
    import OhmDeviceLink

    /// Carries a live video session over the Device Link connection when UDP doesn't get through. The viewer attaches
    /// with the token its offer came with, and only over the connection that offer was made on.
    public struct MediaLinkCapability: LinkCapability {
        // MARK: - Variables

        public let id = MediaWire.capabilityID
        private weak var server: DeviceLinkHostServer?

        // MARK: - Initializers

        public init(server: DeviceLinkHostServer) { self.server = server }

        // MARK: - Actions

        public func minimumScope(for method: String) -> DeviceLinkScope { .approve }

        public func serve(_ call: LinkCall, peer: PeerContext) async throws -> LinkReply {
            guard call.method == MediaWire.attachMethod, let server,
                let session = MediaHost.shared.session(for: call.payload),
                let channel = LinkMediaChannel(session, peer: peer, server: server), await channel.open()
            else { return .failure(callID: call.callID, message: "That video session is over.") }
            return LinkReply(callID: call.callID)
        }
    }

    /// One session's way to its viewer over the Device Link connection. Every frame asks again whether the peer still may.
    private final class LinkMediaChannel: MediaChannel {
        // MARK: - Variables

        /// Calls and answers share this connection, so few frames wait on it.
        let window = 3
        let maxFrameBytes = 3 * 1024 * 1024
        private let id: UUID
        private let peer: PeerContext
        private let server: DeviceLinkHostServer
        private let frames: AsyncStream<Data>.Continuation
        private let queued: AsyncStream<Data>
        private let session: MediaHostSession

        // MARK: - Initializers

        init?(_ session: MediaHostSession, peer: PeerContext, server: DeviceLinkHostServer) {
            guard let id = session.offer.linkID, session.peer?.isSameSession(as: peer) == true else { return nil }
            (self.id, self.session, self.peer, self.server) = (id, session, peer, server)
            (queued, frames) = AsyncStream.makeStream()
        }

        // MARK: - Actions

        func open() async -> Bool {
            let hears = await server.setMediaHandler(
                { [weak self] bytes in
                    guard let self else { return }
                    guard let bytes else { return session.channelEnded(self) }
                    if let feedback = MediaFeedback.decode(from: bytes) { session.take(feedback, from: self) }
                }, for: id, of: peer)
            guard hears, session.attach(self, replacing: true) else {
                await stopHearing()
                return false
            }
            Task { [self] in
                // What still waits when the session closes or goes another way is never sent.
                for await frame in queued where session.carries(self) {
                    guard await server.sendMedia(frame, for: id, to: peer, purpose: session.purpose) else { break }
                }
                session.channelEnded(self)
                await stopHearing()
            }
            return true
        }

        /// A channel that took this one's place hears by the same name, and goes on hearing.
        private func stopHearing() async {
            if session.isClosed { _ = await server.setMediaHandler(nil, for: id, of: peer) }
        }

        func send(_ frame: Data) { frames.yield(frame) }

        func cancel() { frames.finish() }
    }
#endif
