import Foundation
import OhmCore
import Testing

@testable import OhmDeviceLink
@testable import OhmDeviceLinkHost

@Suite("Screen sharing authorization and routing")
struct LinkedScreenShareTests {
    // MARK: - Types

    @MainActor
    private final class Host: ScreenShareHosting {
        let grantID = UUID()
        let catalogID = UUID()
        let streamID = UUID()
        var owner: PeerContext?
        var stopped = false
        var cancelled = false

        func status(for peer: PeerContext) -> ScreenShareStatusResponse {
            .init(availability: .available, canControl: true)
        }

        func request(_ request: ScreenShareRequest, peer: PeerContext) async -> ScreenShareRequestResponse {
            owner = peer
            return .init(requestID: request.requestID, availability: .available, grantID: grantID, mode: request.mode)
        }

        func sources(_ request: ScreenShareSourcesRequest, peer: PeerContext) async throws -> ScreenShareSourcesResponse
        {
            guard request.grantID == grantID else { throw ScreenShareAvailability.expired }
            return .init(catalogID: catalogID, displays: [], windows: [], tabs: [])
        }

        func open(_ request: ScreenShareOpenRequest, peer: PeerContext) async throws -> ScreenShareOpenResponse {
            guard request.catalogID == catalogID else { throw ScreenShareAvailability.staleCatalog }
            return .init(
                takeoverID: streamID, geometryGeneration: 1, contentWidth: 1920, contentHeight: 1080,
                title: "Desktop", mode: .view)
        }

        func switchSource(_ request: ScreenShareSwitchRequest, peer: PeerContext) async throws
            -> ScreenShareOpenResponse
        {
            .init(
                takeoverID: request.takeoverID, geometryGeneration: request.geometryGeneration + 1,
                contentWidth: 800, contentHeight: 600, title: "Window", mode: .view)
        }

        func setMode(_ request: ScreenShareModeRequest, peer: PeerContext) async throws -> ScreenShareMode {
            guard request.takeoverID == streamID, request.grantID == grantID else {
                throw ScreenShareAvailability.unauthorized
            }
            return request.mode
        }

        func update(_ request: TakeoverUpdateRequest, peer: PeerContext) async -> TakeoverUpdateResponse {
            .init(accepted: request.events.isEmpty, geometryGeneration: request.geometryGeneration)
        }

        func stop(_ request: ScreenShareStopRequest, peer: PeerContext) -> Bool {
            stopped = request.takeoverID == streamID
            return stopped
        }

        func cancel(_ request: ScreenShareCancelRequest, peer: PeerContext) -> Bool {
            cancelled = request.grantID == grantID
            return cancelled
        }
    }

    // MARK: - Actions - Privacy

    @Test func pairingMigrationKeepsLivePageSeparate() throws {
        let original = LinkedDevice(
            name: "Phone", kind: .iPhone, publicKeyFingerprint: "fingerprint",
            grantedScope: .fullControl, allowsRemoteTakeover: true)
        let data = try JSONEncoder().encode(original)
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "allowsScreenSharing")
        json.removeValue(forKey: "allowsScreenControl")
        var peer = try JSONDecoder().decode(LinkedDevice.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(peer.allowsRemoteTakeover && !peer.allowsScreenSharing && !peer.allowsScreenControl)
        peer.allowsScreenSharing = true
        peer.allowsScreenControl = true
        peer.allowsRemoteTakeover = false
        let saved = try DeviceLinkCodec.decode(LinkedDevice.self, from: DeviceLinkCodec.encode(peer))
        #expect(saved.allowsScreenSharing && saved.allowsScreenControl && !saved.allowsRemoteTakeover)
        let downgraded = LinkedDevice(
            name: "Phone", kind: .iPhone, publicKeyFingerprint: "fingerprint",
            grantedScope: .approve, allowsScreenSharing: false, allowsScreenControl: true)
        #expect(!downgraded.allowsScreenControl)
    }

