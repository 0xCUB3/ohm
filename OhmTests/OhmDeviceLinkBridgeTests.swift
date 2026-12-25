import Foundation
import OhmCore
import OhmDeviceLink
import XCTest

@testable import Ohm

@MainActor
final class OhmDeviceLinkBridgeTests: XCTestCase {
    private struct WireInvite: Encodable {
        let version: Int
        let hostID: UUID
        let hostName: String
        let hostKind: DeviceKind
        let fingerprint: String
        let publicKeyBase64: String
        let code: String
        let secretHex: String
        let routes: [OhmCore.LinkRoute]
        let expiresAt: Date
    }

    func testInviteHostNameSanitizesControlsBidiQuotesWhitespaceAndLength() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let future = now.addingTimeInterval(120)

        let noisyURL = try makeInviteURL(
            hostName: "  \u{202E}Mac\n\t\u{0000}\u{0007}\u{200B}\u{2066}\"mini\"\u{2069}\u{201C}Pro\u{201D}  ",
            expiresAt: future
        )
        XCTAssertEqual(OhmDeviceLinkBridge.inviteHostName(from: noisyURL, now: now), "Mac mini Pro")

        let normalURL = try makeInviteURL(hostName: "Alex’s Mac mini", expiresAt: future)
        XCTAssertEqual(OhmDeviceLinkBridge.inviteHostName(from: normalURL, now: now), "Alex’s Mac mini")

        let longName = String(repeating: "a", count: 80)
        let longURL = try makeInviteURL(hostName: longName, expiresAt: future)
        let truncated = OhmDeviceLinkBridge.inviteHostName(from: longURL, now: now)
        XCTAssertEqual(truncated?.count, 64)
        XCTAssertEqual(truncated, String(repeating: "a", count: 64))

        let emptyAfterStripURL = try makeInviteURL(
            hostName: "\u{202E}\u{200B}\u{0007}\n\t\"“”",
            expiresAt: future
        )
        XCTAssertNil(OhmDeviceLinkBridge.inviteHostName(from: emptyAfterStripURL, now: now))

