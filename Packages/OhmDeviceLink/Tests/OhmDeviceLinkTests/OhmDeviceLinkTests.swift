import Foundation
import OhmCore
import OhmDeviceLink
import OhmDeviceLinkHost
import Testing

@Suite("OhmDeviceLink Modular Crypto, Privacy Wall, Scopes & RPC")
struct OhmDeviceLinkTests {
    @Test("Noise-style P-256 + X25519 + ChaChaPoly handshake succeeds, rejects wrong PSK, and rejects fingerprint mismatch")
    func secureChannelHandshakeAndAuth() async throws {
        let hostID = DeviceIdentity(name: "Mac mini", kind: .macDesktop)
        let phoneID = DeviceIdentity(name: "iPhone 16 Pro", kind: .iPhone)
        let psk = Data("ohm-psk:482917:deadbeef".utf8)

        // 1. Valid mutual handshake with PSK + fingerprint pinning
        let (cPipe, sPipe) = await InMemoryLinkPipe.makePair()
        async let serverTask = SecureChannel.establish(
            over: sPipe,
            localIdentity: hostID,
            isInitiator: false,
            expectedPeerFingerprint: phoneID.fingerprint,
            preSharedSecret: psk
        )
        async let clientTask = SecureChannel.establish(
            over: cPipe,
            localIdentity: phoneID,
            isInitiator: true,
            expectedPeerFingerprint: hostID.fingerprint,
            preSharedSecret: psk
        )
        let (serverCh, clientCh) = try await (serverTask, clientTask)
        #expect(serverCh.peer.fingerprint == phoneID.fingerprint)
        #expect(clientCh.peer.fingerprint == hostID.fingerprint)

        // Encrypted ping/pong round-trip
        let now = Date()
        try await clientCh.send(.ping(now))
        let received = try await serverCh.receive()
        #expect(received == .ping(now))
        await clientCh.close()
        await serverCh.close()

        // 2. Wrong PSK must fail handshake!
        let (cBad, sBad) = await InMemoryLinkPipe.makePair()
        async let sBadTask: Void = {
            _ = try? await SecureChannel.establish(over: sBad, localIdentity: hostID, isInitiator: false, preSharedSecret: psk)
        }()
        do {
            _ = try await SecureChannel.establish(
                over: cBad,
                localIdentity: phoneID,
                isInitiator: true,
                preSharedSecret: Data("wrong-code".utf8)
            )
            Issue.record("Handshake with mismatched PSK must fail")
        } catch {
            // Expected failure
        }
        await sBadTask
        await cBad.close()
        await sBad.close()

        // 3. Mismatched expected fingerprint (MITM) must fail!
        let (cMitm, sMitm) = await InMemoryLinkPipe.makePair()
        async let sMitmTask: Void = {
            _ = try? await SecureChannel.establish(over: sMitm, localIdentity: hostID, isInitiator: false)
        }()
        do {
            _ = try await SecureChannel.establish(
                over: cMitm,
                localIdentity: phoneID,
                isInitiator: true,
                expectedPeerFingerprint: "wrong-fingerprint-mitm"
            )
            Issue.record("Handshake with mismatched pinned fingerprint must fail")
        } catch {
            // Expected failure
        }
        await sMitmTask
        await cMitm.close()
        await sMitm.close()
    }

