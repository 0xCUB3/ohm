import Foundation
import OhmCore
import Synchronization
import Testing

@testable import OhmDeviceLink
@testable import OhmDeviceLinkHost

@Suite("Linked Takeover Protocol & Unicast Isolation")
struct LinkedTakeoverTests {
    // MARK: - Types

    private final class LoopbackPipe: LinkPipe, @unchecked Sendable {
        let routeKind: LinkRouteKind = .bonjourLAN
        private let incoming: AsyncStream<Data>
        private var iterator: AsyncStream<Data>.Iterator
        private let peerContinuation: AsyncStream<Data>.Continuation
        private let ownContinuation: AsyncStream<Data>.Continuation
        private let closed = Mutex(false)

        private init(
            incoming: AsyncStream<Data>,
            ownContinuation: AsyncStream<Data>.Continuation,
            peerContinuation: AsyncStream<Data>.Continuation
        ) {
            self.incoming = incoming
            self.iterator = incoming.makeAsyncIterator()
            self.ownContinuation = ownContinuation
            self.peerContinuation = peerContinuation
        }

        static func makePair() -> (LoopbackPipe, LoopbackPipe) {
            let (s1, c1) = AsyncStream<Data>.makeStream()
            let (s2, c2) = AsyncStream<Data>.makeStream()
            return (
                LoopbackPipe(incoming: s1, ownContinuation: c1, peerContinuation: c2),
                LoopbackPipe(incoming: s2, ownContinuation: c2, peerContinuation: c1)
            )
        }

        func sendFrame(_ data: Data) async throws {
            guard !closed.withLock({ $0 }) else { throw DeviceLinkError.transportClosed }
            peerContinuation.yield(data)
        }

        func receiveFrame() async throws -> Data {
            guard let next = await iterator.next() else { throw DeviceLinkError.transportClosed }
            return next
        }

        func close() async {
            let first = closed.withLock { value -> Bool in
                if value { return false }
                value = true
                return true
            }
            guard first else { return }
            ownContinuation.finish()
            peerContinuation.finish()
        }
    }

    private final class InMemoryListener: LinkListenerTransport, @unchecked Sendable {
        let supportedKinds: Set<LinkRouteKind> = [.bonjourLAN]
        private let continuationBox = Mutex<AsyncThrowingStream<any LinkPipe, Error>.Continuation?>(nil)

        func dial(_ route: LinkRoute) async throws -> any LinkPipe {
            throw DeviceLinkError.transportClosed
        }

        func listen(serviceName: String, deviceKind: DeviceKind, fingerprintPrefix: String) -> AsyncThrowingStream<
            any LinkPipe, Error
        > {
            let (stream, continuation) = AsyncThrowingStream<any LinkPipe, Error>.makeStream()
            continuationBox.withLock { $0 = continuation }
            return stream
        }

        func stopListening() async {
            let cont = continuationBox.withLock { c -> AsyncThrowingStream<any LinkPipe, Error>.Continuation? in
                defer { c = nil }
                return c
            }
            cont?.finish()
        }

        func accept() -> any LinkPipe {
            let (clientPipe, serverPipe) = LoopbackPipe.makePair()
            continuationBox.withLock { _ = $0?.yield(serverPipe) }
            return clientPipe
        }
    }

    /// Turns every call down in its own words.
    private struct RefusingCapability: LinkCapability {
        let id = TakeoverWire.capabilityID
        let refusal: String

        func minimumScope(for method: String) -> DeviceLinkScope { .tabsOnly }
        func serve(_ call: LinkCall, peer: PeerContext) async throws -> LinkReply {
            throw DeviceLinkError.requestFailed(refusal)
        }
    }

    /// Opens one takeover for whoever asks, and keeps what it was told.
    @MainActor
    private final class TakeoverHostStub: TakeoverHosting {
        let takeoverID = UUID()
        private(set) var openedPeer: PeerContext?
        private(set) var codes: [String] = []

        nonisolated init() {}