        let trailingSpaceBoundaryURL = try makeInviteURL(
            hostName: String(repeating: "x", count: 63) + " y",
            expiresAt: future
        )
        XCTAssertEqual(
            OhmDeviceLinkBridge.inviteHostName(from: trailingSpaceBoundaryURL, now: now),
            String(repeating: "x", count: 63)
        )
    }

    func testInviteHostNameRejectsExpiredInvite() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expiredURL = try makeInviteURL(hostName: "Mac mini", expiresAt: now)
        XCTAssertNil(OhmDeviceLinkBridge.inviteHostName(from: expiredURL, now: now))

        let pastURL = try makeInviteURL(hostName: "Mac mini", expiresAt: now.addingTimeInterval(-1))
        XCTAssertNil(OhmDeviceLinkBridge.inviteHostName(from: pastURL, now: now))
    }

    func testAnAnswerByICloudCountsOnlyAsItsLinkedDeviceSignedIt() async throws {
        let bridge = OhmDeviceLinkBridge()
        let identity = await bridge.identity()
        let device = { (scope: DeviceLinkScope) in
            LinkedDevice(
                id: identity.deviceID, name: "iPhone", kind: .iPhone, publicKeyFingerprint: identity.fingerprint,
                publicKeyData: identity.publicKeyData, grantedScope: scope)
        }
        let signed = await bridge.sign(UUID(), isAllowed: false)
        let answer = try XCTUnwrap(signed)
        XCTAssertFalse(bridge.hasSigned(answer), "A device that isn't linked")

        bridge.remember(device(.approve))
        XCTAssertTrue(bridge.hasSigned(answer))
        for (question, isAllowed) in [(answer.questionID, true), (UUID(), false)] {
            let forged = AgentAnswer(
                questionID: question, isAllowed: isAllowed, deviceID: answer.deviceID, signature: answer.signature)
            XCTAssertFalse(bridge.hasSigned(forged))
        }

        bridge.remember(device(.tabsOnly))
        XCTAssertFalse(bridge.hasSigned(answer), "A device that may not run Ask")
        _ = bridge.detach(identity.deviceID)
    }

    func testUnwritablePersistenceReturnsFalseAndPreservesInMemoryState() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-devicelink-ro-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            try? FileManager.default.removeItem(at: dir)
        }

        let archive = OhmLocalArchive<[LinkedDevice]>(url: dir.appendingPathComponent("paired.json"))
        let bridge = OhmDeviceLinkBridge(archive: archive)
        let host = DeviceIdentity(name: "Host Mac", kind: .macDesktop)
        bridge.remember(
            LinkedDevice(
                id: host.deviceID, name: host.name, kind: host.kind,
                publicKeyFingerprint: host.fingerprint, publicKeyData: host.publicKeyData,
                grantedScope: .approve))
        let hosting = StubDeviceLinkHost()
        let store = DeviceLinkSessionStore(bridge: bridge, hosting: hosting)
        var revokeCallbacks = 0
        store.onRevoke = { _ in revokeCallbacks += 1 }

        // Make the archive directory read-only so atomic replacement fails.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)

        let accessUpdated = await store.setAccess(.tabsOnly, for: host.deviceID)
        XCTAssertFalse(accessUpdated)
        XCTAssertEqual(store.paired.first?.access, .askAndTabs)
        XCTAssertNotNil(store.problem)

        let takeoverUpdated = await store.setRemoteTakeover(true, for: host.deviceID)
        XCTAssertFalse(takeoverUpdated)
        XCTAssertEqual(store.paired.first?.allowsRemoteTakeover, false)

        let revoked = await store.revoke(host.deviceID)
        XCTAssertFalse(revoked)
        XCTAssertEqual(store.paired.map(\.id), [host.deviceID])
        XCTAssertEqual(revokeCallbacks, 0)
        XCTAssertTrue(hosting.revokedIDs.isEmpty)
        XCTAssertNotNil(store.problem)

        // Restoring write permissions lets revocation succeed durably.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        let revokedAfterRestore = await store.revoke(host.deviceID)
        XCTAssertTrue(revokedAfterRestore)
        XCTAssertTrue(store.paired.isEmpty)
        XCTAssertEqual(revokeCallbacks, 1)
        XCTAssertEqual(hosting.revokedIDs, [host.deviceID])
        XCTAssertNil(store.problem)
    }

    func testDirectRouteReconnectCannotResurrectMacRevokedMidDial() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-devicelink-race-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let archive = OhmLocalArchive<[LinkedDevice]>(url: dir.appendingPathComponent("paired.json"))
        let host = DeviceIdentity(
            name: "Revoked Mac", kind: .macDesktop, isIsolated: BrowserLaunchEnvironment.current.requiresIsolation)
        let dialEntered = AsyncSignal()
        let dialRelease = AsyncSignal()
        let transport = GatedDirectTransport(host: host, dialEntered: dialEntered, dialRelease: dialRelease)
        let bridge = OhmDeviceLinkBridge(archive: archive, lanTransport: transport)
        bridge.remember(
            LinkedDevice(
                id: host.deviceID, name: host.name, kind: host.kind,
                publicKeyFingerprint: host.fingerprint, publicKeyData: host.publicKeyData,
                grantedScope: .approve))

        let reconnectTask = Task {
            defer { Task { await dialEntered.open() } }
            return try await bridge.link(using: "mini.tailnet.ts.net")
        }
        await dialEntered.wait()
        XCTAssertTrue(transport.didEnterDial)

        let detached = bridge.detach(host.deviceID)
        XCTAssertTrue(detached.persisted)
        await detached.closing?.value
        await dialRelease.open()

        do {
            _ = try await reconnectTask.value
            XCTFail("Expected revoked Mac reconnect to fail")
        } catch let failure as OhmDeviceLinkBridge.Failure {
            switch failure {
            case .addressWithoutInvite, .unknownDevice:
                break
            default:
                XCTFail("Unexpected DeviceLink failure: \(failure)")
            }
        }
        await serverFinishedOrTimeout(transport)
        XCTAssertTrue(transport.didCompleteHandshake)
        XCTAssertTrue(bridge.pairedDevices.isEmpty)
        let onDisk = try DeviceLinkCodec.iso8601Decoder.decode(
            [LinkedDevice].self, from: try Data(contentsOf: archive.url))
        XCTAssertTrue(onDisk.isEmpty)
    }

    func testDirectRouteReconnectPreservesAccessDowngradeMadeMidDial() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-devicelink-downgrade-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let archive = OhmLocalArchive<[LinkedDevice]>(url: dir.appendingPathComponent("paired.json"))
        let host = DeviceIdentity(
            name: "Downgraded Mac", kind: .macDesktop, isIsolated: BrowserLaunchEnvironment.current.requiresIsolation)
        let dialEntered = AsyncSignal()
        let dialRelease = AsyncSignal()
        let transport = GatedDirectTransport(host: host, dialEntered: dialEntered, dialRelease: dialRelease)
        let bridge = OhmDeviceLinkBridge(archive: archive, lanTransport: transport)
        bridge.remember(
            LinkedDevice(
                id: host.deviceID, name: host.name, kind: host.kind,
                publicKeyFingerprint: host.fingerprint, publicKeyData: host.publicKeyData,
                grantedScope: .approve, allowsRemoteTakeover: true))

        let reconnectTask = Task {
            defer { Task { await dialEntered.open() } }
            return try await bridge.link(using: "mini.tailnet.ts.net")
        }
        await dialEntered.wait()
        XCTAssertTrue(transport.didEnterDial)

        XCTAssertTrue(bridge.setAccess(.tabsOnly, for: host.deviceID))
        await dialRelease.open()

        let reconnected = try await reconnectTask.value
        await serverFinishedOrTimeout(transport)
        XCTAssertTrue(transport.didCompleteHandshake)
        XCTAssertEqual(reconnected.access, .tabsOnly)
        XCTAssertFalse(reconnected.allowsRemoteTakeover)
        await bridge.closeAll()
    }

    private func serverFinishedOrTimeout(_ transport: GatedDirectTransport) async {
        await transport.waitForServerHandshake()
    }

    private func makeInviteURL(hostName: String, expiresAt: Date) throws -> URL {
        let payload = WireInvite(
            version: 1,
            hostID: UUID(),
            hostName: hostName,
            hostKind: .macDesktop,
            fingerprint: "test-fingerprint",
            publicKeyBase64: Data("key".utf8).base64EncodedString(),
            code: "123456",
            secretHex: "00112233445566778899aabbccddeeff",
            routes: [],
            expiresAt: expiresAt
        )
        let json = try JSONEncoder().encode(payload)
        let b64 = json.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        var components = URLComponents()
        components.scheme = "ohm"
        components.host = "pair"
        components.queryItems = [URLQueryItem(name: "d", value: b64)]
        return try XCTUnwrap(components.url)
    }
}

