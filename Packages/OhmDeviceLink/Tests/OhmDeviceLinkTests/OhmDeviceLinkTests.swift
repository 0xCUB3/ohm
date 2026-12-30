import Foundation
import Network
import OhmCore
import OhmDeviceLinkHost
import Testing

@testable import OhmDeviceLink

@Suite("OhmDeviceLink Modular Crypto, Privacy Wall, Scopes & RPC")
struct OhmDeviceLinkTests {
    @Test(
        "An isolated copy links only with another, though it holds the right invite", arguments: [true, false],
        [true, false])
    func isolatedCopiesKeepToThemselves(host: Bool, client: Bool) async throws {
        let hostID = DeviceIdentity(name: "Host", kind: .macDesktop, isIsolated: host)
        let clientID = DeviceIdentity(name: "Client", kind: .macDesktop, isIsolated: client)
        #expect((hostID.serviceType == clientID.serviceType) == (host == client))

        let (clientPipe, hostPipe) = await InMemoryLinkPipe.makePair()
        let secret = Data("invite".utf8)
        async let hosted = try? SecureChannel.establish(
            over: hostPipe, localIdentity: hostID, isInitiator: false, preSharedSecret: secret,
            timeout: .seconds(5))
        let dialed = try? await SecureChannel.establish(
            over: clientPipe, localIdentity: clientID, isInitiator: true, preSharedSecret: secret,
            timeout: .seconds(5))
        #expect((dialed != nil) == (host == client))
        #expect((await hosted != nil) == (host == client))
    }

    @Test(
        "Noise-style P-256 + X25519 + ChaChaPoly handshake succeeds, rejects wrong PSK, and rejects fingerprint mismatch"
    )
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
            _ = try? await SecureChannel.establish(
                over: sBad, localIdentity: hostID, isInitiator: false, preSharedSecret: psk)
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

    @Test("Private Space canary: private tab title never crosses TabsLinkCapability or encrypted wire")
    func privateSpaceStructuralCanary() async throws {
        let canary = "PRIVATE_BANKING_SECRET_CANARY_987654"
        let hostTabs: [(isPrivate: Bool, tab: ShareableTab)] = [
            (
                isPrivate: false,
                tab: ShareableTab(
                    spaceName: "Work",
                    title: "PR #42 · Public",
                    urlString: "https://github.com/acme/ohm/pull/42"
                )
            ),
            (
                isPrivate: true,
                tab: ShareableTab(
                    spaceName: "Private",
                    title: canary,
                    urlString: "https://bank.example.com/vault"
                )
            ),
        ]

        // End-to-end RPC over encrypted pipe: verify canary never appears in reply OR ciphertext!
        let hostID = DeviceIdentity(name: "Mac mini", kind: .macDesktop)
        let phoneID = DeviceIdentity(name: "iPhone", kind: .iPhone)
        let (cPipe, sPipe) = await InMemoryLinkPipe.makePair()
        async let sChTask = SecureChannel.establish(over: sPipe, localIdentity: hostID, isInitiator: false)
        async let cChTask = SecureChannel.establish(over: cPipe, localIdentity: phoneID, isInitiator: true)
        let (sCh, cCh) = try await (sChTask, cChTask)

        let hostSession = LinkSession(channel: sCh, grantedScope: .tabsOnly)
        let clientSession = LinkSession(channel: cCh, grantedScope: .tabsOnly)
        let tabsCap = TabsLinkCapability(
            fetchShareableTabs: {
                hostTabs.filter { !$0.isPrivate }.map(\.tab)
            },
            onReceiveSharedTab: { req, _ in
                URL(string: req.urlString).map { ["http", "https"].contains($0.scheme?.lowercased() ?? "") } ?? false
            }
        )
        await hostSession.register(tabsCap)
        await hostSession.start()
        await clientSession.start()

        let client = DeviceLinkClient(session: clientSession)
        let remoteTabs = try await client.listShareableTabs()
        #expect(remoteTabs.contains { $0.title == "PR #42 · Public" })
        #expect(!remoteTabs.contains { $0.title.contains(canary) })

        try await client.sendTab(urlString: "https://swift.org", title: "Swift.org")
        await #expect(throws: (any Error).self) {
            try await client.sendTab(urlString: "javascript:alert(1)", title: "Blocked")
        }