        func listSurfaces(_: RemoteAgentSurfacesRequest, peer: PeerContext) -> RemoteAgentSurfacesResponse {
            .init(surfaces: [])
        }
        func closeSurface(_: RemoteCloseSurfaceRequest, peer: PeerContext) -> Bool { false }
        func watchPreviews(_: PreviewWatchRequest, peer: PeerContext) -> Bool { false }
        func open(_: TakeoverOpenRequest, peer: PeerContext) -> TakeoverOpenResponse {
            openedPeer = peer
            return .init(
                takeoverID: takeoverID, geometryGeneration: 1, contentWidth: 1280, contentHeight: 800,
                siteHost: "example.com", title: "Sign In", hostName: "Host Mac", isWaitingApproval: true)
        }
        func update(_: TakeoverUpdateRequest, peer: PeerContext) -> TakeoverUpdateResponse {
            .init(accepted: true, geometryGeneration: 1)
        }
        func submitCode(_ request: TakeoverSubmitCodeRequest, peer: PeerContext) -> TakeoverSubmitCodeResponse {
            codes.append(request.code)
            return .init(accepted: true)
        }
        func stop(_: TakeoverStopRequest, peer: PeerContext) -> Bool { true }
    }

    // MARK: - Tests

    @Test("A host that turns a call down is quoted, and only a failed handshake casts doubt on who it is")
    func aRefusedCallKeepsTheHostsWords() async throws {
        let refusal = "This page or app window isn’t available for remote Live Page."
        let (clientPipe, hostPipe) = LoopbackPipe.makePair()
        async let hostChannel = SecureChannel.establish(
            over: hostPipe, localIdentity: DeviceIdentity(name: "Mac", kind: .macDesktop), isInitiator: false)
        async let clientChannel = SecureChannel.establish(
            over: clientPipe, localIdentity: DeviceIdentity(name: "iPad", kind: .iPad), isInitiator: true)
        let host = LinkSession(channel: try await hostChannel, grantedScope: .approve)
        let session = LinkSession(channel: try await clientChannel, grantedScope: .approve)
        await host.register(RefusingCapability(refusal: refusal))
        await host.start()
        await session.start()

        let error = await #expect(throws: DeviceLinkError.self) {
            _ = try await DeviceLinkClient(session: session).openTakeover(
                TakeoverOpenRequest(target: .chat(chatID: UUID()), viewportWidth: 800, viewportHeight: 600))
        }
        #expect(error == .requestFailed(refusal))
        #expect(error?.localizedDescription == refusal)
        #expect(DeviceLinkError.handshakeFailed("bad key").localizedDescription.hasPrefix("Could not verify"))
        await session.close()
        await host.close()
    }

    @Test("Unicast takeover frames reach only the owning peer session and reject competing or reconnected sessions")
    func unicastIsolatesCompetingAndReconnectedPeers() async throws {
        let hostID = DeviceIdentity(name: "Host Mac", kind: .macDesktop)
        let peerA = DeviceIdentity(name: "MacBook Pro", kind: .macBook)
        let peerB = DeviceIdentity(name: "iPhone", kind: .iPhone)

        let peers = Mutex<[String: LinkedDevice]>([
            peerA.fingerprint: LinkedDevice(
                id: peerA.deviceID, name: peerA.name, kind: peerA.kind,
                publicKeyFingerprint: peerA.fingerprint, publicKeyData: peerA.publicKeyData,
                grantedScope: .approve, allowsRemoteTakeover: true),
            peerB.fingerprint: LinkedDevice(
                id: peerB.deviceID, name: peerB.name, kind: peerB.kind,
                publicKeyFingerprint: peerB.fingerprint, publicKeyData: peerB.publicKeyData,
                grantedScope: .approve, allowsRemoteTakeover: true),
        ])

        let endedSessions = Mutex<[(String, UUID)]>([])
        let host = TakeoverHostStub()
        let takeoverID = host.takeoverID

        let listener = InMemoryListener()
        let server = DeviceLinkHostServer(
            identity: hostID,
            transport: listener,
            lookupPeer: { fp in peers.withLock { $0[fp] } },
            onPeerPaired: { _ in },
            onSessionEnded: { fp, sid, _ in
                endedSessions.withLock { $0.append((fp, sid)) }
            }
        )
        await server.register(TakeoverLinkCapability(host: host))
        await server.startHosting()
        defer { Task { await server.stopHosting() } }

        func connect(_ identity: DeviceIdentity) async throws -> (LinkSession, DeviceLinkClient) {
            let pipe = listener.accept()
            let channel = try await SecureChannel.establish(
                over: pipe, localIdentity: identity, isInitiator: true, expectedPeerFingerprint: hostID.fingerprint)
            let session = LinkSession(channel: channel, grantedScope: .approve)
            await session.start()
            return (session, DeviceLinkClient(session: session))
        }

        let (sessionA1, clientA1) = try await connect(peerA)
        let (sessionB, _) = try await connect(peerB)
        defer {
            Task {
                await sessionA1.close()
                await sessionB.close()
            }
        }

        let eventsA1 = await sessionA1.subscribeEvents(capability: TakeoverWire.capabilityID, sessionID: takeoverID)
        let eventsB = await sessionB.subscribeEvents(capability: TakeoverWire.capabilityID, sessionID: takeoverID)

        let openReply = try await clientA1.openTakeover(
            TakeoverOpenRequest(
                target: .approval(chatID: UUID(), approvalID: UUID()),
                viewportWidth: 1000, viewportHeight: 700))
        #expect(openReply.takeoverID == takeoverID)
        let owningContext = try #require(await host.openedPeer)

        let ended = TakeoverEndedEvent(takeoverID: takeoverID, reason: .hostStopped)
        let wire = try TakeoverWire.encodeEnded(ended)

        let sent = await server.emitUnicastEvent(
            wire,
            toPeerFingerprint: owningContext.publicKeyFingerprint,
            sessionID: owningContext.sessionID
        )
        #expect(sent)

        // Peer A1 receives the unicast ended event.
        var iterA1 = eventsA1.makeAsyncIterator()
        let firstA1 = await iterA1.next().flatMap(TakeoverWire.decode)
        #expect(firstA1 == .ended(ended))

        // Legacy takeover frame events are ignored, and never sent, with remote takeover on or off.
        let frame = LinkStreamEvent(
            capability: TakeoverWire.capabilityID, sessionID: takeoverID, kind: "takeover.frame",
            payload: Data([0xFF, 0xD8, 0xFF, 0xD9]), sequence: 1)
        #expect(TakeoverWire.decode(frame) == nil)
        for isAllowed in [true, false] {
            peers.withLock { $0[peerA.fingerprint]?.allowsRemoteTakeover = isAllowed }
            for permission in [DeviceLinkHostServer.UnicastPermission.scopeOnly, .takeover] {
                #expect(
                    await !server.emitUnicastEvent(
                        frame, toPeerFingerprint: owningContext.publicKeyFingerprint,
                        sessionID: owningContext.sessionID, permission: permission))
            }
        }
        // That a session ended is told even so.
        #expect(
            await server.emitUnicastEvent(
                wire, toPeerFingerprint: owningContext.publicKeyFingerprint, sessionID: owningContext.sessionID,
                permission: .scopeOnly))
        peers.withLock { $0[peerA.fingerprint]?.allowsRemoteTakeover = true }

        // Peer B MUST NOT receive Peer A1's unicast event.
        let receivedOnB = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                var iter = eventsB.makeAsyncIterator()
                return (await iter.next()) != nil
            }
            group.addTask {
                try? await Task.sleep(for: .milliseconds(120))
                return false
            }
            let result = await group.next() ?? false
            group.cancelAll()
            return result
        }
        #expect(!receivedOnB)

        // Reconnecting Peer A with a new session displaces A1 and invalidates A1's sessionID.
        let (sessionA2, _) = try await connect(peerA)
        defer { Task { await sessionA2.close() } }
        try? await Task.sleep(for: .milliseconds(50))

        let sentToOldSession = await server.emitUnicastEvent(
            wire,
            toPeerFingerprint: owningContext.publicKeyFingerprint,
            sessionID: owningContext.sessionID
        )
        #expect(!sentToOldSession)
        #expect(endedSessions.withLock { $0.contains { $0.0 == peerA.fingerprint && $0.1 == owningContext.sessionID } })
    }

    @Test(
        "TakeoverLinkCapability denies peers without allowsRemoteTakeover even at approve scope and enforces mid-stream revoke"
    )
    func deniesWhenTakeoverPermissionDisabled() async throws {
        let hostID = DeviceIdentity(name: "Host Mac", kind: .macDesktop)
        let peer = DeviceIdentity(name: "iPad", kind: .iPad)

        let peers = Mutex<[String: LinkedDevice]>([
            peer.fingerprint: LinkedDevice(
                id: peer.deviceID, name: peer.name, kind: peer.kind,
                publicKeyFingerprint: peer.fingerprint, publicKeyData: peer.publicKeyData,
                grantedScope: .approve, allowsRemoteTakeover: false)
        ])

        let listener = InMemoryListener()
        let server = DeviceLinkHostServer(
            identity: hostID,
            transport: listener,
            lookupPeer: { fp in peers.withLock { $0[fp] } },
            onPeerPaired: { _ in }
        )
        let host = TakeoverHostStub()
        await server.register(TakeoverLinkCapability(host: host))
        await server.startHosting()
        defer { Task { await server.stopHosting() } }

        let pipe = listener.accept()
        let channel = try await SecureChannel.establish(
            over: pipe, localIdentity: peer, isInitiator: true, expectedPeerFingerprint: hostID.fingerprint)
        let session = LinkSession(channel: channel, grantedScope: .approve)
        await session.start()
        defer { Task { await session.close() } }
        let client = DeviceLinkClient(session: session)

        // Refused while allowsRemoteTakeover == false.
        await #expect(throws: Error.self) {
            _ = try await client.openTakeover(
                TakeoverOpenRequest(target: .chat(chatID: UUID()), viewportWidth: 800, viewportHeight: 600))
        }

        // Enabling allowsRemoteTakeover permits code submission directly to the human-only boundary.
        peers.withLock { $0[peer.fingerprint]?.allowsRemoteTakeover = true }
        let codeReply = try await client.submitTakeoverCode(
            TakeoverSubmitCodeRequest(chatID: UUID(), approvalID: UUID(), code: "482913"))
        #expect(codeReply.accepted)
        #expect(await host.codes == ["482913"])

        // Turning off allowsRemoteTakeover immediately refuses further updates.
        peers.withLock { $0[peer.fingerprint]?.allowsRemoteTakeover = false }
        await server.updatePeerTakeoverPermission(id: peer.deviceID, allowed: false)
        await #expect(throws: Error.self) {
            _ = try await client.updateTakeover(
                TakeoverUpdateRequest(takeoverID: UUID(), geometryGeneration: 1))
        }
    }

    @Test("AgentRelayCapability wires remote revokeLease and restoreLease RPCs")
    func remoteLeaseRevokeAndRestore() async throws {
        let hostID = DeviceIdentity(name: "Host Mac", kind: .macDesktop)
        let peer = DeviceIdentity(name: "iPhone", kind: .iPhone)
        let peers = Mutex<[String: LinkedDevice]>([
            peer.fingerprint: LinkedDevice(
                id: peer.deviceID, name: peer.name, kind: peer.kind,
                publicKeyFingerprint: peer.fingerprint, publicKeyData: peer.publicKeyData,
                grantedScope: .approve, allowsRemoteTakeover: false)
        ])

        let leaseActions = Mutex<[String]>([])
        let targetSessionID = UUID()
        let listener = InMemoryListener()
        let server = DeviceLinkHostServer(
            identity: hostID,
            transport: listener,
            lookupPeer: { fp in peers.withLock { $0[fp] } },
            onPeerPaired: { _ in }
        )
        await server.register(
            RelayStub(
                onRevokeLease: { id in
                    leaseActions.withLock { $0.append("revoke:\(id.uuidString)") }
                    return id == targetSessionID
                },
                onRestoreLease: { id in
                    leaseActions.withLock { $0.append("restore:\(id.uuidString)") }
                    return id == targetSessionID
                }
            ).capability
        )
        await server.startHosting()
        defer { Task { await server.stopHosting() } }

        let pipe = listener.accept()
        let channel = try await SecureChannel.establish(
            over: pipe, localIdentity: peer, isInitiator: true, expectedPeerFingerprint: hostID.fingerprint)
        let session = LinkSession(channel: channel, grantedScope: .approve)
        await session.start()
        defer { Task { await session.close() } }
        let client = DeviceLinkClient(session: session)

        #expect(try await client.revokeLease(sessionID: targetSessionID))
        #expect(try await client.restoreLease(sessionID: targetSessionID))
        #expect(
            leaseActions.withLock { $0 }
                == ["revoke:\(targetSessionID.uuidString)", "restore:\(targetSessionID.uuidString)"])
    }

    @Test("Updates from a Mac that names no site or field still decode, and an older Mac still reads new typing")
    func updatesDecodeAcrossVersions() throws {
        let old = #"{"accepted":true,"geometryGeneration":3,"textInputFocused":true,"rejectedStaleGeometry":false}"#
        let response = try JSONDecoder().decode(TakeoverUpdateResponse.self, from: Data(old.utf8))
        #expect(response == TakeoverUpdateResponse(accepted: true, geometryGeneration: 3, textInputFocused: true))
        #expect(response.siteOrigin == nil)
        #expect(response.textInputKind == nil)
        #expect(response.textInputRect == nil)
        #expect(response.textInputBlocked == nil)
        #expect(response.supportsCredentialFill == nil)

        // An unknown future field kind falls back to nil without breaking the stream.
        let futureKind =
            #"{"accepted":true,"geometryGeneration":4,"textInputFocused":true,"rejectedStaleGeometry":false,"textInputKind":"futurePasskeyPrompt"}"#
        let futureResponse = try JSONDecoder().decode(TakeoverUpdateResponse.self, from: Data(futureKind.utf8))
        #expect(futureResponse.accepted && futureResponse.textInputKind == nil)

        let rich = TakeoverUpdateResponse(
            accepted: true, geometryGeneration: 5, textInputFocused: true,
            textInputPoint: TakeoverPoint(u: 0.4, v: 0.3),
            textInputRect: TakeoverRect(u: 0.2, v: 0.25, width: 0.4, height: 0.08),
            textInputKind: .currentPassword, textInputHasUsername: true, textInputHasPassword: true,
            textInputBlocked: false, siteHost: "example.com", siteOrigin: "https://example.com",
            supportsCredentialFill: true)
        #expect(try JSONDecoder().decode(TakeoverUpdateResponse.self, from: JSONEncoder().encode(rich)) == rich)

        struct OlderEvent: Decodable {
            let kind: TakeoverInputEvent.Kind
            let modifiers: UInt64
            let text: String?
        }
        let event = TakeoverInputEvent(
            kind: .text, text: "a", secretOrigin: "https://example.com", secretRole: .password)
        #expect(try JSONDecoder().decode(OlderEvent.self, from: JSONEncoder().encode(event)).text == "a")
        let typed = #"{"kind":"text","modifiers":0,"text":"a"}"#
        #expect(
            try JSONDecoder().decode(TakeoverInputEvent.self, from: Data(typed.utf8))
                == TakeoverInputEvent(kind: .text, text: "a"))
    }

    @Test("A simulator travels as its own kind, and only to a device that says it knows the kind")
    func simulatorsTravelOnlyToDevicesThatKnowThem() throws {
        let surface = RemoteAgentSurface(
            id: UUID(), kind: .device, title: "iPhone 17", siteHost: "iOS 27.2", bundleID: "ios", isWorking: true)
        let response = RemoteAgentSurfacesResponse(surfaces: [surface])
        let wire = try JSONEncoder().encode(response)
        #expect(String(decoding: wire, as: UTF8.self).contains(#""kind":"device""#))
        #expect(try JSONDecoder().decode(RemoteAgentSurfacesResponse.self, from: wire) == response)

        let asked = try JSONEncoder().encode(RemoteAgentSurfacesRequest(chatID: UUID()))
        #expect(try JSONDecoder().decode(RemoteAgentSurfacesRequest.self, from: asked).acceptsDevices == true)
        let older = #"{"chatID":"\#(UUID().uuidString)","includePreviews":true}"#
        #expect(
            try JSONDecoder().decode(RemoteAgentSurfacesRequest.self, from: Data(older.utf8)).acceptsDevices == nil)
    }

    @Test("Takeover DTOs validate normalized coordinates and approval SignInNeed")
    func takeoverDTOValidation() throws {
        // Coordinate boundary validation.
        #expect(TakeoverInputEvent(kind: .pointerDown, u: 0.5, v: 0.5).hasValidNormalizedPoint)
        #expect(!TakeoverInputEvent(kind: .pointerDown, u: -0.01, v: 0.5).hasValidNormalizedPoint)
        #expect(!TakeoverInputEvent(kind: .pointerDown, u: 1.01, v: 0.5).hasValidNormalizedPoint)
        #expect(!TakeoverInputEvent(kind: .pointerDown, u: .nan, v: 0.5).hasValidNormalizedPoint)
        #expect(!TakeoverInputEvent(kind: .pointerDown, u: .infinity, v: 0.5).hasValidNormalizedPoint)

        // RemoteChatApproval carries typed SignInNeed & canTakeover cleanly.
        let approval = RemoteChatApproval(
            id: UUID(), summary: "Enter code", site: "github.com",
            toolName: "browser_wait_for_sign_in", signInNeed: .code, canTakeover: true)
        let decoded = try JSONDecoder().decode(RemoteChatApproval.self, from: try JSONEncoder().encode(approval))
        #expect(decoded.signInNeed == .code)
        #expect(decoded.canTakeover == true)
    }
}
