import Foundation
import OhmCore
import OhmDeviceLinkHost
import Testing

@testable import OhmDeviceLink

@Suite("Tailscale Route Detection, Route Dialer & Peer Sync Engine")
struct TailscaleAndPeerSyncTests {
    @Test("Tailscale status JSON parser extracts MagicDNS and CGNAT IPv4 cleanly")
    func parsesTailscaleStatusJSON() {
        let json = """
            {
              "Self": {
                "HostName": "mini",
                "DNSName": "mini.tail8b9c7.ts.net.",
                "TailscaleIPs": ["100.104.44.70", "fd7a:115c:a1e0::863b:2c47"]
              }
            }
            """
        let info = TailscaleRouteDetector.parseTailscaleStatusJSON(Data(json.utf8))
        #expect(info.magicDNSName == "mini.tail8b9c7.ts.net")
        #expect(info.ipv4 == "100.104.44.70")

        let routes = TailscaleRouteDetector.buildHostRoutesSync(
            serviceName: "Mac mini",
            port: 48_921,
            nodeInfo: info
        )
        #expect(routes.count == 3)
        #expect(routes[0] == LinkRoute(kind: .bonjourLAN, endpoint: "Mac mini", port: 48_921, serviceName: "Mac mini"))
        #expect(routes[1] == LinkRoute(kind: .tailscaleTCP, endpoint: "mini.tail8b9c7.ts.net", port: 48_921))
        #expect(routes[2] == LinkRoute(kind: .tailscaleTCP, endpoint: "100.104.44.70", port: 48_921))
    }

    @Test("DeviceInvitePayload keeps legacy routes compatible and puts tailscaleTCP in extraRoutes")
    func invitePayloadPreservesBackwardCompatibility() throws {
        let identity = DeviceIdentity(name: "Mac mini", kind: .macDesktop)
        let routes = [
            LinkRoute(kind: .bonjourLAN, endpoint: "Mac mini", port: 48_921, serviceName: "Mac mini"),
            LinkRoute(kind: .tailscaleTCP, endpoint: "mini.tail8b9c7.ts.net", port: 48_921),
            LinkRoute(kind: .tailscaleTCP, endpoint: "100.104.44.70", port: 48_921),
        ]
        let ceremony = ActivePairingCeremony(identity: identity, routes: routes, grantsPeerSync: true)
        #expect(ceremony.invite.routes.count == 1)
        #expect(ceremony.invite.routes[0].kind == .bonjourLAN)
        #expect(ceremony.invite.extraRoutes?.count == 2)
        #expect(ceremony.invite.allRoutes.count == 3)

        let url = try #require(ceremony.invite.toUniversalURL())
        let decoded = try #require(DeviceInvitePayload.fromUniversalURL(url))
        #expect(decoded.routes.count == 1)
        #expect(decoded.allRoutes.count == 3)

        // Unknown future route kinds in paired.json decode leniently instead of dropping the device.
        let json = """
            {
              "id": "A1B2C3D4-E5F6-4789-ABCD-0123456789AB",
              "name": "Mac",
              "kind": "macDesktop",
              "publicKeyFingerprint": "fp-1",
              "publicKeyData": "",
              "grantedScope": "tabsOnly",
              "routes": [
                {"kind": "bonjourLAN", "endpoint": "Mac", "serviceName": "Mac"},
                {"kind": "futureWarpMesh", "endpoint": "warp.internal", "port": 9999}
              ],
              "pairedAt": "2026-12-20T00:00:00Z",
              "lastSeenAt": "2026-12-20T00:00:00Z"
            }
            """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let device = try decoder.decode(LinkedDevice.self, from: Data(json.utf8))
        #expect(device.routes.count == 1)
        #expect(device.routes[0].kind == .bonjourLAN)
        #expect(!device.syncGranted)
    }