        // Verify raw wire frames contain zero plaintext leak of the private canary.
        let canaryBytes = Data(canary.utf8)
        let serverFrames = await sPipe.recordedOutgoingCiphertext
        for frame in serverFrames {
            #expect(frame.range(of: canaryBytes) == nil)
        }

        await clientSession.close()
        await hostSession.close()
    }

    @Test("Single authorization choke point enforces each device's own scope, and instant revoke")
    func scopeEnforcementAndInstantRevoke() async throws {
        let hostID = DeviceIdentity(name: "Mac mini", kind: .macDesktop)
        let phoneID = DeviceIdentity(name: "iPhone", kind: .iPhone)
        let (cPipe, sPipe) = await InMemoryLinkPipe.makePair()
        async let sChTask = SecureChannel.establish(over: sPipe, localIdentity: hostID, isInitiator: false)
        async let cChTask = SecureChannel.establish(over: cPipe, localIdentity: phoneID, isInitiator: true)
        let (sCh, cCh) = try await (sChTask, cChTask)

        // Peer granted Tabs Only -> agents.send, approvals.respond & approvals.answer MUST be blocked!
        let hostSession = LinkSession(channel: sCh, grantedScope: .tabsOnly)
        let clientSession = LinkSession(channel: cCh, grantedScope: .tabsOnly)

        await hostSession.register(
            RelayStub(onSendChatMessage: { request, _ in
                RemoteChatSessionDetail(
                    session: .init(id: UUID(), title: "Ran: \(request.prompt)", spaceName: "", preview: ""),
                    messages: [])
            }).capability)
        let question = RemoteQuestionAnswerRequest(
            requestID: UUID(),
            response: UserQuestionResponse(
                submitted: true,
                answers: [.init(questionID: "db", header: nil, question: "Which?", selected: ["SQLite"])]))
        await hostSession.register(
            ApprovalsLinkCapability(onDecision: { _, _ in true }, onAnswer: { $0 == question }))
        await hostSession.start()
        await clientSession.start()

        let client = DeviceLinkClient(session: clientSession)

        // 1. Tabs Only cannot run agents.
        do {
            _ = try await client.sendChatMessage(RemoteChatSendRequest(prompt: "Check Stripe"))
            Issue.record("Tabs Only peer must not run remote agents")
        } catch {
            #expect(error.localizedDescription.contains("Requires Run Agents & Tabs"))
        }
        await #expect(throws: (any Error).self) {
            try await client.answerQuestion(question.requestID, with: question.response)
        }

        // 2. Approve runs agents and answers questions. What an older device calls by a retired name runs nothing.
        await hostSession.updateScope(.approve)
        let answer = try await client.sendChatMessage(RemoteChatSendRequest(prompt: "Check Stripe"))
        #expect(answer.session.title == "Ran: Check Stripe")
        #expect(try await clientSession.invoke(capability: "agents", method: "run").ok == false)
        try await client.respondApproval(approvalID: UUID(), approved: true)
        try await client.answerQuestion(question.requestID, with: question.response)
        await #expect(throws: (any Error).self, "Nobody waits for it any more.") {
            try await client.answerQuestion(UUID(), with: .cancelled)
        }

        // 3. Full Control, which older pairings may still hold, covers the same.
        await hostSession.updateScope(.fullControl)
        _ = try await client.sendChatMessage(RemoteChatSendRequest(prompt: "Check Stripe"))

        // 4. Instant revoke drops the session immediately!
        await hostSession.revokeAndClose()
        do {
            _ = try await client.sendChatMessage(RemoteChatSendRequest(prompt: "After revoke"))
            Issue.record("Revoked peer must not invoke capabilities")
        } catch {
            // Expected closed/revoked error
        }
        await clientSession.close()
    }

    @Test(
        "An invite link round-trips, expires, and is told apart from an address"
    )
    func pairingCeremonyAndUniversalParser() throws {
        let hostID = DeviceIdentity(name: "Mac mini", kind: .macDesktop)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let ceremony = ActivePairingCeremony(
            identity: hostID,
            routes: [LinkRoute(kind: .tailscaleHTTPS, endpoint: "https://mini.tailnet.ts.net")],
            now: t0
        )

        // QR universal link round-trip
        let url = try #require(ceremony.invite.toUniversalURL())
        #expect(url.scheme == "ohm" && url.host == "pair")
        let decoded = try #require(DeviceInvitePayload.fromUniversalURL(url))
        #expect(decoded == ceremony.invite)

        // Universal paste parser recognizes an invite link, and an address that can't be linked with.
        #expect(UniversalLinkInputParser.parse(url.absoluteString) == .invite(ceremony.invite))
        #expect(UniversalLinkInputParser.parse("https://mini.tailnet.ts.net") == .webAddress)
        if case .directRoute(let tcpDNS)? = UniversalLinkInputParser.parse("mini.tailnet.ts.net") {
            #expect(tcpDNS.kind == .tailscaleTCP && tcpDNS.endpoint == "mini.tailnet.ts.net" && tcpDNS.port == 48_921)
        } else {
            Issue.record("Expected bare MagicDNS to resolve as Tailscale TCP route")
        }
        if case .directRoute(let tcpIP)? = UniversalLinkInputParser.parse("100.104.44.70:48921") {
            #expect(tcpIP.kind == .tailscaleTCP && tcpIP.endpoint == "100.104.44.70" && tcpIP.port == 48_921)
        } else {
            Issue.record("Expected bare Tailscale CGNAT IP to resolve as Tailscale TCP route")
        }
        #expect(!ceremony.invite.isExpired(now: t0.addingTimeInterval(119)))
        #expect(ceremony.invite.isExpired(now: t0.addingTimeInterval(120)))
    }

    @Test("SecureChannel rejects replayed ciphertext even when counter prefix is rewritten to the next expected value")
    func secureChannelRejectsReplayWithRewrittenCounter() async throws {
        let hostID = DeviceIdentity(name: "Mac mini", kind: .macDesktop)
        let phoneID = DeviceIdentity(name: "iPhone", kind: .iPhone)
        let (cRaw, sPipe) = await InMemoryLinkPipe.makePair()
        let cIntercept = InterceptingLinkPipe(wrapping: cRaw)

        async let sChTask = SecureChannel.establish(over: sPipe, localIdentity: hostID, isInitiator: false)
        async let cChTask = SecureChannel.establish(over: cIntercept, localIdentity: phoneID, isInitiator: true)
        let (serverCh, clientCh) = try await (sChTask, cChTask)

        // Start capturing application frames after the handshake completes.
        await cIntercept.startRecordingEncryptedFrames()

        let firstDate = Date(timeIntervalSince1970: 1_700_000_001)
        try await clientCh.send(.ping(firstDate))
        #expect(try await serverCh.receive() == .ping(firstDate))

        // Capture frame 0 and forge a replay with counter rewritten to 1 (matching recvCounter).
        let captured = await cIntercept.recordedEncryptedFrames
        let frame0 = try #require(captured.first)
        var replayedWithNextCounter = Data(frame0)
        var nextCounter = UInt64(1).bigEndian
        replayedWithNextCounter.replaceSubrange(0..<8, with: Data(bytes: &nextCounter, count: 8))

        // Direct injection of the rewritten replay must be rejected.
        try await cRaw.sendFrame(replayedWithNextCounter)
        await #expect(throws: DeviceLinkError.self) {
            _ = try await serverCh.receive()
        }

        // Exact verbatim replay of frame 0 (old counter) must also be rejected.
        try await cRaw.sendFrame(frame0)
        await #expect(throws: DeviceLinkError.self) {
            _ = try await serverCh.receive()
        }

        await clientCh.close()
        await serverCh.close()
    }

    @Test("SecureChannel rejects handshake when peer metadata in Hello1 is tampered in flight")
    func secureChannelRejectsHello1MetadataTampering() async throws {
        let hostID = DeviceIdentity(name: "Mac mini", kind: .macDesktop)
        let otherMacID = DeviceIdentity(name: "Studio Mac", kind: .macDesktop)
        let (cRaw, sPipe) = await InMemoryLinkPipe.makePair()
        let tamperingPipe = InterceptingLinkPipe(wrapping: cRaw) { frame in
            guard var object = (try? JSONSerialization.jsonObject(with: frame)) as? [String: Any],
                object["role"] as? String == "client"
            else {
                return frame
            }
            // Tamper with peer metadata (`deviceKind` and `deviceName`) in flight.
            object["deviceKind"] = DeviceKind.iPhone.rawValue
            object["deviceName"] = "Spoofed iPhone"
            return (try? JSONSerialization.data(withJSONObject: object)) ?? frame
        }

        async let serverTask: Void = {
            do {
                _ = try await SecureChannel.establish(over: sPipe, localIdentity: hostID, isInitiator: false)
                Issue.record("Host must reject handshake with tampered Hello1 metadata")
            } catch {
                // Expected transcript/signature failure
            }
        }()
        do {
            _ = try await SecureChannel.establish(over: tamperingPipe, localIdentity: otherMacID, isInitiator: true)
            Issue.record("Client must reject host signature over tampered Hello1 metadata")
        } catch {
            // Expected transcript/signature failure
        }
        await tamperingPipe.close()
        await serverTask
        await sPipe.close()
    }

    @Test("resolvePSK allows already-paired fingerprint to reconnect with empty secret while ceremony PSK is active")
    func resolvePSKAllowsPairedReconnectDuringActiveCeremony() async throws {
        let hostID = DeviceIdentity(name: "Mac mini", kind: .macDesktop)
        let pairedPhone = DeviceIdentity(name: "Paired iPhone", kind: .iPhone)
        let newPhone = DeviceIdentity(name: "New iPhone", kind: .iPhone)
        let ceremonyPSK = Data("ohm-psk:918273:cafebabe".utf8)
        let resolver: @Sendable (String) async -> Data = { fingerprint in
            fingerprint == pairedPhone.fingerprint ? Data() : ceremonyPSK
        }

        // 1. Paired peer reconnects with no PSK while ceremony PSK is active.
        let (cPaired, sPaired) = await InMemoryLinkPipe.makePair()
        async let sPairedTask = SecureChannel.establish(
            over: sPaired,
            localIdentity: hostID,
            isInitiator: false,
            resolvePSK: resolver
        )
        async let cPairedTask = SecureChannel.establish(
            over: cPaired,
            localIdentity: pairedPhone,
            isInitiator: true,
            preSharedSecret: nil
        )
        let (sPairedCh, cPairedCh) = try await (sPairedTask, cPairedTask)
        #expect(sPairedCh.peer.fingerprint == pairedPhone.fingerprint)
        await cPairedCh.close()
        await sPairedCh.close()

        // 2. Unpaired peer without ceremony PSK must be rejected.
        let (cNoPSK, sNoPSK) = await InMemoryLinkPipe.makePair()
        async let sNoPSKTask: Void = {
            do {
                _ = try await SecureChannel.establish(
                    over: sNoPSK,
                    localIdentity: hostID,
                    isInitiator: false,
                    resolvePSK: resolver
                )
                Issue.record("Unpaired peer without ceremony PSK must fail")
            } catch {
                // Expected failure
            }
        }()
        do {
            _ = try await SecureChannel.establish(
                over: cNoPSK,
                localIdentity: newPhone,
                isInitiator: true,
                preSharedSecret: nil
            )
            Issue.record("Unpaired peer without ceremony PSK must fail")
        } catch {
            // Expected failure
        }
        await cNoPSK.close()
        await sNoPSKTask
        await sNoPSK.close()

        // 3. Unpaired peer presenting the active ceremony PSK succeeds.
        let (cNew, sNew) = await InMemoryLinkPipe.makePair()
        async let sNewTask = SecureChannel.establish(
            over: sNew,
            localIdentity: hostID,
            isInitiator: false,
            resolvePSK: resolver
        )
        async let cNewTask = SecureChannel.establish(
            over: cNew,
            localIdentity: newPhone,
            isInitiator: true,
            preSharedSecret: ceremonyPSK
        )
        let (sNewCh, cNewCh) = try await (sNewTask, cNewTask)
        #expect(sNewCh.peer.fingerprint == newPhone.fingerprint)
        await cNewCh.close()
        await sNewCh.close()
    }

    @Test("ResumeOnceBox ignores subsequent resolutions after first success (both after and before install)")
    func resumeOnceBoxIgnoresDoubleResolution() async throws {
        // 1. Resolve after install (healthy ready arrives before timeout).
        let boxAfter = ResumeOnceBox<Void>()
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            boxAfter.install(cont)
            #expect(boxAfter.resume(returning: ()) == true)
            #expect(boxAfter.resume(throwing: DeviceLinkError.timeout) == false)
            #expect(boxAfter.resume(throwing: CancellationError()) == false)
        }

        // 2. Resolve before install (ready arrives before continuation is installed).
        let boxBefore = ResumeOnceBox<Void>()
        #expect(boxBefore.resume(returning: ()) == true)
        #expect(boxBefore.resume(throwing: DeviceLinkError.timeout) == false)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            boxBefore.install(cont)
        }

        // 3. Real NWConnectionPipe over loopback stays open past waitUntilReady timeout deadline.
        let listener = try NWListener(using: .tcp)
        let serverPipeBox = AsyncStream<NWConnection>.makeStream()
        listener.newConnectionHandler = { conn in
            conn.start(queue: DispatchQueue(label: "test.loopback.server"))
            serverPipeBox.continuation.yield(conn)
        }
        let portStream = AsyncStream<NWEndpoint.Port>.makeStream()
        listener.stateUpdateHandler = { state in
            if case .ready = state, let port = listener.port {
                portStream.continuation.yield(port)
            }
        }
        let q = DispatchQueue(label: "test.loopback.client")
        listener.start(queue: q)
        defer {
            listener.cancel()
            serverPipeBox.continuation.finish()
            portStream.continuation.finish()
        }
        var portIterator = portStream.stream.makeAsyncIterator()
        let port = try #require(await portIterator.next())
        let clientConn = NWConnection(host: .ipv4(.loopback), port: port, using: .tcp)
        let clientPipe = NWConnectionPipe(connection: clientConn, routeKind: .bonjourLAN, queue: q)
        defer { Task { await clientPipe.close() } }
        try await clientPipe.waitUntilReady(timeoutSeconds: 0.15)
        var serverIterator = serverPipeBox.stream.makeAsyncIterator()
        let serverConn = try #require(await serverIterator.next())
        let serverPipe = NWConnectionPipe(connection: serverConn, routeKind: .bonjourLAN, queue: q)
        defer { Task { await serverPipe.close() } }

        // Wait well past the 0.15s timeout timer so a regressed ResumeOnceBox would have cancelled clientConn.
        try await Task.sleep(for: .milliseconds(300))
        let payload = Data("still-alive".utf8)
        try await clientPipe.sendFrame(payload)
        #expect(try await serverPipe.receiveFrame() == payload)
    }

    @Test("BoundedAcceptBuffer evicts oldest pipe without losing newer accepted pipe")
    func boundedAcceptBufferEvictionIsAtomic() async throws {
        let buffer = BoundedAcceptBuffer(capacity: 2)
        let (c1, s1) = await InMemoryLinkPipe.makePair()
        let (c2, s2) = await InMemoryLinkPipe.makePair()
        let (c3, s3) = await InMemoryLinkPipe.makePair()
        defer {
            Task {
                await c1.close()
                await c2.close()
                await c3.close()
            }
        }

        await buffer.enqueue(s1)
        await buffer.enqueue(s2)
        await buffer.enqueue(s3)

        // Oldest pipe (s1) must have been evicted and closed.
        await #expect(throws: DeviceLinkError.transportClosed) {
            try await c1.sendFrame(Data("closed".utf8))
        }
        let first = try #require(await buffer.next())
        let second = try #require(await buffer.next())
        let msg2 = Data("p2".utf8)
        let msg3 = Data("p3".utf8)
        try await c2.sendFrame(msg2)
        try await c3.sendFrame(msg3)
        #expect(try await first.receiveFrame() == msg2)
        #expect(try await second.receiveFrame() == msg3)
        await buffer.finish(throwing: nil)
    }

    @Test("Stores of one file, as Ohm and ohmd have, keep each other's devices, private to the person")
    func pairedDeviceStoresShareOneFile() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-paired-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("paired.json")
        let devices = (0..<20).map {
            LinkedDevice(
                name: "Mac \($0)", kind: .macDesktop, publicKeyFingerprint: "key-\($0)", grantedScope: .approve)
        }
        let observer = PairedDeviceStore(url: url)
        #expect(observer.devices.isEmpty)

        await withTaskGroup(of: Bool.self) { group in
            for device in devices { group.addTask { PairedDeviceStore(url: url).remember(device) } }
            for await saved in group { #expect(saved) }
        }
        #expect(observer.reload())
        #expect(Set(observer.devices.map(\.id)) == Set(devices.map(\.id)))
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)

        // What can't be read lets nobody in, and is never written over.
        let broken = Data("{".utf8)
        try broken.write(to: url)
        #expect(observer.device(fingerprint: "key-0") == nil)
        #expect(!observer.remember(devices[0]) && observer.lastError != nil)
        #expect(try Data(contentsOf: url) == broken)
    }

    @Test("Host close reports transportClosed on client while revokeAndClose reports peerRevoked")
    func hostCloseVsRevokeAndClose() async throws {
        let hostID = DeviceIdentity(name: "Mac mini", kind: .macDesktop)
        let phoneID = DeviceIdentity(name: "iPhone", kind: .iPhone)

        // 1. Ordinary host close -> client is closed, not revoked, invoke throws .transportClosed.
        do {
            let (cPipe, sPipe) = await InMemoryLinkPipe.makePair()
            async let sChTask = SecureChannel.establish(over: sPipe, localIdentity: hostID, isInitiator: false)
            async let cChTask = SecureChannel.establish(over: cPipe, localIdentity: phoneID, isInitiator: true)
            let (sCh, cCh) = try await (sChTask, cChTask)

            let (closedStream, closedContinuation) = AsyncStream<Void>.makeStream()
            let hostSession = LinkSession(channel: sCh, grantedScope: .tabsOnly)
            let clientSession = LinkSession(
                channel: cCh,
                grantedScope: .tabsOnly,
                onClosed: { closedContinuation.finish() }
            )
            await hostSession.start()
            await clientSession.start()

            await hostSession.close()
            #expect(await Self.waitForStreamFinish(closedStream))

            #expect(await !clientSession.isOpen)
            #expect(await !clientSession.isPeerRevoked)
            await #expect(throws: DeviceLinkError.transportClosed) {
                _ = try await clientSession.invoke(capability: "tabs", method: "list")
            }
        }

        // 2. Host revokeAndClose -> client is closed, revoked, invoke throws .peerRevoked.
        do {
            let (cPipe, sPipe) = await InMemoryLinkPipe.makePair()
            async let sChTask = SecureChannel.establish(over: sPipe, localIdentity: hostID, isInitiator: false)
            async let cChTask = SecureChannel.establish(over: cPipe, localIdentity: phoneID, isInitiator: true)
            let (sCh, cCh) = try await (sChTask, cChTask)

            let (closedStream, closedContinuation) = AsyncStream<Void>.makeStream()
            let hostSession = LinkSession(channel: sCh, grantedScope: .tabsOnly)
            let clientSession = LinkSession(
                channel: cCh,
                grantedScope: .tabsOnly,
                onClosed: { closedContinuation.finish() }
            )
            await hostSession.start()
            await clientSession.start()

            await hostSession.revokeAndClose()
            #expect(await Self.waitForStreamFinish(closedStream))

            #expect(await !clientSession.isOpen)
            #expect(await clientSession.isPeerRevoked)
            await #expect(throws: DeviceLinkError.peerRevoked) {
                _ = try await clientSession.invoke(capability: "tabs", method: "list")
            }
        }
    }

    @Test("LinkSession coalesces replaceable status events and bounds ordered event queues")
    func subscribeEventsCoalescesStatusAndBoundsOrderedEvents() async throws {
        let hostIdentity = DeviceIdentity(name: "Host Mac", kind: .macDesktop)
        let clientIdentity = DeviceIdentity(name: "iPhone", kind: .iPhone)
        let (clientPipe, hostPipe) = await InMemoryLinkPipe.makePair()
        async let hostChannel = SecureChannel.establish(
            over: hostPipe, localIdentity: hostIdentity, isInitiator: false,
            expectedPeerFingerprint: clientIdentity.fingerprint)
        async let clientChannel = SecureChannel.establish(
            over: clientPipe, localIdentity: clientIdentity, isInitiator: true,
            expectedPeerFingerprint: hostIdentity.fingerprint)
        let hostSession = LinkSession(channel: try await hostChannel, grantedScope: .tabsOnly)
        let clientSession = LinkSession(channel: try await clientChannel, grantedScope: .tabsOnly)
        await hostSession.start()
        await clientSession.start()
        let stream = await clientSession.subscribeEvents(capability: RemoteAgentStreamEvent.capabilityID)
        let sessionID = UUID()
        for seq in 0..<100 {
            try await hostSession.emit(
                event: LinkStreamEvent(
                    capability: RemoteAgentStreamEvent.capabilityID,
                    sessionID: sessionID,
                    kind: RemoteAgentStreamEvent.chatsChangedKind,
                    sequence: seq))
        }
        for seq in 0..<300 {
            try await hostSession.emit(
                event: LinkStreamEvent(
                    capability: RemoteAgentStreamEvent.capabilityID,
                    sessionID: sessionID,
                    kind: RemoteAgentStreamEvent.wireKind,
                    sequence: seq))
        }
        try await Task.sleep(for: .milliseconds(100))
        var iterator = stream.makeAsyncIterator()
        var orderedSequences: [Int] = []
        for _ in 0..<256 {
            let event = try #require(await iterator.next())
            #expect(event.kind == RemoteAgentStreamEvent.wireKind)
            orderedSequences.append(try #require(event.sequence))
        }
        #expect(orderedSequences == Array(0..<256))
        let coalesced = try #require(await iterator.next())
        #expect(coalesced.kind == RemoteAgentStreamEvent.chatsChangedKind)
        #expect(coalesced.sequence == 99)
        await hostSession.close()
        await clientSession.close()
    }

    @Test("LinkSession.invoke fails promptly with CancellationError when the caller task is cancelled")
    func invokeCleansUpImmediatelyOnCancellation() async throws {
        struct HangingCapability: LinkCapability {
            let id = "hang"
            func minimumScope(for method: String) -> DeviceLinkScope { .tabsOnly }
            func serve(_ call: LinkCall, peer: PeerContext) async throws -> LinkReply {
                try await Task.sleep(for: .seconds(60))
                return LinkReply(callID: call.callID)
            }
        }
        let hostIdentity = DeviceIdentity(name: "Host Mac", kind: .macDesktop)
        let clientIdentity = DeviceIdentity(name: "iPhone", kind: .iPhone)
        let (clientPipe, hostPipe) = await InMemoryLinkPipe.makePair()
        async let hostChannel = SecureChannel.establish(
            over: hostPipe, localIdentity: hostIdentity, isInitiator: false,
            expectedPeerFingerprint: clientIdentity.fingerprint)
        async let clientChannel = SecureChannel.establish(
            over: clientPipe, localIdentity: clientIdentity, isInitiator: true,
            expectedPeerFingerprint: hostIdentity.fingerprint)
        let hostSession = LinkSession(channel: try await hostChannel, grantedScope: .tabsOnly)
        await hostSession.register(HangingCapability())
        let clientSession = LinkSession(channel: try await clientChannel, grantedScope: .tabsOnly)
        await hostSession.start()
        await clientSession.start()

        let started = ContinuousClock.now
        let task = Task {
            try await clientSession.invoke(capability: "hang", method: "wait", timeoutSeconds: 60)
        }
        try await Task.sleep(for: .milliseconds(30))
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("Expected CancellationError")
        } catch is CancellationError {
            #expect(ContinuousClock.now - started < .seconds(2))
        }
        await hostSession.close()
        await clientSession.close()
    }

    private static func waitForStreamFinish(
        _ stream: AsyncStream<Void>,
        timeout: Duration = .seconds(5)
    ) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                var iterator = stream.makeAsyncIterator()
                while await iterator.next() != nil {}
                return true
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return false
            }
            let finished = await group.next() ?? false
            group.cancelAll()
            return finished
        }
    }
}

private actor InterceptingLinkPipe: LinkPipe {
    nonisolated let routeKind: LinkRouteKind
    private let wrapped: any LinkPipe
    private let transformOutgoing: (@Sendable (Data) -> Data)?
    private var recordingEncrypted = false
    private(set) var recordedEncryptedFrames: [Data] = []

    init(wrapping wrapped: any LinkPipe, transformOutgoing: (@Sendable (Data) -> Data)? = nil) {
        self.routeKind = wrapped.routeKind
        self.wrapped = wrapped
        self.transformOutgoing = transformOutgoing
    }

    func startRecordingEncryptedFrames() {
        recordingEncrypted = true
    }

    func sendFrame(_ data: Data) async throws {
        let outgoing = transformOutgoing?(data) ?? data
        if recordingEncrypted {
            recordedEncryptedFrames.append(outgoing)
        }
        try await wrapped.sendFrame(outgoing)
    }

    func receiveFrame() async throws -> Data {
        try await wrapped.receiveFrame()
    }

    func close() async {
        await wrapped.close()
    }
}