    @Test func screenShareStatusAndSourcesStayBackwardCompatible() throws {
        let oldStatusJSON = Data(#"{"availability":"available","version":1,"canControl":true}"#.utf8)
        let oldStatus = try JSONDecoder().decode(ScreenShareStatusResponse.self, from: oldStatusJSON)
        #expect(oldStatus.availability == .available && oldStatus.canControl)
        #expect(oldStatus.controlAllowed == nil)
        #expect(oldStatus.hasAccessibility == nil && oldStatus.hasScreenRecording == nil)

        let richStatus = ScreenShareStatusResponse(
            availability: .available, canControl: true, controlAllowed: true, hasAccessibility: true,
            hasScreenRecording: false)
        let roundTrippedStatus = try DeviceLinkCodec.decode(
            ScreenShareStatusResponse.self, from: DeviceLinkCodec.encode(richStatus))
        #expect(roundTrippedStatus == richStatus)

        let oldSourcesJSON = Data(#"{"catalogID":"\#(UUID().uuidString)","displays":[],"windows":[],"tabs":[]}"#.utf8)
        let oldSources = try JSONDecoder().decode(ScreenShareSourcesResponse.self, from: oldSourcesJSON)
        #expect(oldSources.screenRecordingMissing == nil)

        let richSources = ScreenShareSourcesResponse(
            catalogID: UUID(), displays: [], windows: [], tabs: [], screenRecordingMissing: true)
        let roundTrippedSources = try DeviceLinkCodec.decode(
            ScreenShareSourcesResponse.self, from: DeviceLinkCodec.encode(richSources))
        #expect(roundTrippedSources == richSources)
    }

    @Test func controlPersistsAcrossReconnectAndViewNeverGrantsControl() {
        let gate = LinkedScreenShareGate()
        let deviceID = UUID()
        let viewOnly = PeerContext(
            peerID: deviceID, peerName: "MacBook", peerKind: .macBook, publicKeyFingerprint: "key-1",
            effectiveScope: .approve, sessionID: UUID(), allowsScreenSharing: true, allowsScreenControl: false)
        #expect(viewOnly.allowsScreenSharing && !viewOnly.allowsScreenControl)
        #expect(
            !gate.allowsInput(
                authorized: true, control: viewOnly.allowsScreenControl, authenticated: true,
                sameStream: true, sameGeneration: true))

        // Reconnect uses a new sessionID with the same peer key; persistent control stays bound to that key.
        let allowed = LinkedDevice(
            id: deviceID, name: "MacBook", kind: .macBook, publicKeyFingerprint: "key-1",
            grantedScope: .approve, allowsScreenSharing: true, allowsScreenControl: true)
        let reconnected = PeerContext(
            peerID: allowed.id, peerName: allowed.name, peerKind: allowed.kind,
            publicKeyFingerprint: allowed.publicKeyFingerprint, effectiveScope: allowed.grantedScope,
            sessionID: UUID(), allowsScreenSharing: allowed.allowsScreenSharing,
            allowsScreenControl: allowed.allowsScreenControl)
        #expect(reconnected.allowsScreenControl)
        #expect(
            gate.allowsInput(
                authorized: true, control: reconnected.allowsScreenControl, authenticated: true,
                sameStream: true, sameGeneration: true))

        // A changed key (re-paired device with same ID) must not keep old control permission.
        let changedKey = LinkedDevice(
            id: deviceID, name: "MacBook", kind: .macBook, publicKeyFingerprint: "key-2",
            grantedScope: .approve)
        #expect(!changedKey.allowsScreenSharing && !changedKey.allowsScreenControl)
    }

    @Test func catalogRejectsStaleOrReassignedSources() {
        let device = UUID()
        let link = UUID()
        let grant = UUID()
        let window = UUID()
        let start = ContinuousClock.now
        func peer(_ fingerprint: String = "owner", session: UUID? = nil) -> PeerContext {
            .init(
                peerID: device, peerName: "Phone", peerKind: .iPhone, publicKeyFingerprint: fingerprint,
                effectiveScope: .approve, sessionID: session ?? link, allowsScreenSharing: true)
        }
        let catalog = ScreenShareCatalog(owner: peer(), grantID: grant, targets: [.window(window)], now: start)
        func permits(
            _ other: PeerContext, id: UUID? = nil, grantID: UUID? = nil, target: ScreenShareTarget? = nil,
            sameProcess: Bool = true, age: Duration = .zero
        ) -> Bool {
            catalog.allows(
                target ?? .window(window), peer: other, grantID: grantID ?? grant, catalogID: id ?? catalog.id,
                sameProcess: sameProcess, now: start + age)
        }
        #expect(permits(peer(), age: .seconds(59)))
        #expect(!permits(peer(), age: .seconds(60)))
        #expect(!permits(peer("stranger")))
        #expect(!permits(peer(session: UUID())))
        #expect(!permits(peer(), id: UUID()))
        #expect(!permits(peer(), grantID: UUID()))
        #expect(!permits(peer(), target: .display(window)))
        #expect(!permits(peer(), target: .tab(UUID())))
        #expect(!permits(peer(), sameProcess: false))
    }

