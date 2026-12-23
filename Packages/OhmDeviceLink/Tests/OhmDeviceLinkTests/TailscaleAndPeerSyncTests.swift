import Foundation
import OhmCore
import OhmDeviceLinkHost
import Testing

@testable import OhmDeviceLink

@Suite("Tailscale Route Detection, Route Dialer & Sync")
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
        let ceremony = ActivePairingCeremony(identity: identity, routes: routes)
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
    }

    @Test("LANLinkTransport binds ephemeral port and falls back cleanly when preferred port is occupied")
    func lanListenerBindsPortAndFallsBack() async {
        let hostA = LANLinkTransport(identity: DeviceIdentity(name: "Mac", kind: .macDesktop), preferredPort: 0)
        let streamA = hostA.listen(serviceName: "TestHostA", deviceKind: .macDesktop, fingerprintPrefix: "fpA")
        let portA = await hostA.waitUntilListeningPortReady(timeout: .seconds(3))
        #expect(portA != nil)
        #expect((portA ?? 0) > 0)

        let hostB = LANLinkTransport(identity: DeviceIdentity(name: "Mac", kind: .macDesktop), preferredPort: portA)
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

    /// One device's records, and whether it syncs with the other.
    private actor Device {
        nonisolated let identity: DeviceIdentity
        private var records: [PeerSyncRecordKey: PeerSyncRecord] = [:]
        private var allows = true
        private(set) var asked: [Int] = []

        init(_ name: String) { identity = DeviceIdentity(name: name, kind: .macDesktop) }

        func write(_ id: UUID, clock: UInt64, body: String = "") {
            let record = PeerSyncRecord(
                kind: "tab", id: id, spaceID: UUID(), clock: clock, deviceID: identity.deviceID, schema: 3,
                body: Data(body.utf8), isTombstone: false)
            records[record.key] = record
        }

        func allow(_ allows: Bool) { self.allows = allows }
        func body(_ id: UUID) -> String? {
            records[PeerSyncRecordKey(kind: "tab", id: id)].map { String(decoding: $0.body, as: UTF8.self) }
        }
        func count() -> Int { records.count }

        nonisolated var engine: PeerSyncEngine {
            PeerSyncEngine(
                journal: PeerSyncJournal(
                    manifest: { await self.manifest() }, records: { await self.give($0) },
                    merge: { await self.merge($0) }, allows: { _ in await self.allows }))
        }

        private func manifest() -> [PeerSyncManifestEntry] { records.values.map(\.manifestEntry) }
        private func give(_ keys: [PeerSyncRecordKey]) -> [PeerSyncRecord] {
            asked.append(keys.count)
            return keys.compactMap { records[$0] }
        }
        private func merge(_ incoming: [PeerSyncRecord]) -> Int {
            for record in incoming { records[record.key] = record }
            return incoming.count
        }
    }

    /// Two linked devices hold the same after one exchange, send only what
    /// changed after that, and send nothing once either turns sync off.
    @Test func linkedDevicesConvergeAndThenSendOnlyWhatChanged() async throws {
        let (host, client) = (Device("Mac"), Device("iPhone"))
        let shared = UUID()
        for _ in 0..<450 { await host.write(UUID(), clock: 1) }
        await host.write(shared, clock: 5, body: "older")
        await client.write(shared, clock: 6, body: "newer")
        await client.write(UUID(), clock: 1)
        let (serving, asking) = (host.engine, client.engine)

        let (clientPipe, hostPipe) = await InMemoryLinkPipe.makePair()
        async let hostChannel = SecureChannel.establish(
            over: hostPipe, localIdentity: host.identity, isInitiator: false,
            expectedPeerFingerprint: client.identity.fingerprint)
        async let clientChannel = SecureChannel.establish(
            over: clientPipe, localIdentity: client.identity, isInitiator: true,
            expectedPeerFingerprint: host.identity.fingerprint)
        let hostSession = LinkSession(channel: try await hostChannel, grantedScope: .tabsOnly, hostTrustDial: .ask)
        await hostSession.register(SyncLinkCapability(engine: serving))
        await hostSession.start()
        let clientSession = LinkSession(channel: try await clientChannel, grantedScope: .tabsOnly, hostTrustDial: .look)
        await clientSession.start()
        let link = DeviceLinkClient(session: clientSession)

        await host.allow(false)
        await #expect(throws: PeerSyncError.refused) {
            try await asking.exchange(with: host.identity.deviceID, over: link)
        }
        await host.allow(true)

        try await asking.exchange(with: host.identity.deviceID, over: link)
        #expect(await host.count() == 452)
        #expect(await client.count() == 452)
        #expect(await host.body(shared) == "newer")
        #expect(await host.asked == [200, 200, 50])

        let opened = UUID()
        await host.write(opened, clock: 9, body: "opened")
        let first = try await link.fetchSyncManifest(limit: 100)
        #expect(first.since == nil && first.entries.count == 100 && first.nextCursor == 100)
        let next = try await link.fetchSyncManifest(known: first.mark)
        #expect(next.since == first.mark && next.entries.isEmpty)
        try await asking.exchange(with: host.identity.deviceID, over: link)
        #expect(await client.body(opened) == "opened")
        #expect(await host.asked == [200, 200, 50, 1])

        await client.allow(false)
        await host.write(opened, clock: 10, body: "changed")
        await #expect(throws: PeerSyncError.syncOff) {
            try await asking.exchange(with: host.identity.deviceID, over: link)
        }
        #expect(await client.body(opened) == "opened")

        await client.allow(true)
        await clientSession.close()
        // A closed link says so, so the caller dials again.
        await #expect(throws: DeviceLinkError.transportClosed) {
            try await asking.exchange(with: host.identity.deviceID, over: link)
        }
        await hostSession.close()
    }
}