    @Test("Private Space structural canary: private tab title never crosses LinkBrowserView or encrypted wire")
    @MainActor
    func privateSpaceStructuralCanary() async throws {
        let store = BrowserStore.sample(includeSampleRemoteDevices: false)
        let workSpace = store.spaces.first { $0.kind != .private }!
        let privateSpace = store.spaces.first { $0.kind == .private }!
        let canary = "PRIVATE_BANKING_SECRET_CANARY_987654"
        _ = store.openTab(url: URL(string: "https://github.com/acme/ohm/pull/42")!, title: "PR #42 · Public", space: workSpace.id)
        _ = store.openTab(url: URL(string: "https://bank.example.com/vault")!, title: canary, space: privateSpace.id)

        // Incoming remote tab while in Private Space MUST land in a regular Space!
        store.selectSpace(privateSpace.id)
        let received = store.receiveSharedTab(urlString: "https://swift.org", title: "Swift.org", fromDeviceName: "iPhone 16 Pro")
        #expect(received != nil)
        #expect(store.space(received!.spaceID)?.kind != .private)

        // End-to-end RPC over encrypted pipe: verify canary never appears in reply OR ciphertext!
        let hostID = DeviceIdentity(name: "Mac mini", kind: .macDesktop)
        let phoneID = DeviceIdentity(name: "iPhone", kind: .iPhone)
        let (cPipe, sPipe) = await InMemoryLinkPipe.makePair()
        async let sChTask = SecureChannel.establish(over: sPipe, localIdentity: hostID, isInitiator: false)
        async let cChTask = SecureChannel.establish(over: cPipe, localIdentity: phoneID, isInitiator: true)
        let (sCh, cCh) = try await (sChTask, cChTask)

        let hostSession = LinkSession(channel: sCh, grantedScope: .tabsOnly, hostTrustDial: .handsFree)
        let clientSession = LinkSession(channel: cCh, grantedScope: .tabsOnly, hostTrustDial: .handsFree)
        let tabsCap = TabsLinkCapability(
            fetchShareableTabs: { await MainActor.run { LinkBrowserView(store: store).shareableTabs() } },
            onReceiveSharedTab: { req, peer in
                await MainActor.run {
                    store.receiveSharedTab(urlString: req.urlString, title: req.title, fromDeviceName: peer.peerName) != nil
                }
            }
        )
        await hostSession.register(tabsCap)
        await hostSession.start()
        await clientSession.start()

        let client = DeviceLinkClient(session: clientSession)
        let remoteTabs = try await client.listShareableTabs()
        #expect(remoteTabs.contains { $0.title == "PR #42 · Public" })
        #expect(!remoteTabs.contains { $0.title.contains(canary) })

        // Verify raw wire frames contain zero plaintext leak of the private canary.
        let canaryBytes = Data(canary.utf8)
        let serverFrames = await sPipe.recordedOutgoingCiphertext
        for frame in serverFrames {
            #expect(frame.range(of: canaryBytes) == nil)
        }

        await clientSession.close()
        await hostSession.close()
    }