    @Test func inputRequiresLiveAuthenticatedControlAndCurrentGeometry() {
        let gate = LinkedScreenShareGate()
        for mask in 0..<32 {
            let allowed = gate.allowsInput(
                authorized: mask & 1 != 0, control: mask & 2 != 0,
                authenticated: mask & 4 != 0, sameStream: mask & 8 != 0, sameGeneration: mask & 16 != 0)
            #expect(allowed == (mask == 31))
        }
        for mask in 0..<128 {
            let allowed = gate.allowsFrame(
                paired: mask & 1 != 0, approved: mask & 2 != 0, permitted: mask & 4 != 0,
                current: mask & 8 != 0, consent: mask & 16 != 0, sameOwner: mask & 32 != 0, eligible: mask & 64 != 0)
            #expect(allowed == (mask == 127))
        }
    }

    @Test func quartzPointsUseLogicalDisplayBoundsAndStayOnDisplay() {
        let bounds = CGRect(x: -1440, y: -400, width: 1440, height: 900)
        func map(_ u: Double, _ v: Double) -> CGPoint? {
            TakeoverInputEvent(kind: .pointerMove, u: u, v: v).displayPoint(in: bounds)
        }
        #expect(map(0, 0) == CGPoint(x: -1440, y: -400))
        #expect(map(0.5, 0.5) == CGPoint(x: -720, y: 50))
        #expect(map(1, 1) == CGPoint(x: -1, y: 499))
        #expect(map(-0.1, 1) == nil)
        #expect(map(0, .nan) == nil)
        #expect(map(.infinity, 0) == nil)
        #expect(TakeoverInputEvent(kind: .pointerDown, u: 0, v: 0).displayPoint(in: .zero) == nil)
    }

    /// A click takes one round trip. What follows it waits, since the click may have put another app in front.
    @Test func aDesktopBatchHoldsOnePressWithItsRelease() {
        func length(_ events: TakeoverInputEvent...) -> Int { events.desktopBatchLength }
        let move = TakeoverInputEvent(kind: .pointerMove, u: 0.5, v: 0.5)
        let (down, up) = (TakeoverInputEvent(kind: .pointerDown), TakeoverInputEvent(kind: .pointerUp))
        let text = TakeoverInputEvent(kind: .text, text: "private")
        #expect(length(move, down, up, move) == 4)
        #expect(length(down, up, down, up) == 2)
        #expect(length(down, up, text) == 2)
        #expect(length(text, text) == 1)
        func key(_ kind: TakeoverInputEvent.Kind, _ code: UInt16) -> TakeoverInputEvent {
            .init(kind: kind, keyCode: code, modifiers: .command)
        }
        #expect(length(key(.keyDown, 55), key(.keyDown, 48), key(.keyUp, 48), key(.keyUp, 55), text) == 4)
    }

    // MARK: - Actions - Protocol