    @Test("LANLinkTransport binds ephemeral port and falls back cleanly when preferred port is occupied")
    func lanListenerBindsPortAndFallsBack() async {
        let hostA = LANLinkTransport(localDeviceID: UUID(), preferredPort: 0)
        let streamA = hostA.listen(serviceName: "TestHostA", deviceKind: .macDesktop, fingerprintPrefix: "fpA")
        let portA = await hostA.waitUntilListeningPortReady(timeout: .seconds(3))
        #expect(portA != nil)
        #expect((portA ?? 0) > 0)

        let hostB = LANLinkTransport(localDeviceID: UUID(), preferredPort: portA)
        let streamB = hostB.listen(serviceName: "TestHostB", deviceKind: .macBook, fingerprintPrefix: "fpB")
        let portB = await hostB.waitUntilListeningPortReady(timeout: .seconds(3))
        #expect(portB != nil)
        #expect(portB != portA)

        if let portA {
            let route = LinkRoute(kind: .tailscaleTCP, endpoint: "127.0.0.1", port: Int(portA))
            let pipe = try? await hostB.dial(route)
            #expect(pipe != nil)
            #expect(pipe?.routeKind == .tailscaleTCP)
            await pipe?.close()
        }

        _ = streamA
        _ = streamB
        await hostA.stopListening()
        await hostB.stopListening()
    }

    @Test(
        "End-to-end encrypted PeerSyncEngine enforces per-device grants, paginates manifests, and blocks cross-Space theft"
    )
    func peerSyncConvergesUnlockedBlocksProtectedAndCrossSpaceMoves() async throws {
        let unlockedSpace = UUID()
        let protectedSpace = UUID()
        let deviceA = UUID()
        let deviceB = UUID()

        let recAUnlocked1 = PeerSyncRecord(
            kind: "tab",
            id: UUID(),
            spaceID: unlockedSpace,
            clock: 10,
            deviceID: deviceA,
            schema: 3,
            body: Data("{\"tab\":\"fromA1\"}".utf8),
            isTombstone: false
        )
        let recAUnlocked2 = PeerSyncRecord(
            kind: "tab",
            id: UUID(),
            spaceID: unlockedSpace,
            clock: 10,
            deviceID: deviceA,
            schema: 3,
            body: Data("{\"tab\":\"fromA2\"}".utf8),
            isTombstone: false
        )
        let protectedTabID = UUID()
        let recAProtected = PeerSyncRecord(
            kind: "tab",
            id: protectedTabID,
            spaceID: protectedSpace,
            clock: 12,
            deviceID: deviceA,
            schema: 3,
            body: Data("{\"tab\":\"secretProtectedA\"}".utf8),
            isTombstone: false
        )
        let recBUnlocked = PeerSyncRecord(
            kind: "tab",
            id: UUID(),
            spaceID: unlockedSpace,
            clock: 11,
            deviceID: deviceB,
            schema: 3,
            body: Data("{\"tab\":\"fromB\"}".utf8),
            isTombstone: false
        )
        // Cross-Space attack: B claims unlockedSpace for protectedTabID, which A owns in protectedSpace!
        let recBCrossSpaceMove = PeerSyncRecord(
            kind: "tab",
            id: protectedTabID,
            spaceID: unlockedSpace,
            clock: 99,
            deviceID: deviceB,
            schema: 3,
            body: Data("{\"tab\":\"stolenOutOfProtected\"}".utf8),
            isTombstone: false
        )

        actor RecordStore {
            var records: [PeerSyncRecordKey: PeerSyncRecord]
            init(_ initial: [PeerSyncRecord]) {
                records = Dictionary(uniqueKeysWithValues: initial.map { ($0.key, $0) })
            }
            func all() -> [PeerSyncRecord] { Array(records.values) }
            func merge(_ incoming: [PeerSyncRecord]) -> Int {
                for r in incoming { records[r.key] = r }
                return incoming.count
            }
            func record(for id: UUID) -> PeerSyncRecord? {
                records.values.first { $0.id == id }
            }
        }

        let storeA = RecordStore([recAUnlocked1, recAUnlocked2, recAProtected])
        let storeB = RecordStore([recBUnlocked, recBCrossSpaceMove])

        let idA = DeviceIdentity(name: "Mac Mini", kind: .macDesktop)
        let idB = DeviceIdentity(name: "IBM MBP", kind: .macBook)

        actor GrantBox {
            var allowed: Set<UUID> = []
            func set(_ id: UUID, _ on: Bool) {
                if on { allowed.insert(id) } else { allowed.remove(id) }
            }
            func contains(_ id: UUID) -> Bool { allowed.contains(id) }
        }
        let grantsA = GrantBox()

        let engineA = PeerSyncEngine(
            syncEnabled: true,
            fetchLocalRecords: { await storeA.all() },
            applyRemoteRecords: { await storeA.merge($0) },
            fetchSpaceIsolation: { PeerSyncSpaceIsolation(protectedSpaceIDs: [protectedSpace]) },
            isPeerSyncGranted: { await grantsA.contains($0) }
        )
        let engineB = PeerSyncEngine(
            syncEnabled: true,
            fetchLocalRecords: { await storeB.all() },
            applyRemoteRecords: { await storeB.merge($0) },
            fetchSpaceIsolation: { PeerSyncSpaceIsolation() },
            isPeerSyncGranted: { $0 == idA.deviceID }
        )

        let (clientPipe, serverPipe) = await InMemoryLinkPipe.makePair()
        async let serverChannelTask = SecureChannel.establish(
            over: serverPipe,
            localIdentity: idA,
            isInitiator: false,
            expectedPeerFingerprint: idB.fingerprint
        )
        async let clientChannelTask = SecureChannel.establish(
            over: clientPipe,
            localIdentity: idB,
            isInitiator: true,
            expectedPeerFingerprint: idA.fingerprint
        )
        let (serverChannel, clientChannel) = try await (serverChannelTask, clientChannelTask)

        let serverSession = LinkSession(channel: serverChannel, grantedScope: .tabsOnly, hostTrustDial: .ask)
        await serverSession.register(
            SyncLinkCapability(
                onManifest: { req, peer in try await engineA.serveManifest(req, for: peer) },
                onPull: { req, peer in try await engineA.servePull(req, for: peer) },
                onPush: { req, peer in try await engineA.servePush(req, for: peer) }
            )
        )
        await serverSession.start()

        let clientSession = LinkSession(channel: clientChannel, grantedScope: .tabsOnly, hostTrustDial: .look)
        await clientSession.start()
        let client = DeviceLinkClient(session: clientSession)

        // Without per-device sync grant on A, B must be refused even though B has .tabsOnly!
        await #expect(throws: Error.self) {
            _ = try await engineB.syncWithPeer(
                peerID: idA.deviceID,
                peerName: idA.name,
                routeKind: .tailscaleTCP,
                client: client
            )
        }