@MainActor
private final class StubDeviceLinkHost: BrowserDeviceLinkHosting {
    var isHosting = true
    var listeningPort: UInt16? = 48_921
    var connected: Set<UUID> = []
    var revokedIDs: [UUID] = []
    func start() async throws {}
    func stop() async {}
    func beginPairing(access: BrowserDeviceLinkAccess) async -> BrowserDeviceInvite? { nil }
    func revoke(_ id: UUID) async { revokedIDs.append(id) }
    func setAccess(_ access: BrowserDeviceLinkAccess, for id: UUID) async {}
    func setRemoteTakeover(_ allowed: Bool, for id: UUID) async {}
    func broadcastSyncChanged() async {}
}

private actor AsyncSignal {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        opened = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume() }
    }
}

private final class GatedDirectTransport: LinkTransport, @unchecked Sendable {
    let supportedKinds: Set<LinkRouteKind> = [.bonjourLAN, .tailscaleTCP]
    private let host: DeviceIdentity
    private let dialEntered: AsyncSignal
    private let dialRelease: AsyncSignal
    private let lock = NSLock()
    private var entered = false
    private var completedHandshake = false
    private let handshakeFinished = AsyncSignal()
    var didEnterDial: Bool { lock.withLock { entered } }
    var didCompleteHandshake: Bool { lock.withLock { completedHandshake } }
    func waitForServerHandshake() async { await handshakeFinished.wait() }

    init(host: DeviceIdentity, dialEntered: AsyncSignal, dialRelease: AsyncSignal) {
        self.host = host
        self.dialEntered = dialEntered
        self.dialRelease = dialRelease
    }

    func dial(_ route: OhmCore.LinkRoute) async throws -> any LinkPipe {
        lock.withLock { entered = true }
        await dialEntered.open()
        await dialRelease.wait()
        let (clientPipe, serverPipe) = await InMemoryLinkPipe.makePair()
        let hostIdentity = host
        Task.detached { [self] in
            if (try? await SecureChannel.establish(
                over: serverPipe, localIdentity: hostIdentity, isInitiator: false, preSharedSecret: nil,
                timeout: .seconds(5))) != nil
            {
                lock.withLock { completedHandshake = true }
            }
            await handshakeFinished.open()
        }
        return clientPipe
    }
}