    @Test("Single authorization choke point enforces scope ceiling, host Trust Dial cap, and instant revoke")
    func scopeEnforcementAndInstantRevoke() async throws {
        let hostID = DeviceIdentity(name: "Mac mini", kind: .macDesktop)
        let phoneID = DeviceIdentity(name: "iPhone", kind: .iPhone)
        let (cPipe, sPipe) = await InMemoryLinkPipe.makePair()
        async let sChTask = SecureChannel.establish(over: sPipe, localIdentity: hostID, isInitiator: false)
        async let cChTask = SecureChannel.establish(over: cPipe, localIdentity: phoneID, isInitiator: true)
        let (sCh, cCh) = try await (sChTask, cChTask)

        // Peer granted Tabs Only on a Hands-Free host -> agents.run & approvals.respond MUST be blocked!
        let hostSession = LinkSession(channel: sCh, grantedScope: .tabsOnly, hostTrustDial: .handsFree)
        let clientSession = LinkSession(channel: cCh, grantedScope: .tabsOnly, hostTrustDial: .handsFree)

        await hostSession.register(AgentRelayCapability { req, _ in
            RemoteAskResponse(accepted: true, threadLabel: "Mac mini", summary: "Ran: \(req.prompt)")
        })
        await hostSession.register(ApprovalsLinkCapability { _, _ in true })
        await hostSession.start()
        await clientSession.start()

        let client = DeviceLinkClient(session: clientSession)

        // 1. Tabs Only cannot run agents.
        do {
            _ = try await client.runRemoteAsk(RemoteAskRequest(prompt: "Check Stripe"))
            Issue.record("Tabs Only peer must not run remote agents")
        } catch {
            #expect(error.localizedDescription.contains("Full Control"))
        }

        // 2. Upgrade peer to Full Control, but cap host Trust Dial to .ask -> still blocked for Full Control, allowed for Approve!
        await hostSession.updateScope(.fullControl, hostTrustDial: .ask)
        try await client.respondApproval(approvalID: UUID(), approved: true)
        do {
            _ = try await client.runRemoteAsk(RemoteAskRequest(prompt: "Check Stripe"))
            Issue.record("Host Trust Dial (.ask) must cap Full Control remote agent execution")
        } catch {
            // Expected ceiling block
        }

        // 3. Raise host Trust Dial to .handsFree -> Full Control now succeeds!
        await hostSession.updateScope(.fullControl, hostTrustDial: .handsFree)
        let res = try await client.runRemoteAsk(RemoteAskRequest(prompt: "Check Stripe"))
        #expect(res.accepted)

        // 4. Instant revoke drops the session immediately!
        await hostSession.revokeAndClose()
        do {
            _ = try await client.runRemoteAsk(RemoteAskRequest(prompt: "After revoke"))
            Issue.record("Revoked peer must not invoke capabilities")
        } catch {
            // Expected closed/revoked error
        }
        await clientSession.close()
    }

    @Test("Pairing ceremony enforces 3-attempt lockout, 2-min TTL expiry, QR universal link round-trip, and universal input parser")
    func pairingCeremonyAndUniversalParser() throws {
        let hostID = DeviceIdentity(name: "Mac mini", kind: .macDesktop)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        var ceremony = ActivePairingCeremony(
            identity: hostID,
            routes: [LinkRoute(kind: .tailscaleHTTPS, endpoint: "https://mini.tailnet.ts.net")],
            now: t0
        )

        // QR universal link round-trip
        let url = try #require(ceremony.invite.toUniversalURL())
        #expect(url.scheme == "ohm" && url.host == "pair")
        let decoded = try #require(DeviceInvitePayload.fromUniversalURL(url))
        #expect(decoded == ceremony.invite)

        // Universal paste parser recognizes invite link, Tailscale HTTPS, and bare 6-digit code!
        #expect(UniversalLinkInputParser.parse(url.absoluteString) == .invite(ceremony.invite))
        if case .directRoute(let route)? = UniversalLinkInputParser.parse("https://mini.tailnet.ts.net") {
            #expect(route.kind == .tailscaleHTTPS)
        } else {
            Issue.record("Expected Tailscale direct route")
        }
        #expect(UniversalLinkInputParser.parse("482 917") == .pairingCode("482917"))

        // Expiry check (> 120s)
        do {
            try ceremony.validateCode(ceremony.invite.code, now: t0.addingTimeInterval(125))
            Issue.record("Expired code must be rejected")
        } catch let err as DeviceLinkError {
            #expect(err == .pairingExpired)
        }

        // 3 wrong attempts lock out the ceremony permanently!
        for attempt in 1...3 {
            do {
                try ceremony.validateCode("000000" == ceremony.invite.code ? "111111" : "000000", now: t0.addingTimeInterval(10))
                Issue.record("Wrong code must fail")
            } catch let err as DeviceLinkError {
                if attempt == 3 {
                    #expect(err == .pairingLockedOut)
                }
            }
        }
        // Even the real code fails once locked out!
        do {
            try ceremony.validateCode(ceremony.invite.code, now: t0.addingTimeInterval(12))
            Issue.record("Locked-out ceremony must reject even valid code")
        } catch let err as DeviceLinkError {
            #expect(err == .pairingLockedOut)
        }
    }
}