        // Now grant sync to B on A and verify pagination works (page size 1).
        await grantsA.set(idB.deviceID, true)
        let page1 = try await client.fetchSyncManifest(cursor: 0, limit: 1)
        #expect(page1.entries.count == 1)
        #expect(page1.nextCursor == 1)
        let page2 = try await client.fetchSyncManifest(cursor: 1, limit: 1)
        #expect(page2.entries.count == 1)
        #expect(page2.nextCursor == nil)

        // Full bidirectional sync converges unlocked tabs and blocks the cross-Space protected-tab move!
        let summary = try await engineB.syncWithPeer(
            peerID: idA.deviceID,
            peerName: idA.name,
            routeKind: .tailscaleTCP,
            client: client
        )
        #expect(summary.pulled == 2)
        #expect(summary.pushed == 1)

        let finalA = Set(await storeA.all().map(\.id))
        let finalB = Set(await storeB.all().map(\.id))
        #expect(finalA.contains(recAUnlocked1.id))
        #expect(finalA.contains(recAUnlocked2.id))
        #expect(finalA.contains(recBUnlocked.id))
        #expect(finalB.contains(recAUnlocked1.id))
        #expect(finalB.contains(recAUnlocked2.id))

        // Protected tab on A remained in protectedSpace and was NOT overwritten by B's unlockedSpace move!
        let keptOnA = await storeA.record(for: protectedTabID)
        #expect(keptOnA?.spaceID == protectedSpace)
        #expect(keptOnA?.clock == 12)

        await clientSession.close()
        // Closed transport must surface `DeviceLinkError.transportClosed` rather than a misleading
        // `PeerSyncError.peerNotAuthorizedForSync`, so callers drop and redial cleanly.
        await #expect(throws: DeviceLinkError.transportClosed) {
            _ = try await engineB.syncWithPeer(
                peerID: idA.deviceID,
                peerName: idA.name,
                routeKind: .tailscaleTCP,
                client: client
            )
        }
        await serverSession.close()
    }
}