    @Test @MainActor func pinnedRPCsAndFramePermission() async throws {
        let identity = DeviceIdentity(name: "Mac", kind: .macDesktop)
        let remote = DeviceIdentity(name: "Phone", kind: .iPhone)
        let paired = LockedBox(
            LinkedDevice(
                id: remote.deviceID, name: remote.name, kind: remote.kind,
                publicKeyFingerprint: remote.fingerprint, publicKeyData: remote.publicKeyData,
                grantedScope: .approve, allowsRemoteTakeover: true))
        let listener = InMemoryListenerTransport()
        let server = DeviceLinkHostServer(
            identity: identity, transport: listener,
            lookupPeer: { _ in paired.value }, onPeerPaired: { _ in })
        let host = Host()
        await server.register(ScreenShareLinkCapability(host: host))
        await server.startHosting()
        defer { Task { await server.stopHosting() } }
        func connect() async throws -> LinkSession {
            let (client, incoming) = await InMemoryLinkPipe.makePair()
            listener.yield(incoming)
            let channel = try await SecureChannel.establish(
                over: client, localIdentity: remote, isInitiator: true,
                expectedPeerFingerprint: identity.fingerprint)
            let session = LinkSession(channel: channel, grantedScope: .approve)
            await session.start()
            return session
        }
        let session = try await connect()
        let client = DeviceLinkClient(session: session)
        let status = try await client.screenShareStatus()
        #expect(status.version == 1 && status.availability == .disabled)
        let request = ScreenShareRequest(mode: .view)
        await #expect(throws: Error.self) { try await client.requestScreenShare(request) }
        #expect(host.owner == nil)
        paired.mutate {
            $0.allowsScreenSharing = true
            $0.allowsRemoteTakeover = false
        }
        let response = try await client.requestScreenShare(request)
        let grant = try #require(response.grantID)
        let peer = try #require(host.owner)
        #expect(peer.allowsScreenSharing && !peer.allowsRemoteTakeover)
        let sources = try await client.screenShareSources(grantID: grant)
        await #expect(throws: ScreenShareAvailability.staleCatalog) {
            try await client.openScreenShare(.init(grantID: grant, catalogID: UUID(), target: .tab(UUID())))
        }
        let opened = try await client.openScreenShare(
            .init(
                grantID: grant, catalogID: sources.catalogID,
                target: .display(UUID())))
        let id = opened.takeoverID
        let events = await session.subscribeEvents(capability: ScreenShareWire.capabilityID, sessionID: id)
        let frameWire = LinkStreamEvent(
            capability: ScreenShareWire.capabilityID, sessionID: id,
            kind: ScreenShareWire.frameKind, payload: Data([1, 2, 3]), sequence: 1)
        func send(_ permission: DeviceLinkHostServer.UnicastPermission) async -> Bool {
            await server.emitUnicastEvent(
                frameWire, toPeerFingerprint: remote.fingerprint,
                sessionID: peer.sessionID, permission: permission)
        }
        #expect(await !send(.scopeOnly))
        #expect(await !send(.takeover))
        #expect(ScreenShareWire.decode(frameWire) == nil)
        let ended = TakeoverEndedEvent(takeoverID: id, reason: .userClosed)
        let endedWire = try ScreenShareWire.encodeEnded(ended)
        #expect(TakeoverWire.decode(endedWire) == nil)
        #expect(
            ScreenShareWire.decode(
                .init(
                    capability: endedWire.capability, sessionID: UUID(),
                    kind: endedWire.kind, payload: endedWire.payload)) == nil)
        let unrelated = try ScreenShareWire.encodeEnded(.init(takeoverID: id, reason: .userClosed))
        await server.broadcastEvent(unrelated)
        try #require(
            await server.emitUnicastEvent(
                endedWire, toPeerFingerprint: remote.fingerprint,
                sessionID: peer.sessionID, permission: .screenShare))
        var iterator = events.makeAsyncIterator()
        let received = await iterator.next()
        #expect(received.flatMap(ScreenShareWire.decode) == .ended(ended))
        let switched = try await client.switchScreenShare(
            .init(
                takeoverID: id, geometryGeneration: 1,
                grantID: grant, catalogID: sources.catalogID, target: .window(UUID())))
        #expect(switched.geometryGeneration == 2 && switched.takeoverID == id)
        // Control changes on the stream that is up, which keeps its ID and its video.
        let mode = try await client.setScreenShareMode(.init(takeoverID: id, grantID: grant, mode: .control))
        #expect(mode == .control)
        await #expect(throws: ScreenShareAvailability.unauthorized) {
            try await client.setScreenShareMode(.init(takeoverID: id, grantID: UUID(), mode: .control))
        }
        let ack = try await client.updateScreenShare(.init(takeoverID: id, geometryGeneration: 2))
        #expect(ack.accepted)
        try await client.stopScreenShare(takeoverID: id)
        try await client.cancelScreenShare(.init(requestID: request.requestID, grantID: grant))
        #expect(host.stopped && host.cancelled)
        paired.mutate {
            $0.allowsScreenSharing = false
            $0.allowsRemoteTakeover = true
        }
        #expect(await !send(.screenShare))
        #expect(await !send(.takeover))
        await #expect(throws: Error.self) { try await client.screenShareSources(grantID: grant) }
        paired.mutate {
            $0.allowsScreenSharing = true
            $0.grantedScope = .tabsOnly
        }
        #expect(await !send(.screenShare))
        paired.mutate { $0.grantedScope = .approve }
        let replacement = try await connect()
        _ = try await DeviceLinkClient(session: replacement).screenShareStatus()
        #expect(await !send(.screenShare))
        await replacement.close()
        await session.close()
    }
}
