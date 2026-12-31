import AppKit
import CoreGraphics
import CoreVideo
import Foundation
import Observation
import OhmAgentRuntime
import OhmCore
import OhmDeviceLink
import OhmDeviceLinkHost
import ScreenCaptureKit
import Synchronization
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

    func testMagicDNSHostsFiltersNormalizesAndDeduplicatesTailscaleRoutes() {
        let mini = LinkedDevice(
            name: "Mac mini", kind: .macDesktop, publicKeyFingerprint: "fp-mini", grantedScope: .approve,
            routes: [
                .init(kind: .bonjourLAN, endpoint: "Mac mini", serviceName: "Mac mini"),
                .init(kind: .tailscaleTCP, endpoint: "  Mini.Tail8b9c7.ts.net.  ", port: 48_921),
                .init(kind: .tailscaleTCP, endpoint: "100.104.44.70", port: 48_921),
                .init(kind: .tailscaleHTTPS, endpoint: "https://mini-https.tail8b9c7.ts.net", port: 443),
                .init(kind: .directURL, endpoint: "direct.tail8b9c7.ts.net", port: 443),
                .init(kind: .tailscaleTCP, endpoint: "ts.net.example.com", port: 48_921),
                .init(kind: .tailscaleTCP, endpoint: ".ts.net", port: 48_921),
                .init(kind: .tailscaleTCP, endpoint: "..ts.net", port: 48_921),
                .init(kind: .tailscaleTCP, endpoint: "https://bad.tail8b9c7.ts.net", port: 48_921),
                .init(kind: .tailscaleTCP, endpoint: "mini .tail8b9c7.ts.net", port: 48_921),
                .init(kind: .tailscaleTCP, endpoint: "mini.tail8b9c7.ts.net", port: 50_000),
            ])
        let book = LinkedDevice(
            name: "MacBook Pro", kind: .macBook, publicKeyFingerprint: "fp-book", grantedScope: .approve,
            routes: [
                .init(kind: .tailscaleTCP, endpoint: "m4mbp.tail8b9c7.ts.net..", port: nil),
                .init(kind: .tailscaleTCP, endpoint: "mini.tail8b9c7.ts.net", port: 48_921),
                .init(kind: .tailscaleTCP, endpoint: "badport.tail8b9c7.ts.net", port: 70_000),
            ])
        let phone = LinkedDevice(
            name: "iPhone", kind: .iPhone, publicKeyFingerprint: "fp-phone", grantedScope: .tabsOnly,
            routes: [.init(kind: .tailscaleTCP, endpoint: "phone.tail8b9c7.ts.net", port: 48_921)])

        XCTAssertEqual(
            OhmDeviceLinkBridge.magicDNSHosts(of: [mini, book, phone]),
            [
                .init(host: "mini.tail8b9c7.ts.net", port: 48_921),
                .init(host: "m4mbp.tail8b9c7.ts.net", port: LANLinkTransport.defaultPort),
                .init(host: "badport.tail8b9c7.ts.net", port: LANLinkTransport.defaultPort),
            ])
        XCTAssertEqual(OhmDeviceLinkBridge.tailnetKey(for: "mini.tail8b9c7.ts.net"), "tail8b9c7.ts.net")
        XCTAssertEqual(OhmDeviceLinkBridge.tailnetKey(for: "m4mbp.tail8b9c7.ts.net"), "tail8b9c7.ts.net")
        XCTAssertEqual(OhmDeviceLinkBridge.tailnetKey(for: "short.ts.net"), "short.ts.net")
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

    // MARK: - Actions - Screen Sharing

    // MARK: - Actions - Chats on another Mac

    func testARemoteTurnSaysEverythingOnceThroughLostAnswersFramesAndLinks() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "ohm-remote-turn-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let host = DeviceIdentity(name: "Mini", kind: .macDesktop, isIsolated: true)
        let mac = ScriptedMac(host: host)
        let bridge = OhmDeviceLinkBridge(archive: .init(url: dir.appending(path: "paired.json")), lanTransport: mac)
        bridge.remember(
            LinkedDevice(
                id: host.deviceID, name: host.name, kind: host.kind, publicKeyFingerprint: host.fingerprint,
                publicKeyData: host.publicKeyData, grantedScope: .approve))
        let request = BrowserAskTurnRequest(
            threadID: UUID(), turnID: UUID(), prompt: "please merge", steer: false, providerID: nil, modelID: nil,
            effortID: nil, workspacePath: nil, clearWorkspace: false, hostDeviceID: host.deviceID,
            remoteSessionID: mac.sessionID, page: nil)
        // The Mac answered the same words before, and drops the link before it says it took them again.
        await mac.begin(earlier: "please merge", dropsAnswer: true)

        var reply = ""
        var outcomes: [String] = []
        var acknowledged: [UUID] = []
        for await event in OhmRemoteAskBackend(bridge: bridge).run(request) {
            switch event {
            case .acknowledged(let id): acknowledged.append(id)
            case .textDelta(let text): reply += text
            case .reply(let text, _): reply = text
            case .completed: outcomes.append("completed")
            case .failed(let message): outcomes.append(message)
            case .lost: outcomes.append("lost")
            default: break
            }
            switch reply {
            case "": break
            // A frame goes missing, then the link, then nothing tells of what comes after.
            case "One ":
                await mac.say("two ", isLost: true)
                await mac.say("three ")
            case "One two three ":
                await mac.dropLink()
                await mac.say("four ")
            // The chat goes straight on in a turn of its own.
            case "One two three four ": await mac.finish(thenRuns: "Wake")
            default: break
            }
        }
        XCTAssertEqual(reply, "One two three four ")
        XCTAssertEqual(outcomes, ["completed"])
        XCTAssertEqual(acknowledged, [request.turnID], "Whether or not a snapshot brings words of its own.")
        let taken = await mac.taken
        XCTAssertEqual(taken, [request.turnID.uuidString], "Sent again after a lost answer, it runs once")
        await bridge.closeAll()
    }

    func testAChatItsMacRefusedStartsAnewWithAllOfItsFirstMessage() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "ohm-remote-refusal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let host = DeviceIdentity(name: "Mini", kind: .macDesktop, isIsolated: true)
        let mac = ScriptedMac(host: host)
        let bridge = OhmDeviceLinkBridge(archive: .init(url: dir.appending(path: "paired.json")), lanTransport: mac)
        bridge.remember(
            LinkedDevice(
                id: host.deviceID, name: host.name, kind: host.kind, publicKeyFingerprint: host.fingerprint,
                publicKeyData: host.publicKeyData, grantedScope: .approve))
        let store = AskSessionStore(
            local: nil, remote: OhmRemoteAskBackend(bridge: bridge),
            deviceLink: DeviceLinkSessionStore(bridge: bridge, hosting: nil),
            archive: OhmLocalArchive(url: dir.appending(path: "threads.json")))
        store.isSpaceLocked = { _ in false }
        let source = store.startThread(in: UUID(), on: host.deviceID)
        let session = UUID()
        store.update(source.id) {
            $0.turns = [BrowserAskTurn(id: UUID(), prompt: "One", reply: "Yes.", state: .done)]
            $0.remoteSessionID = session
        }
        let fork = try XCTUnwrap(store.forkThread(source.id))
        await mac.refuse("Unlock it")
        store.send("Go on", in: fork.id)
        while store.thread(fork.id)?.isRunning == true { try await Task.sleep(for: .milliseconds(5)) }
        let refused = try XCTUnwrap(store.thread(fork.id))
        XCTAssertEqual(refused.turns.last?.state, .failed("Unlock it"))
        XCTAssertNil(refused.remoteSessionID)
        XCTAssertNil(refused.turns.last?.remoteMessageID)

        store.retry(try XCTUnwrap(refused.turns.last?.id), in: fork.id)
        while store.thread(fork.id)?.isRunning == true { try await Task.sleep(for: .milliseconds(5)) }
        let received = await mac.received
        XCTAssertEqual(received.map(\.forkedFromSessionID), [session, session])
        await bridge.closeAll()
    }

    func testAMacRefusesAForkOfAChatThatIsLockedOrThatItDoesNotHave() async throws {
        let app = try BrowserMacApplication()
        let ask = app.ohm.activate().ask
        let space = try XCTUnwrap(app.browser.shownSpace)
        let source = BrowserAskThread(
            id: UUID(), title: "Bank",
            turns: [BrowserAskTurn(id: UUID(), prompt: "Secret", reply: "Top secret", state: .done)],
            spaceID: space.id)
        ask.threads.append(source)
        XCTAssertNil(app.browser.setSpaceLock(true, in: space.id))
        app.spaceAccess.lock(space.id)
        defer {
            ask.threads.removeAll { $0.id == source.id }
            _ = app.browser.setSpaceLock(false, in: space.id)
        }
        let host = OhmMacDeviceLinkHost(application: app, bridge: OhmDeviceLinkBridge(), ask: { ask })
        for sourceID in [source.id, UUID()] {
            let forkID = UUID()
            let answer = await host.send(
                RemoteChatSendRequest(
                    sessionID: forkID, prompt: "Go on", turnID: UUID().uuidString, forkedFromSessionID: sourceID))
            XCTAssertEqual(answer?.session.wasRefused, true)
            XCTAssertNotNil(answer?.messages.last?.errorMessage)
            XCTAssertNotEqual(answer?.session.title, "Bank fork")
            XCTAssertNil(ask.threadMetadata(forkID))
        }
        XCTAssertNil(
            ask.hostTurn(
                sessionID: UUID(), prompt: "Go on", steer: false, workspacePath: nil, clearWorkspace: false, page: nil,
                forkedFrom: UUID()))
    }

    func testRemoteOffloadSendsCleanPromptOutOfBandHandoffAndEphemeralFlag() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "ohm-remote-handoff-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let host = DeviceIdentity(name: "Mini", kind: .macDesktop, isIsolated: true)
        let mac = ScriptedMac(host: host)
        let bridge = OhmDeviceLinkBridge(archive: .init(url: dir.appending(path: "paired.json")), lanTransport: mac)
        bridge.remember(
            LinkedDevice(
                id: host.deviceID, name: host.name, kind: host.kind, publicKeyFingerprint: host.fingerprint,
                publicKeyData: host.publicKeyData, grantedScope: .approve))

        let request = BrowserAskTurnRequest(
            threadID: UUID(), turnID: UUID(), prompt: "how to solve that js behavioral", steer: false,
            providerID: nil, modelID: nil, effortID: nil, workspacePath: nil, clearWorkspace: false,
            hostDeviceID: host.deviceID, remoteSessionID: nil, page: nil,
            priorTurns: [BrowserAskTurn(id: UUID(), prompt: "First turn", reply: "First reply", state: .done)],
            isOffloaded: true)

        let backend = OhmRemoteAskBackend(bridge: bridge)
        _ = try await backend.chats(on: host.deviceID)
        for await event in backend.run(request) {
            if case .remoteSession = event {
                await mac.finish(thenRuns: "done")
                break
            }
        }
        let received = await mac.received
        let sent = try XCTUnwrap(received.first)
        XCTAssertEqual(sent.prompt, "how to solve that js behavioral")
        XCTAssertFalse(sent.prompt.contains("### Earlier in this conversation"))
        XCTAssertEqual(sent.isEphemeralOffload, true)
        let context = try XCTUnwrap(sent.handoffContext)
        XCTAssertTrue(context.contains("User: First turn"))
        XCTAssertTrue(context.contains("Assistant: First reply"))
        XCTAssertFalse(context.contains("User message:"))

        // Re-using an existing remote session sends no handoffContext and leaves isEphemeralOffload nil when not offloaded.
        var followUp = request
        followUp.remoteSessionID = mac.sessionID
        followUp.isOffloaded = false
        XCTAssertNil(OhmRemoteAskBackend.handoffContext(for: followUp, isNewSession: false))
        await bridge.closeAll()
    }

    func testHostChatsExcludesEphemeralOffloadThreads() throws {
        let app = try BrowserMacApplication()
        let ask = app.ohm.activate().ask
        let space = try XCTUnwrap(app.browser.shownSpace)
        let normal = BrowserAskThread(
            id: UUID(), title: "Visible chat",
            turns: [BrowserAskTurn(id: UUID(), prompt: "Hi", reply: "Hello", state: .done)],
            spaceID: space.id)
        var ephemeral = BrowserAskThread(
            id: UUID(), title: "Shadow offload",
            turns: [BrowserAskTurn(id: UUID(), prompt: "Offloaded", reply: "", state: .running)],
            spaceID: space.id)
        ephemeral.isEphemeralOffload = true
        // Devices drop the turns of a chat rewound to its start, and keep the chat.
        var rewound = BrowserAskThread(id: UUID(), title: "Rewound chat", spaceID: space.id)
        rewound.rewoundTurnIDs = [UUID()]
        (rewound.delegatedTrustCeiling, rewound.delegatedDepth) = (.look, 2)
        ask.threads.append(contentsOf: [normal, ephemeral, rewound])
        defer {
            ask.threads.removeAll { [normal.id, ephemeral.id, rewound.id].contains($0.id) }
        }
        let host = OhmMacDeviceLinkHost(
            application: app, bridge: OhmDeviceLinkBridge(), ask: { ask })
        let list = host.chats()
        let listedIDs = Set(list.chats.map(\.id))
        XCTAssertTrue(listedIDs.contains(normal.id))
        XCTAssertFalse(listedIDs.contains(ephemeral.id))
        let summary = try DeviceLinkCodec.decode(
            RemoteChatList.self, from: DeviceLinkCodec.encode(list)
        ).chats.first { $0.id == rewound.id }
        let copy = OhmRemoteAskBackend.chat(try XCTUnwrap(summary), on: UUID()).thread
        XCTAssertEqual(copy.rewoundTurnIDs, rewound.rewoundTurnIDs)
        XCTAssertEqual(copy.delegatedTrustCeiling, .look, "A fork made on the device is held to it as well.")
        XCTAssertEqual(copy.delegatedDepth, 2)
        XCTAssertEqual(list.handoffContextVersion, 1)
        XCTAssertGreaterThanOrEqual(list.hostLoad?.activeTurns ?? 0, 1)
        XCTAssertNil(ask.shellSummary(for: ephemeral.id))
    }

    func testEncodedDetailRefusesToReturnContentIfSpaceLocksBeforeReturn() async throws {
        let app = try BrowserMacApplication()
        let ask = app.ohm.activate().ask
        let space = try XCTUnwrap(app.browser.shownSpace)
        let workspace = app.browser.family.workspaceID
        let core = app.browser.core
        let thread = BrowserAskThread(
            id: UUID(), title: "Private chat",
            turns: [BrowserAskTurn(id: UUID(), prompt: "Secret", reply: "Top secret", state: .done)],
            spaceID: space.id)
        ask.threads.append(thread)
        defer {
            ask.threads.removeAll { $0.id == thread.id }
            _ = app.browser.setSpaceLock(false, in: space.id)
        }
        XCTAssertNil(app.browser.setSpaceLock(true, in: space.id))
        let unlockRequest = UUID()
        try core.send(BeginUnlockingSpace(workspaceID: workspace, spaceID: space.id, requestID: unlockRequest))
        try core.send(FinishUnlockingSpace(spaceID: space.id, requestID: unlockRequest, authenticated: true))

        let host = OhmMacDeviceLinkHost(application: app, bridge: OhmDeviceLinkBridge(), ask: { ask })
        let request = RemoteChatSessionRequest(sessionID: thread.id)

        // Unlocked Space returns the encoded detail.
        let allowed = await host.encodedDetail(for: thread, requireShareableAfter: true, request: request)
        XCTAssertNotNil(allowed)

        // Locking the Space after delta computation must refuse to return chat content.
        let blocked = await host.encodedDetail(for: thread, requireShareableAfter: true, request: request) {
            app.spaceAccess.lock(space.id)
        }
        XCTAssertNil(blocked)
    }

    func testHoldingEscapeReleasesLocalInputUntilThePictureIsClicked() async throws {
        let controller = AskTakeoverController(bridge: OhmDeviceLinkBridge())
        let view = TakeoverNSView(controller: controller)
        let size = CGSize(width: 640, height: 360)
        view.frame = CGRect(origin: .zero, size: CGSize(width: 640, height: 480))
        func update(controlling: Bool, acceptsInput: Bool? = nil) {
            view.update(
                OrbitLiveSurfaceState(
                    picture: size, remote: size, isControlling: controlling,
                    acceptsInput: acceptsInput ?? controlling, isShown: true, hasPicture: true,
                    isPillHovered: false, mac: "Mac"), showsActualSize: false)
        }
        func escape(_ type: NSEvent.EventType, repeating: Bool = false) throws -> NSEvent {
            try XCTUnwrap(
                NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                    characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: repeating, keyCode: 53))
        }
        func click(y: CGFloat) throws {
            view.mouseDown(
                with: try XCTUnwrap(
                    NSEvent.mouseEvent(
                        with: .leftMouseDown, location: CGPoint(x: 320, y: y), modifierFlags: [], timestamp: 0,
                        windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
        }
        var dismissed = false
        view.onEscape = { dismissed = true }
        update(controlling: true)
        // Pressing another key before Escape comes up commits a tap and cancels the local hold.
        view.keyDown(with: try escape(.keyDown))
        let tab = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
        view.keyDown(with: tab)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertTrue(view.sendsKeysToRemote)
        view.keyUp(with: try escape(.keyUp))
        view.keyDown(with: try escape(.keyDown))
        view.keyUp(with: try escape(.keyUp))
        XCTAssertTrue(view.sendsKeysToRemote)
        view.keyDown(with: try escape(.keyDown))
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertFalse(view.capturesInput)
        XCTAssertFalse(view.sendsKeysToRemote)
        view.keyDown(with: try escape(.keyDown, repeating: true))
        view.keyUp(with: try escape(.keyUp))
        XCTAssertFalse(dismissed)
        // A transient picture interruption and recovery must never silently recapture keyboard input.
        update(controlling: true, acceptsInput: false)
        update(controlling: true, acceptsInput: true)
        XCTAssertFalse(view.capturesInput)
        XCTAssertFalse(view.sendsKeysToRemote)
        try click(y: 10)
        XCTAssertFalse(view.sendsKeysToRemote)
        try click(y: 240)
        XCTAssertTrue(view.capturesInput)
        XCTAssertTrue(view.sendsKeysToRemote)
        update(controlling: false)
        try click(y: 240)
        XCTAssertFalse(view.sendsKeysToRemote)
    }

    func testStoppedDesktopCannotReuseALateSampleForAForcedKeyFrame() async throws {
        // Desktop refinement passes carry paintover = true; initial motion frame does not.
        let output = OhmTakeoverCapture.DesktopOutput(failed: { _, _ in })
        var buffer: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_32BGRA, nil, &buffer), kCVReturnSuccess)
        let sample = OhmTakeoverEncoder.DesktopSample(buffer: try XCTUnwrap(buffer))
        output.store(sample)
        let initial = try XCTUnwrap(output.takeMarked(force: false))
        XCTAssertFalse(initial.paintover)
        XCTAssertNotNil(output.takeMarked(force: true))
        XCTAssertNil(output.takeMarked(force: false))
        try await Task.sleep(for: .milliseconds(180))
        let refined = try XCTUnwrap(output.takeMarked(force: false))
        XCTAssertTrue(refined.paintover)
        output.invalidate()
        output.store(sample)
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertNil(output.takeMarked(force: false))
        XCTAssertNil(output.takeMarked(force: true))
    }

    func testVideoRecoveryRequiresAValidKeyFrameAfterARejectedFrame() async throws {
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let maybeEncoded = await OhmTakeoverEncoder().encodeImage(image, forceKeyFrame: true)
        let encoded = try XCTUnwrap(maybeEncoded)
        let picture = AskLivePicture()
        let keyFrame = MediaFrame(
            codec: .h264, isKeyFrame: true, width: 640, height: 360, geometryGeneration: 1, sequence: 1,
            captureHostTimeNs: encoded.captureHostTimeNs, parameterSets: encoded.parameterSets,
            payload: encoded.payload)
        XCTAssertTrue(picture.showFast(keyFrame))
        XCTAssertFalse(picture.needsKeyFrame)
        let wrongSize = MediaFrame(
            codec: .h264, isKeyFrame: false, width: 638, height: 360, geometryGeneration: 1, sequence: 2,
            captureHostTimeNs: encoded.captureHostTimeNs, parameterSets: [], payload: Data([0, 0, 0, 2, 0x41, 0x80]))
        XCTAssertFalse(picture.showFast(wrongSize))
        XCTAssertTrue(picture.needsKeyFrame)
        XCTAssertTrue(picture.showFast(keyFrame))
        XCTAssertFalse(picture.needsKeyFrame)
    }

    func testAPictureTooBigForAnotherMacGoesAlongSmaller() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Noise, which no format makes small.
        let side = 2_000
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        arc4random_buf(&bytes, bytes.count)
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        let image = try XCTUnwrap(
            CGImage(
                width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let shot = folder.appending(path: "Pasted Image.png")
        try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(to: shot)
        let notes = folder.appending(path: "notes.txt")
        try Data("words".utf8).write(to: notes)

        let sent = await RemoteChatAttachment.pictures(
            of: [shot, shot, notes].map { BrowserAskAttachment(fileURL: $0) })
        XCTAssertEqual(sent.map(\.filename), ["Pasted Image.jpg", "Pasted Image.jpg"])
        XCTAssertTrue(RemoteChatAttachment.areValid(sent), "What goes along must be what the other Mac takes.")
    }

    func testLiveStreamHaltsImmediatelyWhenObservedAccessChanges() async {
        let flag = TestAccessFlag()
        let window = OhmMacComputerWindow(
            id: 0, pid: 0, layer: 0, bounds: CGRect(x: 0, y: 0, width: 320, height: 240),
            title: nil, isOnScreen: false)
        let stream = OhmLiveStream(
            id: UUID(), target: .appWindow(window),
            capture: OhmTakeoverCapture(source: .appWindow(nil, window), maxWidth: 320))
        defer { stream.close() }
        let revoked = expectation(description: "Revoked promptly without waiting for watchdog")
        let started = ContinuousClock.now
        stream.observeAccess(
            allowed: { flag.allowed },
            onRevoked: { revoked.fulfill() })
        try? await Task.sleep(for: .milliseconds(30))
        flag.allowed = false
        await fulfillment(of: [revoked], timeout: 0.5)
        XCTAssertLessThan(ContinuousClock.now - started, .milliseconds(500))
    }

    func testDelayedKeysExpireOnReleaseDowngradeAndStreamTeardown() async {
        let controller = AskTakeoverController(bridge: OhmDeviceLinkBridge())
        let session = AskLiveSession.handoff(
            AskTakeoverRequest(
                hostDeviceID: UUID(), hostName: "Mac", chatID: UUID(), remoteSessionID: UUID(), target: .chat,
                title: "Test", siteHost: "example.com"))
        controller.start(session)
        let held = controller.inputGeneration
        controller.releaseInputs()
        let released = controller.inputGeneration
        XCTAssertNotEqual(held, released)
        controller.setControlling(false)
        let relinquished = controller.inputGeneration
        XCTAssertNotEqual(released, relinquished)
        XCTAssertFalse(controller.sendInput(.init(kind: .keyDown, keyCode: 123)))
        _ = await controller.stop(session.id)
        XCTAssertNotEqual(relinquished, controller.inputGeneration)
    }

    func testOnlyWatchDropsPendingInputAndReleasesOnlySentPresses() {
        var queue = AskTakeoverController.InputQueue()
        queue.append(.init(kind: .keyDown, keyCode: 4))
        queue.append(.init(kind: .pointerDown, u: 0.2, v: 0.5))
        XCTAssertEqual(queue.takeBatch(desktop: true)?.map(\.kind), [.keyDown])
        XCTAssertEqual(queue.takeBatch(desktop: true)?.map(\.kind), [.pointerDown])
        queue.append(.init(kind: .text, text: "unsent"))
        queue.append(.init(kind: .keyUp, keyCode: 4))
        queue.append(.init(kind: .keyDown, keyCode: 7))
        queue.append(.init(kind: .pointerMove, u: 0.8, v: 0.1))
        queue.relinquishControl()
        XCTAssertEqual(
            queue.takeBatch(desktop: true),
            [
                .init(kind: .keyUp, keyCode: 4),
                .init(kind: .pointerUp, u: 0.2, v: 0.5, button: 0, clickCount: 1),
            ])
        XCTAssertNil(queue.takeBatch(desktop: true))
    }

    func testTypingShipsTogetherAndASavedSecretShipsApart() {
        var queue = AskTakeoverController.InputQueue()
        for letter in ["h", "é", "y"] { queue.append(.init(kind: .text, text: letter)) }
        queue.append(.init(kind: .keyDown, keyCode: 51))
        queue.append(.init(kind: .text, text: "a"))
        for secret in ["one", "two"] {
            queue.append(.init(kind: .text, text: secret, secretOrigin: "https://example.com"))
        }
        queue.append(.init(kind: .text, text: "b"))
        XCTAssertEqual(
            queue.takeBatch(desktop: false),
            [
                .init(kind: .text, text: "héy"), .init(kind: .keyDown, keyCode: 51), .init(kind: .text, text: "a"),
                .init(kind: .text, text: "one", secretOrigin: "https://example.com"),
                .init(kind: .text, text: "two", secretOrigin: "https://example.com"), .init(kind: .text, text: "b"),
            ])
        queue.append(.init(kind: .text, text: String(repeating: "a", count: 3_999)))
        queue.append(.init(kind: .text, text: "é!"))
        XCTAssertEqual(queue.takeBatch(desktop: false)?.map { $0.text?.utf16.count }, [3_999])
        XCTAssertEqual(queue.takeBatch(desktop: false)?.map(\.text), ["é!"])
    }

    /// Typing and frames read the last answer at once, however long the page takes to give the next.
    func testFocusAnswersWithoutWaitingAndLooksAgainAfterAMove() async throws {
        var asked: [CheckedContinuation<TakeoverFocusedField?, Never>] = []
        var document = 1
        var changes = 0
        let focus = OhmTakeoverFocus(
            document: { document }, look: { await withCheckedContinuation { asked.append($0) } })
        focus.onChange = { changes += 1 }
        func settle(_ count: Int) async throws {
            for _ in 0..<200 where asked.count < count { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(asked.count, count)
        }
        XCTAssertNil(focus.current)
        try await settle(1)
        // The input came while the page was being asked, so that answer may be older than it.
        focus.inputMovedFocus()
        asked[0].resume(returning: nil)
        try await settle(2)
        let field = TakeoverFocusedField(
            point: TakeoverPoint(u: 0.4, v: 0.3),
            rect: TakeoverRect(u: 0.2, v: 0.25, width: 0.4, height: 0.08),
            kind: .username)
        asked[1].resume(returning: field)
        for _ in 0..<200 where focus.current == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(focus.current, field)
        XCTAssertEqual(changes, 1)
        // A new document has no focused field until it says so.
        document = 2
        XCTAssertNil(focus.current)
        focus.stop()
        for waiting in asked.dropFirst(2) { waiting.resume(returning: nil) }
    }

    func testOnlyTheNewestLiveSessionStaysAndAnEndedOneTakesNothingWithIt() {
        let sessions = OhmLiveSessions()
        let (screen, page) = (UUID(), UUID())
        var ended: [UUID] = []
        func begin(_ id: UUID) { sessions.begin(id) { ended.append(id) } }
        begin(screen)
        // Another source of the same share isn't another session.
        begin(screen)
        XCTAssertEqual(ended, [])
        begin(page)
        XCTAssertEqual(ended, [screen])
        sessions.finish(screen)
        begin(screen)
        XCTAssertEqual(ended, [screen, page])
        sessions.finish(screen)
        begin(page)
        XCTAssertEqual(ended, [screen, page])
    }

    /// A password manager or a private window that opens while a display is shared is left out of it, and the share goes
    /// on. An app that opens, and Ohm's ordinary windows, show and take clicks.
    func testProtectedWindowsLeaveASharedDesktopWithoutEndingIt() async throws {
        let ohm = getpid()
        func window(_ id: CGWindowID, _ pid: pid_t, layer: Int = 0) -> OhmMacComputerWindow {
            OhmMacComputerWindow(
                id: id, pid: pid, layer: layer, bounds: CGRect(x: 0, y: 0, width: 100, height: 100), title: nil,
                isOnScreen: true, owner: pid == 1 ? "Window Server" : "App")
        }
        let (menuBar, editor, vault, newApp) = (window(1, 1, layer: 24), window(2, 20), window(3, 30), window(4, 40))
        let (page, settings, late) = (window(5, ohm), window(6, ohm), window(7, 70))
        let screen = Mutex([menuBar, editor])
        var front = editor
        var updates = 0
        let gate = AsyncSignal()
        let shield = OhmDesktopShield(
            desktop: .init(
                windows: { screen.withLock { $0 } },
                windowAt: { point in point.y < 5 ? menuBar : screen.withLock { $0.last } },
                typingTargets: { [front.pid] }, keyWindow: { front.id },
                bounds: { CGRect(x: 0, y: 0, width: 100, height: 100) },
                isRefused: { pid, _ in [vault.pid, late.pid].contains(pid) },
                showsOhmWindow: { $0.id == page.id }))
        var retries = 0
        shield.start(
            covering: .init(hiddenApps: [ohm], bounds: CGRect(x: 0, y: 0, width: 100, height: 100)),
            update: {
                updates += 1
                let shown = screen.withLock { $0 }
                await gate.wait()
                return .init(
                    hiddenApps: Set([ohm] + [vault, late].filter(shown.contains).map(\.pid)),
                    exceptions: shown.contains(page) ? [page.id] : [],
                    bounds: CGRect(x: 0, y: 0, width: 100, height: 100))
            }, retryPicture: { retries += 1 })
        defer { shield.stop() }
        func isSent(within limit: Duration = .seconds(2)) async -> Bool {
            await waitUntil(timeout: limit) { shield.admit() != nil }
        }
        let center = OhmTakeoverInput.Destination.pointer(CGPoint(x: 50, y: 50))
        XCTAssertNotNil(shield.admit())
        XCTAssertNil(shield.rejection(of: center))

        // Any other app that opens shows as soon as it has been looked at.
        screen.withLock { $0.append(newApp) }
        XCTAssertNil(shield.admit())
        let showsNewApp = await isSent()
        XCTAssertTrue(showsNewApp)
        XCTAssertNil(shield.rejection(of: center))
        XCTAssertEqual(updates, 0)

        // No picture goes out with a protected window until the filter leaves it out.
        screen.withLock { $0.append(vault) }
        front = vault
        let leaks = await isSent(within: .milliseconds(500))
        XCTAssertFalse(leaks)
        XCTAssertEqual(updates, 1)
        // Another one opens before the filter for the first is there, and gets a filter of its own.
        screen.withLock { $0.insert(late, at: 0) }
        await gate.open()
        let goesOn = await isSent()
        XCTAssertTrue(goesOn)
        XCTAssertGreaterThan(retries, 0)
        XCTAssertTrue(shield.applied.hides(vault) && shield.applied.hides(late))
        XCTAssertEqual(shield.rejection(of: center), .protectedTarget)
        XCTAssertEqual(shield.rejection(of: .keyboard), .protectedTarget)
        XCTAssertEqual(shield.rejection(of: .pointer(CGPoint(x: 50, y: 2))), .protectedTarget)

        // It goes, and everything is as before.
        screen.withLock { _ = $0.removeLast() }
        front = editor
        let isBack = await isSent()
        XCTAssertTrue(isBack)
        XCTAssertNil(shield.rejection(of: center))
        XCTAssertNil(shield.rejection(of: .pointer(CGPoint(x: 50, y: 2))))
        XCTAssertNil(shield.rejection(of: .keyboard))

        // Ohm's own windows are hidden until known to be ordinary, so Settings needs no new filter.
        let before = updates
        screen.withLock { $0.append(settings) }
        front = settings
        let hidesSettings = await isSent()
        XCTAssertTrue(hidesSettings)
        XCTAssertEqual(updates, before)
        XCTAssertEqual(shield.rejection(of: center), .protectedTarget)
        XCTAssertEqual(shield.rejection(of: .keyboard), .protectedTarget)
        screen.withLock { $0.append(page) }
        front = page
        let showsPage = await waitUntil(timeout: .seconds(2)) { shield.applied.exceptions == [page.id] }
        XCTAssertTrue(showsPage)
        XCTAssertNotNil(shield.admit())
        XCTAssertNil(shield.rejection(of: center))
        XCTAssertNil(shield.rejection(of: .keyboard))

        shield.stop()
        XCTAssertNil(shield.admit())
    }

    /// A window that turns private keeps its ID. Nothing taken before leaves from that moment on, encoded or not, and
    /// pictures go out again only once a new filter made them.
    func testAWindowThatTurnsPrivateStopsWhatWasTakenBefore() async {
        let access = TestAccessFlag()
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
        let page = OhmMacComputerWindow(
            id: 5, pid: getpid(), layer: 0, bounds: bounds, title: nil, isOnScreen: true)
        let gate = AsyncSignal()
        var updates = 0
        let shield = OhmDesktopShield(
            desktop: .init(
                windows: { [page] }, windowAt: { _ in page }, typingTargets: { [page.pid] }, keyWindow: { page.id },
                bounds: { bounds }, isRefused: { _, _ in false }, showsOhmWindow: { _ in access.allowed }))
        shield.start(
            covering: .init(hiddenApps: [page.pid], exceptions: [page.id], bounds: bounds),
            update: {
                updates += 1
                XCTAssertTrue(shield.discardsPictures)
                await gate.wait()
                return .init(hiddenApps: [page.pid], exceptions: access.allowed ? [page.id] : [], bounds: bounds)
            }, retryPicture: {})
        defer { shield.stop() }
        guard let taken = shield.admit() else { return XCTFail("An ordinary window shows.") }
        XCTAssertTrue(shield.send(admittedAt: taken) { true })

        access.allowed = false
        XCTAssertNil(shield.admit())
        var left = false
        func sendTaken() -> Bool {
            shield.send(admittedAt: taken) {
                left = true
                return true
            }
        }
        XCTAssertFalse(sendTaken())

        let isUpdating = await waitUntil(timeout: .seconds(2)) { updates == 1 }
        XCTAssertTrue(isUpdating)
        // It is ordinary again before the filter changed, and what was taken meanwhile may still show it.
        access.allowed = true
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(shield.admit())
        await gate.open()
        let goesOn = await waitUntil(timeout: .seconds(2)) { shield.admit() != nil }
        XCTAssertTrue(goesOn)
        XCTAssertFalse(sendTaken())
        XCTAssertFalse(left)
    }

    /// While a filter changes to show a window, that window turning private waits for the change, whichever filter it is
    /// that shows by then.
    func testAWindowThatTurnsPrivateWhileTheFilterChangesStaysOut() async {
        let access = TestAccessFlag()
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
        let page = OhmMacComputerWindow(
            id: 5, pid: getpid(), layer: 0, bounds: bounds, title: nil, isOnScreen: true)
        let (shows, hides) = (AsyncSignal(), AsyncSignal())
        var discards: [Bool] = []
        let shield = OhmDesktopShield(
            desktop: .init(
                windows: { [page] }, windowAt: { _ in page }, typingTargets: { [page.pid] }, keyWindow: { page.id },
                bounds: { bounds }, isRefused: { _, _ in false }, showsOhmWindow: { _ in access.allowed }))
        shield.start(
            covering: .init(hiddenApps: [page.pid], bounds: bounds),
            update: {
                discards.append(shield.discardsPictures)
                let exceptions: Set<CGWindowID> = access.allowed ? [page.id] : []
                await (discards.count == 1 ? shows : hides).wait()
                return .init(hiddenApps: [page.pid], exceptions: exceptions, bounds: bounds)
            }, retryPicture: {})
        defer { shield.stop() }
        let isUpdating = await waitUntil(timeout: .seconds(2)) { discards.count == 1 }
        XCTAssertTrue(isUpdating)
        XCTAssertNotNil(shield.admit())
        access.allowed = false
        let escapes = await waitUntil(timeout: .milliseconds(500)) { shield.admit() != nil }
        XCTAssertFalse(escapes)
        await shows.open()
        let hidesIt = await waitUntil(timeout: .seconds(2)) { discards == [false, true] }
        XCTAssertTrue(hidesIt)
        XCTAssertNil(shield.admit())
        await hides.open()
        let goesOn = await waitUntil(timeout: .seconds(2)) { shield.admit() != nil }
        XCTAssertTrue(goesOn)
        XCTAssertTrue(shield.applied.hides(page))
    }

    /// Allowing control once is good for the share it was for and one after it dropped, if anyone watched it at all.
    func testControlAllowedOnceIsKeptForOneReconnectAtMost() {
        func peer(_ key: String) -> PeerContext {
            PeerContext(
                peerID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, peerName: "Phone",
                peerKind: .iPhone, publicKeyFingerprint: key, effectiveScope: .approve)
        }
        let start = ContinuousClock.now
        let phone = peer("key")
        var allowance = OhmReconnectAllowance()
        XCTAssertNil(allowance.take(for: phone, now: start))
        // Someone said yes, and nothing was ever shown.
        allowance.shareDropped(with: .consented, hasStreamed: false, of: phone, now: start)
        XCTAssertFalse(allowance.covers(phone, now: start))

        allowance.shareDropped(with: .consented, hasStreamed: true, of: phone, now: start)
        XCTAssertFalse(allowance.covers(peer("other"), now: start))
        XCTAssertTrue(allowance.covers(phone, now: start + .seconds(59)))
        // Looking at it once it ran out forgets it, so an earlier clock doesn't bring it back.
        XCTAssertFalse(allowance.covers(phone, now: start + .seconds(60)))
        XCTAssertFalse(allowance.covers(phone, now: start))

        allowance.shareDropped(with: .consented, hasStreamed: true, of: phone, now: start)
        let control = allowance.take(for: phone, now: start + .seconds(30))
        XCTAssertEqual(control, .kept)
        XCTAssertNil(allowance.take(for: phone, now: start + .seconds(30)))
        // The share it was used for leaves none, however long it ran.
        for hasStreamed in [false, true] {
            allowance.shareDropped(with: .kept, hasStreamed: hasStreamed, of: phone, now: start + .seconds(31))
            XCTAssertFalse(allowance.covers(phone, now: start + .seconds(31)))
        }

        allowance.shareDropped(with: .consented, hasStreamed: true, of: phone, now: start)
        allowance.discard(for: UUID())
        XCTAssertTrue(allowance.covers(phone, now: start))
        allowance.discard()
        XCTAssertFalse(allowance.covers(phone, now: start))
    }

    /// Resizing starts a new generation and no new count, so a late acknowledgment never fits a frame sent since.
    func testFramesAreCountedOnAcrossAResize() throws {
        let state = OhmTakeoverCapture.FastMediaState()
        var frames: [(generation: UInt32, sequence: UInt32)] = []
        for generation in 1...3 {
            state.setGeneration(generation)
            for _ in 0..<2 {
                let meta = try XCTUnwrap(state.nextMeta())
                frames.append((meta.0, meta.1))
            }
        }
        XCTAssertEqual(frames.map(\.generation), [1, 1, 2, 2, 3, 3])
        XCTAssertEqual(frames.map(\.sequence), [1, 2, 3, 4, 5, 6])
    }

    /// A display's filter can be replaced before its stream starts and while it does. What runs in the end always has
    /// the newest.
    func testADisplayStartsWithTheFilterItWasLastGiven() async throws {
        let filters = (0..<4).map { _ in SCContentFilter() }
        let opened = AsyncSignal()
        var started: [SCContentFilter] = []
        let capture = OhmTakeoverCapture(
            source: .desktop(filters[0]), maxWidth: 640,
            startCapture: { _, filter in
                started.append(filter)
                await opened.wait()
            })
        defer { capture.stop() }
        // The media session is still opening.
        try await capture.replaceFilter(filters[1], discardingPictures: false)
        capture.startFast(targetFPS: 60, hasCapacity: { false }, onFrame: { _ in false })
        let starts = await waitUntil(timeout: .seconds(2)) { started.count == 1 }
        XCTAssertTrue(starts)
        // The stream is still starting, so it can't be relied on to take a change.
        try await capture.replaceFilter(filters[2], discardingPictures: false)
        let startsOver = await waitUntil(timeout: .seconds(2)) { started.count == 2 }
        XCTAssertTrue(startsOver)
        await opened.open()
        try await Task.sleep(for: .milliseconds(100))
        try await capture.replaceFilter(filters[3], discardingPictures: true)
        let startsFresh = await waitUntil(timeout: .seconds(2)) { started.count == 3 }
        XCTAssertTrue(startsFresh)
        XCTAssertTrue(zip(started, filters.dropFirst()).allSatisfy { $0 === $1 })
    }

    func testDesktopReleasesOnlyHeldInputsWhereTheyWereLastAllowed() async throws {
        var posted: [CGEvent] = []
        let input = OhmTakeoverInput(
            desktop: .init(isTrusted: { true }, isSecureInputActive: { false }, post: { posted.append($0) }))
        let target = OhmTakeoverInput.Target.display(CGMainDisplayID())
        input.desktopGate = { _ in nil }
        for event in [
            TakeoverInputEvent(kind: .keyDown, keyCode: 4),
            .init(kind: .pointerDown, u: 0.2, v: 0.5),
            .init(kind: .pointerMove, u: 0.4, v: 0.6),
        ] {
            let rejection = await input.apply([event], to: target)
            XCTAssertNil(rejection)
        }
        let point = input.lastPointerPoint
        // Dragging over what is private and letting go there drops nothing on it.
        input.desktopGate = { _ in .protectedTarget }
        let moved = await input.apply([.init(kind: .pointerMove, u: 0.8, v: 0.8)], to: target)
        XCTAssertEqual(moved, .protectedTarget)
        XCTAssertEqual(posted.count, 3)
        let dropped = await input.apply([.init(kind: .pointerUp, u: 0.9, v: 0.9)], to: target)
        XCTAssertEqual(dropped, .protectedTarget)
        input.releaseHeldInputs(on: target)

        XCTAssertEqual(posted.map(\.type), [.keyDown, .leftMouseDown, .leftMouseDragged, .leftMouseUp, .keyUp])
        let mouseUp = try XCTUnwrap(posted.first { $0.type == .leftMouseUp })
        XCTAssertEqual(mouseUp.location, point)
        XCTAssertEqual(posted.last?.getIntegerValueField(.keyboardEventKeycode), 4)
    }

    /// A click takes one update, a system shortcut reaches the session with its modifier, and what isn't acted on says
    /// why.
    func testDesktopTakesAPressWithItsReleaseAndSaysWhyItRefuses() async {
        var posted: [CGEvent] = []
        var isTrusted = true
        var isSecure = false
        let input = OhmTakeoverInput(
            desktop: .init(
                isTrusted: { isTrusted }, isSecureInputActive: { isSecure }, post: { posted.append($0) }))
        let target = OhmTakeoverInput.Target.display(CGMainDisplayID())
        let click = [
            TakeoverInputEvent(kind: .pointerDown, u: 0.5, v: 0.5), .init(kind: .pointerUp, u: 0.5, v: 0.5),
        ]
        let ungated = await input.apply(click, to: target)
        XCTAssertEqual(ungated, .protectedTarget)
        input.desktopGate = { _ in nil }
        let clicked = await input.apply(click, to: target)
        XCTAssertNil(clicked)
        XCTAssertEqual(posted.map(\.type), [.leftMouseDown, .leftMouseUp])

        posted = []
        // What follows a press may land in whatever it brought to the front, so it waits for the next update.
        let blind = await input.apply(click + [.init(kind: .text, text: "private")], to: target)
        XCTAssertEqual(blind, .invalidTarget)
        XCTAssertTrue(posted.isEmpty)

        let switched = await input.apply(
            [
                .init(kind: .keyDown, keyCode: 48, modifiers: .command),
                .init(kind: .keyUp, keyCode: 48, modifiers: .command),
            ], to: target)
        XCTAssertNil(switched)
        XCTAssertEqual(posted.map { $0.getIntegerValueField(.keyboardEventKeycode) }, [55, 48, 48, 55])
        XCTAssertTrue(posted[1].flags.contains(.maskCommand))
        XCTAssertFalse(posted[3].flags.contains(.maskCommand))

        isSecure = true
        let secret = await input.apply([.init(kind: .text, text: "a")], to: target)
        XCTAssertEqual(secret, .secureInput)
        isSecure = false
        input.noteLocalInput()
        let busy = await input.apply(click, to: target)
        XCTAssertEqual(busy, .localActivity)
        isTrusted = false
        let untrusted = await input.apply(click, to: target)
        XCTAssertEqual(untrusted, .accessibilityMissing)
        XCTAssertEqual(posted.count, 4)
    }

    func testViewerInputRequiresAnUninterruptedCurrentPicture() {
        let gate = AskViewerInputGate()
        for facts in 0..<64 {
            let admitted = gate.allowsInput(
                live: facts & 1 != 0, connected: facts & 2 != 0, controlling: facts & 4 != 0,
                relinquishing: facts & 8 != 0, reconnecting: facts & 16 != 0, currentPicture: facts & 32 != 0)
            XCTAssertEqual(admitted, facts == 39)
        }
    }

    func testFractionalScrollStaysWithItsTargetAndGesture() {
        var queue = AskTakeoverController.InputQueue()
        func scroll(_ u: Double, modifiers: TakeoverModifiers = []) {
            queue.append(.init(kind: .scroll, u: u, v: 0.5, deltaX: 0.5, deltaY: -0.5, modifiers: modifiers))
        }
        scroll(0.2)
        XCTAssertNil(queue.takeBatch(desktop: true))
        scroll(0.3)
        scroll(0.3, modifiers: .shift)
        XCTAssertNil(queue.takeBatch(desktop: true))
        scroll(0.3, modifiers: .shift)
        scroll(0.4, modifiers: .shift)
        scroll(0.4, modifiers: .shift)
        let batch = queue.takeBatch(desktop: true)
        XCTAssertEqual(batch?.compactMap(\.u), [0.3, 0.4])
        XCTAssertEqual(batch?.compactMap(\.deltaX), [1, 1])
        XCTAssertEqual(batch?.compactMap(\.deltaY), [-1, -1])
        scroll(0.4)
        queue.append(.init(kind: .keyDown, keyCode: 4))
        scroll(0.4)
        XCTAssertEqual(queue.takeBatch(desktop: true)?.map(\.kind), [.keyDown])
        XCTAssertNil(queue.takeBatch(desktop: true))
    }

    func testInputCoalescingPreservesOrderAndConcealedClipboardIsBlocked() {
        var queue = AskTakeoverController.InputQueue()
        for step in 1...10 {
            queue.append(.init(kind: .pointerMove, u: Double(step) / 10, v: 0.5))
        }
        XCTAssertFalse(queue.hasDiscretePending)
        queue.append(.init(kind: .pointerDown, u: 1.0, v: 0.5, button: 0, clickCount: 1))
        XCTAssertTrue(queue.hasDiscretePending)
        queue.append(.init(kind: .pointerMove, u: 0.8, v: 0.6, button: 0))
        queue.append(.init(kind: .pointerMove, u: 0.7, v: 0.7, button: 0))
        queue.append(.init(kind: .pointerUp, u: 0.7, v: 0.7, button: 0, clickCount: 1))

        queue.append(.init(kind: .pointerDown, u: 0.7, v: 0.7, button: 0, clickCount: 2))
        queue.append(.init(kind: .pointerUp, u: 0.7, v: 0.7, button: 0, clickCount: 2))

        // A press goes with its release in one round trip, and the next press in another.
        XCTAssertEqual(
            queue.takeBatch(desktop: true)?.map(\.kind), [.pointerMove, .pointerDown, .pointerMove, .pointerUp])
        XCTAssertEqual(queue.takeBatch(desktop: true)?.map(\.kind), [.pointerDown, .pointerUp])
        XCTAssertNil(queue.takeBatch(desktop: true))

        // Jittery trackpad momentum scrolls merge smoothly without dropping fractional deltas.
        queue.append(.init(kind: .scroll, u: 0.5, v: 0.5, deltaX: 0.4, deltaY: -0.6))
        queue.append(.init(kind: .scroll, u: 0.502, v: 0.501, deltaX: 0.6, deltaY: -1.4))
        let scrolled = queue.takeBatch(desktop: false)
        XCTAssertEqual(scrolled?.count, 1)
        XCTAssertEqual(scrolled?.first?.deltaX, 1)
        XCTAssertEqual(scrolled?.first?.deltaY, -2)

        for concealed in [
            "org.nspasteboard.ConcealedType",
            "org.nspasteboard.TransientType",
            "org.nspasteboard.AutoGeneratedType",
            "com.agilebits.onepassword",
            "com.apple.uikit.pasteboard.sensitive",
        ] {
            XCTAssertTrue(AskTakeoverController.Clipboard.isConcealed(types: ["public.utf8-plain-text", concealed]))
        }
        XCTAssertFalse(AskTakeoverController.Clipboard.isConcealed(types: ["public.utf8-plain-text"]))

        let locked = AskLiveProblem(.locked, mac: "Studio")
        XCTAssertTrue(locked.detail?.contains("lock screen") == true)
    }

    func testDisplayRefreshNeverUsesMainOrPositionToResolveTwins() throws {
        func displays(_ count: Int) -> [AskScreenSource] {
            AskScreenSource.all(
                in: .init(
                    catalogID: UUID(),
                    displays: (0..<count).map {
                        .init(
                            id: UUID(), name: "Studio", isBuiltIn: false, isMain: $0 == 0,
                            pixelWidth: 2560, pixelHeight: 1440)
                    }, windows: [], tabs: []))
        }
        let twins = displays(2)
        let original = try XCTUnwrap(twins.first)
        XCTAssertNil(original.uniqueMatch(in: displays(2)))
        XCTAssertNil(original.uniqueMatch(in: displays(1)))
        XCTAssertNil(displays(1).first?.uniqueMatch(in: twins))
    }

    func testSourceRefreshRequiresAUniqueMatch() throws {
        func windows(_ count: Int) -> [AskScreenSource] {
            AskScreenSource.all(
                in: .init(
                    catalogID: UUID(), displays: [],
                    windows: (0..<count).map { _ in .init(id: UUID(), title: "Document", appName: "Editor") }, tabs: [])
            )
        }
        let original = try XCTUnwrap(windows(1).first)
        let fresh = windows(1)
        XCTAssertEqual(original.uniqueMatch(in: fresh), fresh.first)
        XCTAssertNil(original.uniqueMatch(in: windows(2)))
        XCTAssertNil(original.uniqueMatch(in: []))
    }

    func testPairedDevicesExcludesLocalIdentityAndLiveProblemsClassifyRetryability() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = OhmLocalArchive<[LinkedDevice]>(url: dir.appending(path: "devices.json"))
        let bridge = OhmDeviceLinkBridge(archive: archive)
        let local = await bridge.identity()
        let otherID = UUID()
        let selfDevice = LinkedDevice(
            id: local.deviceID, name: "Self Mac", kind: .macDesktop,
            publicKeyFingerprint: local.fingerprint, publicKeyData: Data("self".utf8),
            grantedScope: .approve, routes: [])
        let remoteDevice = LinkedDevice(
            id: otherID, name: "Other Mac", kind: .macDesktop,
            publicKeyFingerprint: "other-fingerprint", publicKeyData: Data("other".utf8),
            grantedScope: .approve, routes: [])
        bridge.remember(selfDevice)
        bridge.remember(remoteDevice)
        XCTAssertEqual(bridge.pairedDevices.map(\.id), [otherID])

        let doneProblem = AskLiveProblem(
            .userDone,
            session: .screen(AskScreenRequest(hostDeviceID: otherID, hostName: "Other Mac", windowID: nil)))
        XCTAssertFalse(doneProblem.isRetryable)
        let recordingProblem = AskLiveProblem(.screenRecordingRequired, mac: "Other Mac")
        XCTAssertFalse(recordingProblem.isRetryable)
        XCTAssertEqual(recordingProblem.waitCondition, .screenRecording)
        XCTAssertTrue(recordingProblem.detail?.contains("Other Mac") == true)
        XCTAssertTrue(recordingProblem.detail?.contains("reopen Ohm") == true)
        XCTAssertTrue(recordingProblem.detail?.contains("automatically") == true)

        let accessibilityProblem = AskLiveProblem(.accessibilityRequired, mac: "Other Mac")
        XCTAssertFalse(accessibilityProblem.isRetryable)
        XCTAssertEqual(accessibilityProblem.waitCondition, .accessibility)
        XCTAssertTrue(accessibilityProblem.canWatchOnly)
    }

    private func serverFinishedOrTimeout(_ transport: GatedDirectTransport) async {
        await transport.waitForServerHandshake()
    }

    func testScreenControlPersistsAcrossRestartAndClearsOnRevokeUnlinkOrKeyChange() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-devicelink-control-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let archive = OhmLocalArchive<[LinkedDevice]>(url: dir.appendingPathComponent("paired.json"))
        let bridge = OhmDeviceLinkBridge(archive: archive)
        let id = UUID()
        let firstKey = "key-initial"
        bridge.remember(
            LinkedDevice(
                id: id, name: "MacBook", kind: .macBook,
                publicKeyFingerprint: firstKey, grantedScope: .approve))

        var controlEvents: [(UUID, Bool)] = []
        var shareEvents: [(UUID, Bool)] = []
        bridge.screenControlChanged = { controlEvents.append(($0, $1)) }
        bridge.screenSharingChanged = { shareEvents.append(($0, $1)) }

        // Control cannot be enabled before Screen Sharing is enabled.
        XCTAssertTrue(bridge.setAllowsScreenControl(true, for: id))
        XCTAssertFalse(bridge.device(fingerprint: firstKey)?.allowsScreenControl ?? true)

        // Enabling view permission never gives control.
        XCTAssertTrue(bridge.setAllowsScreenSharing(true, for: id))
        XCTAssertTrue(bridge.device(fingerprint: firstKey)?.allowsScreenSharing == true)
        XCTAssertFalse(bridge.device(fingerprint: firstKey)?.allowsScreenControl ?? true)

        // Enabling control persists across a fresh bridge reading the same archive (restart).
        XCTAssertTrue(bridge.setAllowsScreenControl(true, for: id))
        let restarted = OhmDeviceLinkBridge(archive: archive)
        XCTAssertTrue(restarted.device(fingerprint: firstKey)?.allowsScreenControl == true)

        // Revoking control clears it immediately and notifies observers.
        controlEvents.removeAll()
        XCTAssertTrue(bridge.setAllowsScreenControl(false, for: id))
        XCTAssertFalse(bridge.device(fingerprint: firstKey)?.allowsScreenControl ?? true)
        XCTAssertEqual(controlEvents.last?.0, id)
        XCTAssertEqual(controlEvents.last?.1, false)

        // Revoking Screen Sharing clears both view and control.
        XCTAssertTrue(bridge.setAllowsScreenControl(true, for: id))
        shareEvents.removeAll()
        controlEvents.removeAll()
        XCTAssertTrue(bridge.setAllowsScreenSharing(false, for: id))
        XCTAssertFalse(bridge.device(fingerprint: firstKey)?.allowsScreenSharing ?? true)
        XCTAssertFalse(bridge.device(fingerprint: firstKey)?.allowsScreenControl ?? true)
        XCTAssertEqual(shareEvents.last?.1, false)
        XCTAssertEqual(controlEvents.last?.1, false)

        // Downgrading access to Tabs Only clears both and notifies observers.
        XCTAssertTrue(bridge.setAllowsScreenSharing(true, for: id))
        XCTAssertTrue(bridge.setAllowsScreenControl(true, for: id))
        shareEvents.removeAll()
        controlEvents.removeAll()
        XCTAssertTrue(bridge.setAccess(.tabsOnly, for: id))
        XCTAssertFalse(bridge.device(fingerprint: firstKey)?.allowsScreenSharing ?? true)
        XCTAssertFalse(bridge.device(fingerprint: firstKey)?.allowsScreenControl ?? true)
        XCTAssertEqual(shareEvents.last?.1, false)
        XCTAssertEqual(controlEvents.last?.1, false)

        // Re-pairing with a changed key clears both view and control.
        XCTAssertTrue(bridge.setAccess(.askAndTabs, for: id))
        XCTAssertTrue(bridge.setAllowsScreenSharing(true, for: id))
        XCTAssertTrue(bridge.setAllowsScreenControl(true, for: id))
        let changedKey = "key-rotated"
        bridge.remember(
            LinkedDevice(
                id: id, name: "MacBook", kind: .macBook,
                publicKeyFingerprint: changedKey, grantedScope: .approve))
        XCTAssertNil(bridge.device(fingerprint: firstKey))
        XCTAssertFalse(bridge.device(fingerprint: changedKey)?.allowsScreenSharing ?? true)
        XCTAssertFalse(bridge.device(fingerprint: changedKey)?.allowsScreenControl ?? true)

        // Unlinking removes the device permanently.
        XCTAssertTrue(bridge.setAllowsScreenSharing(true, for: id))
        XCTAssertTrue(bridge.setAllowsScreenControl(true, for: id))
        XCTAssertTrue(bridge.detach(id).persisted)
        XCTAssertNil(OhmDeviceLinkBridge(archive: archive).device(fingerprint: changedKey))
    }

    func testRemoteDeviceSurfaceRoutesToDevicePanelWhileTabAndAppKeepFullOverlay() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "ohm-device-route-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let hostID = UUID()
        let sessionID = UUID()
        let bridge = OhmDeviceLinkBridge(archive: .init(url: dir.appending(path: "paired.json")))
        let ask = AskSessionStore(
            local: nil, remote: OhmRemoteAskBackend(bridge: bridge),
            deviceLink: DeviceLinkSessionStore(bridge: bridge, hosting: nil),
            archive: OhmLocalArchive<[BrowserAskThread]>(url: dir.appending(path: "threads.json")))
        let thread = BrowserAskThread(id: UUID(), title: "Run app", hostDeviceID: hostID, remoteSessionID: sessionID)

        let device = AskRemoteSurface(
            RemoteAgentSurface(
                id: UUID(), kind: .device, title: "iPhone 17", siteHost: "26.0", bundleID: "ios", isWorking: true))
        let tab = AskRemoteSurface(
            RemoteAgentSurface(
                id: UUID(), kind: .tab, title: "Docs", siteHost: "example.com", urlString: "https://example.com"))
        let app = AskRemoteSurface(
            RemoteAgentSurface(
                id: UUID(), kind: .app, title: "Terminal", siteHost: "Terminal", bundleID: "com.apple.Terminal"))

        ask.openRemoteTakeover(for: device, in: thread)
        let deviceSession = try XCTUnwrap(ask.liveSession)
        XCTAssertTrue(deviceSession.opensInDevicePanel)
        XCTAssertEqual(deviceSession.remoteDevice?.id, device.id)
        XCTAssertEqual(deviceSession.remoteDevice?.title, "iPhone 17")

        for reason in [TakeoverEndReason.permissionRevoked, .timedOut, .targetClosed] {
            let problem = AskLiveProblem(reason, session: deviceSession)
            XCTAssertFalse(problem.title.localizedCaseInsensitiveContains("Screen Sharing"))
            XCTAssertFalse(problem.title.localizedCaseInsensitiveContains("Live Page"))
        }

        ask.openRemoteTakeover(for: tab, in: thread)
        XCTAssertEqual(ask.liveSession?.opensInDevicePanel, false)
        XCTAssertNil(ask.liveSession?.remoteDevice)

        ask.openRemoteTakeover(for: app, in: thread)
        XCTAssertEqual(ask.liveSession?.opensInDevicePanel, false)
        XCTAssertNil(ask.liveSession?.remoteDevice)
    }

    func testClosingRemoteDeviceSessionCallsStopOnce() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "ohm-device-stop-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let host = DeviceIdentity(name: "Mac mini", kind: .macDesktop, isIsolated: true)
        let stopCounter = StopCounter()
        let opened = AsyncSignal()
        let mac = ScriptedDeviceMac(host: host, stopCounter: stopCounter, opened: opened)
        let bridge = OhmDeviceLinkBridge(archive: .init(url: dir.appending(path: "paired.json")), lanTransport: mac)
        bridge.remember(
            LinkedDevice(
                id: host.deviceID, name: host.name, kind: host.kind, publicKeyFingerprint: host.fingerprint,
                publicKeyData: host.publicKeyData, grantedScope: .approve))
        let ask = AskSessionStore(
            local: nil, remote: OhmRemoteAskBackend(bridge: bridge),
            deviceLink: DeviceLinkSessionStore(bridge: bridge, hosting: nil),
            archive: OhmLocalArchive<[BrowserAskThread]>(url: dir.appending(path: "threads.json")))
        let thread = BrowserAskThread(
            id: UUID(), title: "Run app", hostDeviceID: host.deviceID, remoteSessionID: UUID())
        let device = AskRemoteSurface(
            RemoteAgentSurface(
                id: UUID(), kind: .device, title: "iPhone 17", siteHost: "26.0", bundleID: "ios", isWorking: true))
        let frame = try makeMockPhoneJPEG(width: 402, height: 874, title: "Ohm Demo", subtitle: "iOS 26.0")
        await mac.setFrame(frame, width: 402, height: 874)

        ask.openRemoteTakeover(for: device, in: thread)
        let session = try XCTUnwrap(ask.liveSession)
        XCTAssertTrue(session.opensInDevicePanel)

        ask.takeover.start(session)
        let didOpen = await waitUntil(timeout: .seconds(5)) { await opened.isOpened }
        XCTAssertTrue(didOpen, "Expected remote device takeover open RPC to reach host")
        let didGoLive = await waitUntil(timeout: .seconds(5)) {
            ask.takeover.phase == .live && ask.takeover.hasPicture
        }
        XCTAssertTrue(didGoLive, "Expected takeover controller to receive first frame and go live")

        ask.dismiss(session)
        ask.dismiss(session)
        _ = await ask.takeover.stop(session.id)
        let didStop = await waitUntil(timeout: .seconds(5)) { await stopCounter.count > 0 }
        XCTAssertTrue(didStop, "Expected remote takeover stop RPC on close")
        try await Task.sleep(for: .milliseconds(50))

        let count = await stopCounter.count
        XCTAssertEqual(count, 1)
    }

    #if arch(arm64)
        func testTakeoverEncoderEncodesRetinaFrameAt120FPS() async throws {
            let width = 3024
            let height = 1964
            var pixelBuffer: CVPixelBuffer?
            let attrs: [CFString: Any] = [
                kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]
            ]
            let status = CVPixelBufferCreate(
                kCFAllocatorDefault, width, height,
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attrs as CFDictionary, &pixelBuffer)
            XCTAssertEqual(status, kCVReturnSuccess)
            let buffer = try XCTUnwrap(pixelBuffer)

            let encoder = OhmTakeoverEncoder()
            defer { encoder.invalidate() }
            let encoded = await encoder.encode(.init(buffer: buffer), fps: 120, forceKeyFrame: true)
            let frame = try XCTUnwrap(
                encoded, "Expected hardware VideoToolbox encoder to produce a 3024x1964 keyframe at 120 fps")
            XCTAssertTrue(frame.isKeyFrame)
            XCTAssertEqual(frame.width, width)
            XCTAssertEqual(frame.height, height)
            XCTAssertFalse(frame.parameterSets.isEmpty)
            XCTAssertFalse(frame.payload.isEmpty)
        }
    #endif

    /// Stopping a Live Page that another took the place of leaves the other's video alone.
    func testALateStopLeavesTheNextLivePageItsVideo() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "ohm-late-stop-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let host = DeviceIdentity(name: "Mac mini", kind: .macDesktop, isIsolated: true)
        let mac = ScriptedDeviceMac(host: host, stopCounter: StopCounter(), opened: AsyncSignal())
        let bridge = OhmDeviceLinkBridge(archive: .init(url: dir.appending(path: "paired.json")), lanTransport: mac)
        bridge.remember(
            LinkedDevice(
                id: host.deviceID, name: host.name, kind: host.kind, publicKeyFingerprint: host.fingerprint,
                publicKeyData: host.publicKeyData, grantedScope: .approve))
        let jpeg = try makeMockPhoneJPEG(width: 402, height: 874, title: "Ohm", subtitle: "iOS")
        let request = TakeoverOpenRequest(target: .chat(chatID: UUID()), viewportWidth: 400, viewportHeight: 800)
        func open(_ frames: FrameCounter) async throws -> (TakeoverOpenResponse, AsyncStream<TakeoverStreamEvent>) {
            await mac.setFrame(jpeg, width: 402, height: 874)
            return try await bridge.openTakeover(
                request, on: host.deviceID,
                onMediaFrame: { _ in
                    frames.count.withLock { $0 += 1 }
                    return true
                })
        }
        let (oldFrames, newFrames) = (FrameCounter(), FrameCounter())
        let (old, oldEvents) = try await open(oldFrames)
        let (new, newEvents) = try await open(newFrames)
        XCTAssertNotEqual(old.takeoverID, new.takeoverID)
        let shows = await waitUntil(timeout: .seconds(5)) { newFrames.count.withLock { $0 } == 1 }
        XCTAssertTrue(shows)
        try await bridge.stopTakeover(.init(takeoverID: old.takeoverID), on: host.deviceID)
        await mac.sendAgain()
        let goesOn = await waitUntil(timeout: .seconds(5)) { newFrames.count.withLock { $0 } == 2 }
        XCTAssertTrue(goesOn)
        try await bridge.stopTakeover(.init(takeoverID: new.takeoverID), on: host.deviceID)
        withExtendedLifetime((oldEvents, newEvents)) {}
    }

    func testScreenShareDisconnectBeforeFirstPictureStopsInsteadOfRetryingForever() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "ohm-screen-retry-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let host = DeviceIdentity(name: "Studio Mac", kind: .macDesktop, isIsolated: true)
        let mac = ScriptedScreenShareMac(host: host, remoteHost: "127.0.0.1", emitImmediateDisconnect: true)
        let bridge = OhmDeviceLinkBridge(archive: .init(url: dir.appending(path: "paired.json")), lanTransport: mac)
        bridge.remember(
            LinkedDevice(
                id: host.deviceID, name: host.name, kind: host.kind, publicKeyFingerprint: host.fingerprint,
                publicKeyData: host.publicKeyData, grantedScope: .approve))

        let controller = AskTakeoverController(bridge: bridge)
        let session = AskLiveSession.screen(
            AskScreenRequest(hostDeviceID: host.deviceID, hostName: host.name, windowID: nil))
        controller.start(session)

        let stopped = await waitUntil(timeout: .seconds(5)) {
            if case .stopped = controller.phase { return true }
            return false
        }
        XCTAssertTrue(stopped, "Expected controller to stop with AskLiveProblem after disconnect before first picture")
        guard case .stopped(let problem) = controller.phase else {
            return XCTFail("Expected .stopped phase, got \(controller.phase)")
        }
        XCTAssertEqual(problem.title, String(localized: "Lost connection to \(host.name)"))
        XCTAssertFalse(controller.hasPicture)
        XCTAssertFalse(controller.isReconnecting)

        // Wait past the first quiet reconnect delay (300ms) to confirm no retry loop fires.
        try await Task.sleep(for: .milliseconds(500))
        let openCalls = await mac.openCount
        XCTAssertEqual(openCalls, 1)
    }

    /// Watching turns into controlling on the stream that is up. A picture that comes back the same as before ends the
    /// interruption it came after.
    func testControlAndRecoveryKeepTheStreamThatIsUp() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "ohm-screen-mode-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let picture = await OhmTakeoverEncoder().encodeImage(
            try XCTUnwrap(context.makeImage()), forceKeyFrame: true)
        let host = DeviceIdentity(name: "Studio Mac", kind: .macDesktop, isIsolated: true)
        let mac = ScriptedScreenShareMac(
            host: host, remoteHost: "127.0.0.1", emitImmediateDisconnect: false, picture: try XCTUnwrap(picture))
        let bridge = OhmDeviceLinkBridge(archive: .init(url: dir.appending(path: "paired.json")), lanTransport: mac)
        bridge.remember(
            LinkedDevice(
                id: host.deviceID, name: host.name, kind: host.kind, publicKeyFingerprint: host.fingerprint,
                publicKeyData: host.publicKeyData, grantedScope: .approve))
        let controller = AskTakeoverController(bridge: bridge)
        let session = AskLiveSession.screen(
            AskScreenRequest(hostDeviceID: host.deviceID, hostName: host.name, windowID: nil))
        controller.start(session)
        let isWatching = await waitUntil(timeout: .seconds(5)) { controller.phase == .live && controller.hasPicture }
        XCTAssertTrue(isWatching)
        XCTAssertFalse(controller.isControlling || controller.acceptsInput)

        var wasInterrupted = false
        controller.setControlling(true)
        let controls = await waitUntil(timeout: .seconds(5)) {
            if controller.phase != .live || !controller.hasPicture { wasInterrupted = true }
            return controller.acceptsInput
        }
        XCTAssertTrue(controls)
        XCTAssertFalse(wasInterrupted)

        await mac.interrupt()
        controller.refreshSources()
        let isInterrupted = await waitUntil(timeout: .seconds(5)) { controller.isReconnecting }
        XCTAssertTrue(isInterrupted)
        XCTAssertFalse(controller.acceptsInput)
        await mac.resume()
        let recovers = await waitUntil(timeout: .seconds(1)) { controller.acceptsInput }
        XCTAssertTrue(recovers)
        let (opens, modes) = await (mac.openCount, mac.modes)
        XCTAssertEqual(opens, 1)
        XCTAssertEqual(modes, [.control])
        await controller.stop(session.id)
    }

    /// Control given once ends with its share, so a Mac hears that one ended before it is asked for the next.
    func testReopeningAScreenWaitsUntilTheClosedOneEndedThere() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "ohm-screen-reopen-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let picture = await OhmTakeoverEncoder().encodeImage(try XCTUnwrap(context.makeImage()), forceKeyFrame: true)
        let host = DeviceIdentity(name: "Studio Mac", kind: .macDesktop, isIsolated: true)
        let mac = ScriptedScreenShareMac(
            host: host, remoteHost: "127.0.0.1", emitImmediateDisconnect: false, picture: try XCTUnwrap(picture))
        let bridge = OhmDeviceLinkBridge(archive: .init(url: dir.appending(path: "paired.json")), lanTransport: mac)
        bridge.remember(
            LinkedDevice(
                id: host.deviceID, name: host.name, kind: host.kind, publicKeyFingerprint: host.fingerprint,
                publicKeyData: host.publicKeyData, grantedScope: .approve))
        let controller = AskTakeoverController(bridge: bridge)
        func open() -> AskLiveSession {
            let session = AskLiveSession.screen(
                AskScreenRequest(hostDeviceID: host.deviceID, hostName: host.name, windowID: nil))
            controller.start(session)
            return session
        }
        let first = open()
        let isWatching = await waitUntil(timeout: .seconds(5)) { controller.phase == .live && controller.hasPicture }
        XCTAssertTrue(isWatching)

        await mac.holdStops(true)
        controller.dismissScreen(first.id)
        XCTAssertEqual(controller.phase, .idle, "Closing never waits for the other Mac.")
        // One closed before it was asked for doesn't let the next past the first.
        controller.dismissScreen(open().id)
        let last = open()
        let isStopping = await waitUntil(timeout: .seconds(5)) { await mac.shareCalls.contains("stop") }
        XCTAssertTrue(isStopping)
        try await Task.sleep(for: .milliseconds(300))
        let held = await mac.shareCalls
        XCTAssertEqual(held, ["request", "stop"])

        await mac.holdStops(false)
        let isWatchingAgain = await waitUntil(timeout: .seconds(5)) { controller.phase == .live }
        XCTAssertTrue(isWatchingAgain)
        let calls = await mac.shareCalls
        XCTAssertEqual(calls, ["request", "stop", "request"])
        await controller.stop(last.id)
    }

    /// A Mac that doesn't say it fills a form by role gets one secret, for the field with the focus, and no role.
    func testSecretsNameTheirRoleOnlyToAMacThatFillsByRole() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "ohm-fill-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let picture = await OhmTakeoverEncoder().encodeImage(try XCTUnwrap(context.makeImage()), forceKeyFrame: true)
        let host = DeviceIdentity(name: "Studio Mac", kind: .macDesktop, isIsolated: true)
        let mac = ScriptedScreenShareMac(
            host: host, remoteHost: "127.0.0.1", emitImmediateDisconnect: false, picture: try XCTUnwrap(picture))
        let bridge = OhmDeviceLinkBridge(archive: .init(url: dir.appending(path: "paired.json")), lanTransport: mac)
        bridge.remember(
            LinkedDevice(
                id: host.deviceID, name: host.name, kind: host.kind, publicKeyFingerprint: host.fingerprint,
                publicKeyData: host.publicKeyData, grantedScope: .approve))
        let controller = AskTakeoverController(bridge: bridge)
        let session = AskLiveSession.screen(
            AskScreenRequest(hostDeviceID: host.deviceID, hostName: host.name, windowID: nil))
        controller.start(session)
        let isWatching = await waitUntil(timeout: .seconds(5)) { controller.phase == .live && controller.hasPicture }
        XCTAssertTrue(isWatching)
        controller.setControlling(true)
        let controls = await waitUntil(timeout: .seconds(5)) { controller.acceptsInput }
        XCTAssertTrue(controls)

        let origin = "https://example.com"
        func sent(
            to kind: TakeoverFieldKind, supports: Bool?, _ fill: () -> Bool
        ) async -> [TakeoverInputEvent] {
            await mac.focus(kind, at: origin, supportsCredentialFill: supports)
            controller.refresh()
            let isFocused = await waitUntil(timeout: .seconds(5)) {
                controller.field.kind == kind && controller.field.fillsByRole == (supports == true)
                    && controller.siteOrigin == origin
            }
            XCTAssertTrue(isFocused && fill())
            _ = await waitUntil(timeout: .seconds(5)) { await !mac.secrets.isEmpty }
            // Another secret would follow at once.
            try? await Task.sleep(for: .milliseconds(100))
            return await mac.secrets
        }
        let login = { controller.sendLogin(username: "ada", password: "pw", for: origin) }
        func event(_ text: String, _ role: TakeoverSecretRole?) -> TakeoverInputEvent {
            .init(kind: .text, text: text, secretOrigin: origin, secretRole: role)
        }
        let olderUsername = await sent(to: .username, supports: nil, login)
        XCTAssertEqual(olderUsername, [event("ada", nil)])
        let olderPassword = await sent(to: .currentPassword, supports: nil, login)
        XCTAssertEqual(olderPassword, [event("pw", nil)])
        let olderCode = await sent(to: .oneTimeCode, supports: false) { controller.sendCode("123456", for: origin) }
        XCTAssertEqual(olderCode, [event("123456", nil)])
        let both = await sent(to: .currentPassword, supports: true, login)
        XCTAssertEqual(both, [event("ada", .username), event("pw", .password)])
        await controller.stop(session.id)
    }

    func testRemoteAskBackendDeltaSyncAndRevisionMismatchFallback() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "ohm-delta-sync-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let host = DeviceIdentity(name: "Delta Mac", kind: .macDesktop, isIsolated: true)
        let sessionID = UUID()
        let mac = DeltaScriptedMac(host: host, sessionID: sessionID)
        let bridge = OhmDeviceLinkBridge(archive: .init(url: dir.appending(path: "paired.json")), lanTransport: mac)
        bridge.remember(
            LinkedDevice(
                id: host.deviceID, name: host.name, kind: host.kind, publicKeyFingerprint: host.fingerprint,
                publicKeyData: host.publicKeyData, grantedScope: .approve))
        let remote = OhmRemoteAskBackend(bridge: bridge)

        _ = try await remote.chats(on: host.deviceID)

        // Initial fetch caches the baseline snapshot.
        let first = try await remote.turns(of: sessionID, on: host.deviceID)
        XCTAssertEqual(first.count, 2)
        XCTAssertEqual(first.last?.reply, "Reply 1")

        // Unchanged check hits the revision shortcut and still decodes full turns.
        let unchanged = try await remote.turns(of: sessionID, on: host.deviceID)
        XCTAssertEqual(unchanged.count, 2)
        let lastReq = await mac.lastRequest
        XCTAssertNotNil(lastReq?.sinceRevision)

        // Single-turn update merges incrementally with removed IDs.
        await mac.updateLastTurn(reply: "Reply 1 updated")
        let incremental = try await remote.turns(of: sessionID, on: host.deviceID)
        XCTAssertEqual(incremental.count, 2)
        XCTAssertEqual(incremental.last?.reply, "Reply 1 updated")
        let receipts = await remote.memoryReceipts(sessionID: sessionID, hostDeviceID: host.deviceID)
        XCTAssertEqual(receipts?.count, 2)

        // A corrupt/mismatched incremental revision triggers a transparent full refetch.
        await mac.corruptNextIncrementalRevision()
        let recovered = try await remote.turns(of: sessionID, on: host.deviceID)
        XCTAssertEqual(recovered.count, 2)
        XCTAssertEqual(recovered.last?.reply, "Reply 1 updated")
        let fullFallbackCount = await mac.fullFetchCount
        XCTAssertGreaterThanOrEqual(fullFallbackCount, 2)

        // A Mac that digests messages another way is asked for all of the chat, whatever was kept before.
        await mac.advertise(deltaSyncVersion: 1)
        _ = try await remote.chats(on: host.deviceID)
        let full = try await remote.turns(of: sessionID, on: host.deviceID)
        XCTAssertEqual(full.count, 2)
        let plainRequest = await mac.lastRequest
        XCTAssertNil(plainRequest?.sinceRevision)
        XCTAssertNil(plainRequest?.knownMessageDigests)

        await bridge.closeAll()
    }

    private func waitUntil(timeout: Duration, _ predicate: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await predicate() { return true }
            try? await Task.sleep(for: .milliseconds(15))
        }
        return await predicate()
    }

    private func makeMockPhoneJPEG(
        width: Int, height: Int, title: String, subtitle: String, accent: NSColor = .systemBlue
    ) throws -> Data {
        let rep = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: width * 4, bitsPerPixel: 32))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        defer { NSGraphicsContext.restoreGraphicsState() }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        NSColor(calibratedWhite: 0.96, alpha: 1).setFill()
        bounds.fill()
        // Status bar time & Dynamic Island
        NSColor.black.setFill()
        NSBezierPath(
            roundedRect: CGRect(x: width / 2 - 58, y: height - 46, width: 116, height: 32), xRadius: 16, yRadius: 16
        ).fill()
        let timeAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .semibold),
            .foregroundColor: NSColor.black,
        ]
        ("9:41" as NSString).draw(at: CGPoint(x: 32, y: height - 40), withAttributes: timeAttrs)
        // Header card
        accent.withAlphaComponent(0.14).setFill()
        NSBezierPath(
            roundedRect: CGRect(x: 24, y: height - 220, width: width - 48, height: 140), xRadius: 24, yRadius: 24
        ).fill()
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 28, weight: .bold),
            .foregroundColor: NSColor.black,
        ]
        (title as NSString).draw(at: CGPoint(x: 48, y: height - 148), withAttributes: titleAttrs)
        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 15, weight: .medium),
            .foregroundColor: NSColor(calibratedWhite: 0.35, alpha: 1),
        ]
        (subtitle as NSString).draw(at: CGPoint(x: 48, y: height - 180), withAttributes: subAttrs)
        // List cards
        for i in 0..<4 {
            let y = height - 340 - i * 116
            NSColor.white.setFill()
            NSBezierPath(roundedRect: CGRect(x: 24, y: y, width: width - 48, height: 92), xRadius: 20, yRadius: 20)
                .fill()
            accent.setFill()
            NSBezierPath(ovalIn: CGRect(x: 44, y: y + 26, width: 40, height: 40)).fill()
            NSColor(calibratedWhite: 0.25, alpha: 1).setFill()
            NSBezierPath(
                roundedRect: CGRect(x: 100, y: y + 50, width: 160 + (i % 2) * 50, height: 14), xRadius: 7, yRadius: 7
            ).fill()
            NSColor(calibratedWhite: 0.72, alpha: 1).setFill()
            NSBezierPath(
                roundedRect: CGRect(x: 100, y: y + 26, width: 120 + ((i + 1) % 3) * 30, height: 11), xRadius: 5.5,
                yRadius: 5.5
            ).fill()
        }
        // Home indicator
        NSColor(calibratedWhite: 0.15, alpha: 0.85).setFill()
        NSBezierPath(roundedRect: CGRect(x: width / 2 - 68, y: 12, width: 136, height: 5), xRadius: 2.5, yRadius: 2.5)
            .fill()
        context.flushGraphics()
        return try XCTUnwrap(rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85]))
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

    // MARK: - DelegatedRepoHost Regression Tests

    func testDelegatedRepoHostRefusesSubfolderOnlyGrant() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "ohm-delegation-subfolder-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
        let repo = root.appending(path: "repo", directoryHint: .isDirectory)
        let sub = repo.appending(path: "sub", directoryHint: .isDirectory)
        let worktrees = root.appending(path: "worktrees", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try runGit(["init", "-q"], in: repo.path)
        try runGit(["config", "user.email", "test@example.com"], in: repo.path)
        try runGit(["config", "user.name", "Test"], in: repo.path)
        try Data("hello".utf8).write(to: sub.appending(path: "file.txt"))
        try runGit(["add", "."], in: repo.path)
        try runGit(["commit", "-q", "-m", "init"], in: repo.path)
        let head = try await DelegatedGitTransfer.headCommit(in: repo.path)
        let canonicalSub = AgentWorktreeManager.canonicalPath(sub.path)

        let host = DelegatedRepoHost()
        let peer = PeerContext(
            peerID: UUID(), peerName: "Peer A", peerKind: .macDesktop,
            publicKeyFingerprint: "fp-peer-a", effectiveScope: .approve)
        let auth = DelegatedRepoHost.AuthorizationCheck(
            isPeerActive: { _ in true },
            isWorkspaceAllowed: { $0 == canonicalSub },
            isTaskWorktreeAllowed: { _, _, _ in false },
            approveTemporaryWorktree: { (AgentWorktreeManager.canonicalPath($0), true) },
            revokeTemporaryApproval: { _ in })

        let reply = await host.prepareRepo(
            DelegatedRepoSyncRequest(
                taskID: UUID(), identity: .init(), baseCommit: head,
                workspacePath: canonicalSub, createWorktree: true),
            from: peer, candidateRepos: [canonicalSub], worktreesRoot: worktrees, auth: auth)
        XCTAssertEqual(reply.status, .refused)
        XCTAssertFalse(FileManager.default.fileExists(atPath: worktrees.path))

        // Direct DelegatedGitTransfer inspection on subfolder must also refuse.
        do {
            _ = try await DelegatedGitTransfer.headCommit(in: canonicalSub)
            XCTFail("Expected subfolder headCommit to throw")
        } catch let failure as DelegatedGitTransfer.Failure {
            guard case .repositoryOutsideWorkspace = failure else {
                return XCTFail("Unexpected failure: \(failure)")
            }
        }
    }

    func testDelegatedRepoHostSkipsCrossRepoTransferForUnrelatedExplicitWorkspace() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "ohm-delegation-unrelated-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
        let repoA = root.appending(path: "repoA", directoryHint: .isDirectory)
        let repoB = root.appending(path: "repoB", directoryHint: .isDirectory)
        let worktrees = root.appending(path: "worktrees", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        for (repo, remote, content) in [
            (repoA, "https://example.com/me/a.git", "alpha"),
            (repoB, "https://example.com/me/b.git", "beta"),
        ] {
            try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
            try runGit(["init", "-q"], in: repo.path)
            try runGit(["config", "user.email", "test@example.com"], in: repo.path)
            try runGit(["config", "user.name", "Test"], in: repo.path)
            try runGit(["remote", "add", "origin", remote], in: repo.path)
            try Data(content.utf8).write(to: repo.appending(path: "file.txt"))
            try runGit(["add", "."], in: repo.path)
            try runGit(["commit", "-q", "-m", content], in: repo.path)
        }
        let identityA = await WorkspaceFolderFacts.identity(of: repoA.path)
        let commitA = try await DelegatedGitTransfer.headCommit(in: repoA.path)
        let canonicalB = AgentWorktreeManager.canonicalPath(repoB.path)

        let host = DelegatedRepoHost()
        let peer = PeerContext(
            peerID: UUID(), peerName: "Peer A", peerKind: .macDesktop,
            publicKeyFingerprint: "fp-peer-a", effectiveScope: .approve)
        let auth = DelegatedRepoHost.AuthorizationCheck(
            isPeerActive: { _ in true },
            isWorkspaceAllowed: { $0 == canonicalB },
            isTaskWorktreeAllowed: { _, _, _ in false },
            approveTemporaryWorktree: { (AgentWorktreeManager.canonicalPath($0), true) },
            revokeTemporaryApproval: { _ in })

        let reply = await host.prepareRepo(
            DelegatedRepoSyncRequest(
                taskID: UUID(),
                identity: .init(
                    repositoryFingerprint: identityA.repositoryFingerprint,
                    rootCommitSHA: identityA.rootCommitSHA),
                baseCommit: commitA,
                workspacePath: canonicalB,
                createWorktree: true),
            from: peer, candidateRepos: [canonicalB], worktreesRoot: worktrees, auth: auth)
        XCTAssertEqual(reply.status, .noMatch)
        XCTAssertNil(reply.transferID)
        XCTAssertFalse(FileManager.default.fileExists(atPath: worktrees.path))
    }

    func testDelegatedRepoHostCleansUpRevokedPreparedWorktreeAndBindsExportToPeer() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "ohm-delegation-revoke-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
        let repo = root.appending(path: "repo", directoryHint: .isDirectory)
        let worktrees = root.appending(path: "worktrees", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try runGit(["init", "-q"], in: repo.path)
        try runGit(["config", "user.email", "test@example.com"], in: repo.path)
        try runGit(["config", "user.name", "Test"], in: repo.path)
        try Data("one".utf8).write(to: repo.appending(path: "file.txt"))
        try runGit(["add", "."], in: repo.path)
        try runGit(["commit", "-q", "-m", "one"], in: repo.path)
        let base = try await DelegatedGitTransfer.headCommit(in: repo.path)
        let canonicalRepo = AgentWorktreeManager.canonicalPath(repo.path)
        var revokedPaths: [String] = []

        let host = DelegatedRepoHost()
        let peerA = PeerContext(
            peerID: UUID(), peerName: "Peer A", peerKind: .macDesktop,
            publicKeyFingerprint: "fp-a", effectiveScope: .approve)
        let peerB = PeerContext(
            peerID: UUID(), peerName: "Peer B", peerKind: .macDesktop,
            publicKeyFingerprint: "fp-b", effectiveScope: .approve)
        let auth = DelegatedRepoHost.AuthorizationCheck(
            isPeerActive: { _ in true },
            isWorkspaceAllowed: { $0 == canonicalRepo },
            isTaskWorktreeAllowed: { taskID, canonicalWT, peer in
                guard let owned = host.ownedWorktree(for: taskID) else { return false }
                return owned.peer.isSameDevice(as: peer) && owned.path == canonicalWT
            },
            approveTemporaryWorktree: { (AgentWorktreeManager.canonicalPath($0), true) },
            revokeTemporaryApproval: { revokedPaths.append($0) })

        let taskID = UUID()
        let prepared = await host.prepareRepo(
            DelegatedRepoSyncRequest(
                taskID: taskID, identity: .init(), baseCommit: base,
                workspacePath: canonicalRepo, createWorktree: true),
            from: peerA, candidateRepos: [canonicalRepo], worktreesRoot: worktrees, auth: auth)
        XCTAssertEqual(prepared.status, .ready)
        let wtPath = try XCTUnwrap(prepared.workspacePath)

        // Wrong peer fingerprint cannot export peerA's worktree.
        let wrongPeerExport = await host.exportResult(
            DelegatedResultExportRequest(taskID: taskID, baseCommit: base, workspacePath: wtPath),
            from: peerB, auth: auth)
        XCTAssertEqual(wrongPeerExport.status, .refused)

        // Revoking peerA cleans up the unconsumed preparation and revokes temporary approval.
        host.handlePeerRevoked(peerID: peerA.peerID)
        XCTAssertNil(host.consumePreparedWorktree(for: taskID, peer: peerA))
        XCTAssertEqual(revokedPaths, [wtPath])
    }

    /// A Mac that reconnects has its new session before the old one is told of as ended.
    func testDelegatedRepoHostKeepsTheTransfersOfAReconnectedMac() async throws {
        let (root, repo, _) = try await makeDelegationRepo()
        defer { try? FileManager.default.removeItem(at: root) }
        let host = DelegatedRepoHost()
        let auth = DelegatedRepoHost.AuthorizationCheck(
            isPeerActive: { _ in true },
            isWorkspaceAllowed: { $0 == repo },
            isTaskWorktreeAllowed: { _, _, _ in false },
            approveTemporaryWorktree: { _ in nil },
            revokeTemporaryApproval: { _ in })
        func beginUpload(over peer: PeerContext) async throws -> UUID {
            let reply = await host.prepareRepo(
                DelegatedRepoSyncRequest(
                    taskID: UUID(), identity: .init(), baseCommit: String(repeating: "a", count: 40),
                    workspacePath: repo),
                from: peer, candidateRepos: [], worktreesRoot: root, auth: auth)
            XCTAssertEqual(reply.status, .needsBundle)
            return try XCTUnwrap(reply.transferID)
        }
        func sendChunk(_ transferID: UUID, over peer: PeerContext) -> DelegatedBundleChunkAck? {
            host.receiveUploadChunk(
                .init(transferID: transferID, offset: 0, data: Data([1]), isLast: false), from: peer)
        }

        let earlier = delegationPeer()
        let current = delegationPeer(id: earlier.peerID)
        let abandoned = try await beginUpload(over: earlier)
        let underway = try await beginUpload(over: current)
        host.handleSessionEnded(earlier.sessionID)
        XCTAssertNil(sendChunk(abandoned, over: earlier))
        XCTAssertNil(sendChunk(underway, over: earlier), "A transfer stays with the session it began in.")
        XCTAssertNotNil(sendChunk(underway, over: current))
        host.cancelAll()
    }

    /// A retry of a task may finish while the first attempt still waits to hear that it may go on.
    func testDelegatedRepoHostKeepsTheNewestWorktreeOfATask() async throws {
        for reconnects in [true, false] {
            let (root, repo, base) = try await makeDelegationRepo()
            defer { try? FileManager.default.removeItem(at: root) }
            let host = DelegatedRepoHost()
            let (waits, release) = (AsyncSignal(), AsyncSignal())
            let earlier = delegationPeer()
            let current = reconnects ? delegationPeer(id: earlier.peerID) : earlier
            var approved: [String] = []
            var isHeld = false
            let auth = DelegatedRepoHost.AuthorizationCheck(
                isPeerActive: { _ in
                    // The first attempt's last question, asked once its worktree is there.
                    guard approved.count == 1, !isHeld else { return true }
                    isHeld = true
                    await waits.open()
                    await release.wait()
                    return true
                },
                isWorkspaceAllowed: { $0 == repo },
                isTaskWorktreeAllowed: { _, _, _ in true },
                approveTemporaryWorktree: { path in
                    approved.append(path)
                    return (AgentWorktreeManager.canonicalPath(path), true)
                },
                revokeTemporaryApproval: { _ in })
            let request = DelegatedRepoSyncRequest(
                taskID: UUID(), identity: .init(), baseCommit: base, workspacePath: repo)
            func prepare(from peer: PeerContext) async -> DelegatedRepoSyncResponse {
                await host.prepareRepo(
                    request, from: peer, candidateRepos: [], worktreesRoot: root.appending(path: "worktrees"),
                    auth: auth)
            }

            let stale = Task { await prepare(from: earlier) }
            await waits.wait()
            if reconnects { host.handleSessionEnded(earlier.sessionID) }
            let retried = await prepare(from: current)
            XCTAssertEqual(retried.status, .ready)
            XCTAssertTrue(host.latestPreparations.isEmpty, "The first attempt is refused without the retry's entry.")
            await release.open()
            let refused = await stale.value
            XCTAssertEqual(refused.status, .refused)
            XCTAssertTrue(host.latestPreparations.isEmpty)

            let newest = try XCTUnwrap(retried.workspacePath)
            XCTAssertEqual(host.ownedWorktree(for: request.taskID)?.path, newest)
            XCTAssertTrue(FileManager.default.fileExists(atPath: newest))
            XCTAssertFalse(FileManager.default.fileExists(atPath: approved[0]))
            XCTAssertEqual(host.consumePreparedWorktree(for: request.taskID, peer: current)?.path, newest)
        }
    }

    /// The chat of a first attempt may fail to start after a retry has a worktree of its own.
    func testDelegatedRepoHostRollbackLeavesTheRetrysWorktree() async throws {
        let (root, repo, base) = try await makeDelegationRepo()
        defer { try? FileManager.default.removeItem(at: root) }
        let host = DelegatedRepoHost()
        let earlier = delegationPeer()
        let current = delegationPeer(id: earlier.peerID)
        var revoked: [String] = []
        let auth = DelegatedRepoHost.AuthorizationCheck(
            isPeerActive: { _ in true },
            isWorkspaceAllowed: { $0 == repo },
            isTaskWorktreeAllowed: { _, _, _ in true },
            approveTemporaryWorktree: { (AgentWorktreeManager.canonicalPath($0), true) },
            revokeTemporaryApproval: { revoked.append($0) })
        let request = DelegatedRepoSyncRequest(
            taskID: UUID(), identity: .init(), baseCommit: base, workspacePath: repo)
        func prepare(from peer: PeerContext) async throws -> String {
            let reply = await host.prepareRepo(
                request, from: peer, candidateRepos: [], worktreesRoot: root.appending(path: "worktrees"), auth: auth)
            return try XCTUnwrap(reply.workspacePath, reply.message ?? "")
        }

        _ = try await prepare(from: earlier)
        let consumed = try XCTUnwrap(host.consumePreparedWorktree(for: request.taskID, peer: earlier))
        let newest = try await prepare(from: current)
        await host.rollbackPreparedWorktree(consumed)

        XCTAssertEqual(revoked, [consumed.path])
        XCTAssertFalse(FileManager.default.fileExists(atPath: consumed.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: newest))
        XCTAssertEqual(host.ownedWorktree(for: request.taskID)?.path, newest)
        XCTAssertEqual(host.consumePreparedWorktree(for: request.taskID, peer: current)?.path, newest)
    }

    func testDelegatedRepoHostCountsWorktreesBeingMadeTowardADevicesLimit() async throws {
        let (root, repo, base) = try await makeDelegationRepo()
        defer { try? FileManager.default.removeItem(at: root) }
        let host = DelegatedRepoHost()
        let peer = delegationPeer()
        let limit = DelegatedRepoHost.maxPreparedWorktreesPerPeer
        let release = AsyncSignal()
        var made: [XCTestExpectation] = (0..<limit).map { expectation(description: "worktree \($0)") }
        let auth = DelegatedRepoHost.AuthorizationCheck(
            isPeerActive: { _ in true },
            isWorkspaceAllowed: { $0 == repo },
            isTaskWorktreeAllowed: { _, _, _ in true },
            approveTemporaryWorktree: { path in
                if !made.isEmpty {
                    made.removeFirst().fulfill()
                    await release.wait()
                }
                return (AgentWorktreeManager.canonicalPath(path), true)
            },
            revokeTemporaryApproval: { _ in })
        func prepare(from peer: PeerContext) async -> DelegatedRepoSyncResponse.Status {
            await host.prepareRepo(
                DelegatedRepoSyncRequest(taskID: UUID(), identity: .init(), baseCommit: base, workspacePath: repo),
                from: peer, candidateRepos: [], worktreesRoot: root.appending(path: "worktrees"), auth: auth
            ).status
        }

        var underway: [Task<DelegatedRepoSyncResponse.Status, Never>] = []
        for expected in made {
            underway.append(Task { await prepare(from: peer) })
            await fulfillment(of: [expected], timeout: 20)
        }
        let beyond = await prepare(from: peer)
        XCTAssertEqual(beyond, .refused)
        XCTAssertEqual(host.latestPreparations.count, limit)
        let other = await prepare(from: delegationPeer())
        XCTAssertEqual(other, .ready, "Each device has a limit of its own.")
        await release.open()
        for task in underway {
            let status = await task.value
            XCTAssertEqual(status, .ready)
        }

        // What is no longer being made or kept makes room again.
        host.handlePeerRevoked(peerID: peer.peerID)
        let again = await prepare(from: peer)
        XCTAssertEqual(again, .ready)
        let canceled = Task { await prepare(from: peer) }
        while host.latestPreparations.isEmpty { await Task.yield() }
        host.cancelAll()
        let last = await canceled.value
        XCTAssertEqual(last, .refused)
        XCTAssertTrue(host.latestPreparations.isEmpty)
    }

    /// Devices compare digests of a turn's record, so its bytes can't depend on the order a dictionary happens to have.
    func testATurnsRecordIsTheSameHoweverItsDictionariesAreOrdered() throws {
        let state = try JSONDecoder().decode(
            OrbitAskVisualState.self, from: Data(#"{"text":"1","fields":[true],"open":[],"shown":[],"sorted":[]}"#.utf8)
        )
        let keys = (0..<40).map { "visual-\($0)" }
        func turn(_ keys: [String], capacity: Int, like original: BrowserAskTurn?) -> BrowserAskTurn {
            var turn = original ?? BrowserAskTurn(id: UUID(), prompt: "Plot it", reply: "Done", state: .done)
            var states = [String: OrbitAskVisualState](minimumCapacity: capacity)
            for key in keys { states[key] = state }
            turn.visualStates = states
            return turn
        }
        let first = turn(keys, capacity: 0, like: nil)
        let second = turn(keys.reversed(), capacity: 5_000, like: first)
        XCTAssertEqual(first, second)
        XCTAssertNotEqual(first.visualStates.map { Array($0.keys) }, second.visualStates.map { Array($0.keys) })
        let record = try XCTUnwrap(OhmMacDeviceLinkHost.record(of: first))
        XCTAssertEqual(record, OhmMacDeviceLinkHost.record(of: second))

        // The other device digests what it decoded, which must match what was sent.
        var message = RemoteChatMessage(id: first.id, role: "assistant", text: first.reply)
        message.record = record
        let received = try DeviceLinkCodec.decode(RemoteChatMessage.self, from: DeviceLinkCodec.encode(message))
        XCTAssertEqual(received.contentDigest, message.contentDigest)
    }

    func testDelegatedRepoHostEnforcesMaxActiveExportsCap() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "ohm-delegation-cap-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
        let repo = root.appending(path: "repo", directoryHint: .isDirectory)
        let worktrees = root.appending(path: "worktrees", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try runGit(["init", "-q"], in: repo.path)
        try runGit(["config", "user.email", "test@example.com"], in: repo.path)
        try runGit(["config", "user.name", "Test"], in: repo.path)
        try Data("base".utf8).write(to: repo.appending(path: "file.txt"))
        try runGit(["add", "."], in: repo.path)
        try runGit(["commit", "-q", "-m", "base"], in: repo.path)
        let base = try await DelegatedGitTransfer.headCommit(in: repo.path)
        let canonicalRepo = AgentWorktreeManager.canonicalPath(repo.path)

        let host = DelegatedRepoHost()
        let peer = PeerContext(
            peerID: UUID(), peerName: "Peer Cap", peerKind: .macDesktop,
            publicKeyFingerprint: "fp-cap", effectiveScope: .approve)
        let auth = DelegatedRepoHost.AuthorizationCheck(
            isPeerActive: { _ in true },
            isWorkspaceAllowed: { $0 == canonicalRepo },
            isTaskWorktreeAllowed: { taskID, canonicalWT, caller in
                guard let owned = host.ownedWorktree(for: taskID) else { return false }
                return owned.peer.isSameDevice(as: caller) && owned.path == canonicalWT
            },
            approveTemporaryWorktree: { (AgentWorktreeManager.canonicalPath($0), true) },
            revokeTemporaryApproval: { _ in })

        let taskID = UUID()
        let prepared = await host.prepareRepo(
            DelegatedRepoSyncRequest(
                taskID: taskID, identity: .init(), baseCommit: base,
                workspacePath: canonicalRepo, createWorktree: true),
            from: peer, candidateRepos: [canonicalRepo], worktreesRoot: worktrees, auth: auth)
        XCTAssertEqual(prepared.status, .ready)
        let wtPath = try XCTUnwrap(prepared.workspacePath)
        try Data("changed".utf8).write(to: URL(filePath: wtPath).appending(path: "file.txt"))
        try runGit(["add", "."], in: wtPath)
        try runGit(["commit", "-q", "-m", "changed"], in: wtPath)

        // Fire more exports than maxActiveExports concurrently.
        let total = DelegatedRepoHost.maxActiveExports + 4
        var tasks: [Task<Bool, Never>] = []
        for _ in 0..<total {
            tasks.append(
                Task { @MainActor in
                    let reply = await host.exportResult(
                        DelegatedResultExportRequest(taskID: taskID, baseCommit: base, workspacePath: wtPath),
                        from: peer, auth: auth)
                    return reply.status == .exported
                })
        }
        var exportedCount = 0
        for task in tasks where await task.value { exportedCount += 1 }
        XCTAssertEqual(exportedCount, DelegatedRepoHost.maxActiveExports)
        host.cancelAll()
    }

    private func delegationPeer(id: UUID = UUID()) -> PeerContext {
        PeerContext(
            peerID: id, peerName: "Mac", peerKind: .macDesktop, publicKeyFingerprint: "fp-\(id)",
            effectiveScope: .approve)
    }

    /// A repository of one commit, in a folder of its own.
    private func makeDelegationRepo() async throws -> (root: URL, repo: String, base: String) {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "ohm-delegation-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
        let repo = root.appending(path: "repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try runGit(["init", "-q"], in: repo.path)
        try runGit(
            [
                "-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "-q", "--allow-empty", "-m",
                "base",
            ],
            in: repo.path)
        return (
            root, AgentWorktreeManager.canonicalPath(repo.path),
            try await DelegatedGitTransfer.headCommit(in: repo.path)
        )
    }

    private func runGit(_ args: [String], in directory: String) throws {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/git")
        process.arguments = ["-C", directory] + args
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "git \(args.joined(separator: " ")) failed")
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
    var isOpened: Bool { opened }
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

/// A Mac with one chat, which loses answers, frames and links when told to.
private actor ScriptedMac: LinkTransport, AgentRelayHosting {
    nonisolated let supportedKinds: Set<LinkRouteKind> = [.bonjourLAN]
    nonisolated let sessionID = UUID()
    private let host: DeviceIdentity
    private var session: LinkSession?
    private var messages: [RemoteChatMessage] = []
    private var sequence = 0
    private var dropsAnswer = false
    private var refusal: String?
    private(set) var taken: [String] = []
    private(set) var received: [RemoteChatSendRequest] = []

    init(host: DeviceIdentity) { self.host = host }

    func dial(_: OhmCore.LinkRoute) async throws -> any LinkPipe {
        let (client, server) = await InMemoryLinkPipe.makePair()
        Task {
            let channel = try await SecureChannel.establish(over: server, localIdentity: host, isInitiator: false)
            let session = LinkSession(channel: channel, grantedScope: .approve)
            await session.register(
                AgentRelayCapability { [weak self] in self })
            await session.start()
            self.session = session
        }
        return client
    }

    func begin(earlier prompt: String, dropsAnswer: Bool) {
        self.dropsAnswer = dropsAnswer
        add(prompt, reply: "An older answer", turnID: UUID(), isStreaming: false)
    }

    func refuse(_ reason: String) { refusal = reason }

    func say(_ text: String, isLost: Bool = false) async {
        update { $0 + text }
        sequence += 1
        if !isLost { await emit(.textDelta(text)) }
    }

    func dropLink() async {
        await session?.close()
        session = nil
    }

    func finish(thenRuns prompt: String) {
        update(isStreaming: false) { $0 }
        sequence = 0
        add(prompt, reply: "Another turn", turnID: UUID(), isStreaming: true)
    }

    func listChatSessions() -> RemoteChatList {
        var list = RemoteChatList([], isComplete: true)
        list.handoffContextVersion = 1
        return list
    }

    func fetchChatSession(_: RemoteChatSessionRequest) -> RemoteChatSessionDetail? { detail() }

    func sendChatMessage(_ request: RemoteChatSendRequest, from _: PeerContext) async -> RemoteChatSessionDetail? {
        if let refusal {
            received.append(request)
            var summary = RemoteChatSessionSummary(
                id: request.sessionID ?? UUID(), title: "", spaceName: "", preview: "")
            summary.wasRefused = true
            return RemoteChatSessionDetail(
                session: summary,
                messages: [RemoteChatMessage(role: "assistant", text: "", errorMessage: refusal)])
        }
        guard let turnID = request.turnID, !taken.contains(turnID) else {
            Task { await say("One ") }
            return detail()
        }
        taken.append(turnID)
        received.append(request)
        add(request.prompt, reply: "", turnID: UUID(uuidString: turnID)!, isStreaming: true)
        if dropsAnswer { await dropLink() }
        return detail()
    }

    private func detail() -> RemoteChatSessionDetail {
        let isRunning = messages.last?.isStreaming == true
        var summary = RemoteChatSessionSummary(
            id: sessionID, title: "Chat", spaceName: "", preview: "", isRunning: isRunning)
        if isRunning, sequence > 0 { summary.streamSequence = sequence }
        return RemoteChatSessionDetail(session: summary, messages: messages)
    }

    private func add(_ prompt: String, reply: String, turnID: UUID, isStreaming: Bool) {
        messages.append(RemoteChatMessage(role: "user", text: prompt))
        messages.append(message(turnID, reply, isStreaming: isStreaming))
    }

    private func update(isStreaming: Bool = true, _ change: (String) -> String) {
        let last = messages.removeLast()
        messages.append(message(last.id, change(last.text), isStreaming: isStreaming))
    }

    private func message(_ id: UUID, _ text: String, isStreaming: Bool) -> RemoteChatMessage {
        var message = RemoteChatMessage(id: id, role: "assistant", text: text, isStreaming: isStreaming)
        message.record = Data("{}".utf8)
        return message
    }

    private func emit(_ event: RemoteAgentStreamEvent) async {
        guard let turnID = messages.last?.id.uuidString,
            let wire = try? event.toLinkEvent(sessionID: sessionID, turnID: turnID, sequence: sequence)
        else { return }
        try? await session?.emit(event: wire, requiredScope: .approve)
    }
}

@Observable
@MainActor
private final class TestAccessFlag {
    var allowed = true
}

private final class LoopbackLinkPipe: LinkPipe {
    let inner: InMemoryLinkPipe
    private let reportedRemoteHost: String?
    nonisolated var routeKind: LinkRouteKind { .bonjourLAN }
    nonisolated var maxFrameBytes: Int { inner.maxFrameBytes }
    nonisolated var remoteHost: String? { reportedRemoteHost }
    init(_ inner: InMemoryLinkPipe, remoteHost: String? = "127.0.0.1") {
        self.inner = inner
        self.reportedRemoteHost = remoteHost
    }
    func sendFrame(_ data: Data) async throws { try await inner.sendFrame(data) }
    func receiveFrame() async throws -> Data { try await inner.receiveFrame() }
    func close() async { await inner.close() }
}

private final class FrameCounter: Sendable { let count = Mutex(0) }

private actor StopCounter {
    private(set) var count = 0
    func increment() { count += 1 }
}

private final class StubTakeoverCapability: LinkCapability, @unchecked Sendable {
    let id = TakeoverWire.capabilityID
    private let onOpen: @Sendable (TakeoverOpenRequest) async throws -> TakeoverOpenResponse
    private let onUpdate: @Sendable (TakeoverUpdateRequest) async -> TakeoverUpdateResponse
    private let onStop: @Sendable (TakeoverStopRequest) async -> Bool

    init(
        onOpen: @escaping @Sendable (TakeoverOpenRequest) async throws -> TakeoverOpenResponse,
        onUpdate: @escaping @Sendable (TakeoverUpdateRequest) async -> TakeoverUpdateResponse,
        onStop: @escaping @Sendable (TakeoverStopRequest) async -> Bool
    ) {
        self.onOpen = onOpen
        self.onUpdate = onUpdate
        self.onStop = onStop
    }

    func minimumScope(for method: String) -> DeviceLinkScope { .approve }

    func serve(_ call: LinkCall, peer: PeerContext) async throws -> LinkReply {
        switch call.method {
        case "open":
            let request = try DeviceLinkCodec.decode(TakeoverOpenRequest.self, from: call)
            return try DeviceLinkCodec.reply(call, try await onOpen(request))
        case "update":
            let request = try DeviceLinkCodec.decode(TakeoverUpdateRequest.self, from: call)
            return try DeviceLinkCodec.reply(call, await onUpdate(request))
        case "stop":
            let request = try DeviceLinkCodec.decode(TakeoverStopRequest.self, from: call)
            return LinkReply(callID: call.callID, ok: await onStop(request))
        default:
            return .failure(callID: call.callID, message: "Unsupported method '\(call.method)'")
        }
    }
}

private actor ScriptedDeviceMac: LinkTransport {
    nonisolated let supportedKinds: Set<LinkRouteKind> = [.bonjourLAN]
    private let host: DeviceIdentity
    private let stopCounter: StopCounter
    private let opened: AsyncSignal
    private var takeoverID = UUID()
    private var frame: (data: Data, width: Int, height: Int)?
    private var sequence = 0
    private var session: LinkSession?
    private var media: MediaHostSession?
    private var picture: OhmTakeoverEncoder.EncodedFrame?

    init(host: DeviceIdentity, stopCounter: StopCounter, opened: AsyncSignal) {
        self.host = host
        self.stopCounter = stopCounter
        self.opened = opened
    }

    func setFrame(_ data: Data, width: Int, height: Int) {
        frame = (data, width, height)
        sequence = 0
        takeoverID = UUID()
    }

    private func currentOpenResponse() async -> TakeoverOpenResponse {
        let id = takeoverID
        let width = frame?.width ?? 402
        let height = frame?.height ?? 874
        await opened.open()
        var offer: MediaSessionOffer?
        if let frame, let image = AskTakeoverDecoder.decodeJPEG(frame.data),
            let encoded = await OhmTakeoverEncoder().encodeImage(image, forceKeyFrame: true)
        {
            sequence += 1
            picture = encoded
            media = await MediaHost.shared.open(encoded, sequence: UInt32(sequence))
            offer = media?.offer
        }
        return TakeoverOpenResponse(
            takeoverID: id, geometryGeneration: 1, contentWidth: width, contentHeight: height,
            siteHost: "iPhone 17", title: "iPhone 17", hostName: host.name,
            isWaitingApproval: false, targetKind: .device, media: offer)
    }

    func dial(_: OhmCore.LinkRoute) async throws -> any LinkPipe {
        let (client, server) = await InMemoryLinkPipe.makePair()
        let host = self.host
        let stopCounter = self.stopCounter
        let owner = self
        _ = Task {
            guard
                let channel = try? await SecureChannel.establish(over: server, localIdentity: host, isInitiator: false)
            else { return }
            let session = LinkSession(channel: channel, grantedScope: .approve)
            await session.register(
                StubTakeoverCapability(
                    onOpen: { [weak owner] _ in
                        guard let owner else { throw CancellationError() }
                        return await owner.currentOpenResponse()
                    },
                    onUpdate: { request in
                        TakeoverUpdateResponse(accepted: true, geometryGeneration: request.geometryGeneration)
                    },
                    onStop: { [weak owner] request in
                        await owner?.closeMedia(of: request.takeoverID)
                        await stopCounter.increment()
                        return true
                    }))
            await session.start()
            await owner.setSession(session)
        }
        return LoopbackLinkPipe(client)
    }

    private func setSession(_ session: LinkSession) { self.session = session }

    private func closeMedia(of id: UUID) { if id == takeoverID { media?.close() } }

    func sendAgain() {
        guard let picture else { return }
        sequence += 1
        media?.send(MediaFrame(picture, sequence: UInt32(sequence)))
    }
}

extension OhmTakeoverEncoder {
    fileprivate func encodeImage(_ image: CGImage, forceKeyFrame: Bool) async -> EncodedFrame? {
        guard let sample = await sample(of: image) else { return nil }
        return await encode(sample, forceKeyFrame: forceKeyFrame)
    }
}

extension MediaHost {
    /// Opens a session that sends `picture` once its viewer is there.
    fileprivate func open(_ picture: OhmTakeoverEncoder.EncodedFrame, sequence: UInt32) async -> MediaHostSession? {
        let connected = AsyncStream<Void>.makeStream()
        let session = await open(
            purpose: .screenShare, maxFPS: 60, codec: .h264,
            onConnected: {
                connected.continuation.yield()
                connected.continuation.finish()
            }, onFeedback: { _ in })
        Task {
            for await _ in connected.stream { session?.send(MediaFrame(picture, sequence: sequence)) }
        }
        return session
    }
}

extension MediaFrame {
    fileprivate init(_ picture: OhmTakeoverEncoder.EncodedFrame, sequence: UInt32) {
        self.init(
            codec: .h264, isKeyFrame: true, width: picture.width, height: picture.height, geometryGeneration: 1,
            sequence: sequence, captureHostTimeNs: picture.captureHostTimeNs, parameterSets: picture.parameterSets,
            payload: picture.payload)
    }
}

private final class StubScreenShareCapability: LinkCapability, @unchecked Sendable {
    let id = ScreenShareWire.capabilityID
    private let mac: ScriptedScreenShareMac
    private let catalogID = UUID()
    private let displayID = UUID()

    init(mac: ScriptedScreenShareMac) { self.mac = mac }

    func minimumScope(for method: String) -> DeviceLinkScope { .approve }

    func serve(_ call: LinkCall, peer: PeerContext) async throws -> LinkReply {
        switch call.method {
        case "status":
            return try DeviceLinkCodec.reply(
                call,
                ScreenShareStatusResponse(
                    availability: .available, canControl: true, controlAllowed: false,
                    hasAccessibility: true, hasScreenRecording: true))
        case "request":
            await mac.note(call.method)
            let request = try DeviceLinkCodec.decode(ScreenShareRequest.self, from: call)
            return try DeviceLinkCodec.reply(
                call,
                ScreenShareRequestResponse(
                    requestID: request.requestID, availability: .available, grantID: UUID(), mode: request.mode))
        case "sources":
            guard await mac.answersSources() else { return .failure(callID: call.callID, message: "Busy") }
            let display = ScreenShareDisplay(
                id: displayID, name: "Built-in Display", isBuiltIn: true, isMain: true,
                pixelWidth: 3024, pixelHeight: 1964)
            return try DeviceLinkCodec.reply(
                call,
                ScreenShareReply.success(
                    ScreenShareSourcesResponse(catalogID: catalogID, displays: [display], windows: [], tabs: [])))
        case "open":
            return try DeviceLinkCodec.reply(call, ScreenShareReply.success(await mac.handleOpen()))
        case "mode":
            let request = try DeviceLinkCodec.decode(ScreenShareModeRequest.self, from: call)
            return try DeviceLinkCodec.reply(call, ScreenShareReply.success(await mac.setMode(request.mode)))
        case "update":
            let request = try DeviceLinkCodec.decode(TakeoverUpdateRequest.self, from: call)
            if request.requestKeyFrame { await mac.sendPicture() }
            return try DeviceLinkCodec.reply(call, await mac.update(request))
        case "stop", "cancel":
            await mac.note(call.method)
            await mac.waitForStops()
            return LinkReply(callID: call.callID, ok: true)
        default:
            return .failure(callID: call.callID, message: "Unsupported method '\(call.method)'")
        }
    }
}

private actor ScriptedScreenShareMac: LinkTransport {
    nonisolated let supportedKinds: Set<LinkRouteKind> = [.bonjourLAN]
    private let host: DeviceIdentity
    private let remoteHost: String?
    private let emitImmediateDisconnect: Bool
    private let picture: OhmTakeoverEncoder.EncodedFrame?
    private(set) var openCount = 0
    private(set) var modes: [ScreenShareMode] = []
    /// The calls that begin and end a share, in the order they came.
    private(set) var shareCalls: [String] = []
    private var holdsStops = false
    private(set) var secrets: [TakeoverInputEvent] = []
    private var page = TakeoverUpdateResponse(accepted: true, geometryGeneration: 1)
    private var failsSources = false
    private var isInterrupted = false
    private var sequence: UInt32 = 1
    private var media: MediaHostSession?
    private var session: LinkSession?

    init(
        host: DeviceIdentity, remoteHost: String?, emitImmediateDisconnect: Bool,
        picture: OhmTakeoverEncoder.EncodedFrame? = nil
    ) {
        self.picture = picture
        self.host = host
        self.remoteHost = remoteHost
        self.emitImmediateDisconnect = emitImmediateDisconnect
    }

    func note(_ call: String) { shareCalls.append(call) }

    /// Leaves whoever ends a share without an answer until it lets go.
    func holdStops(_ holds: Bool) { holdsStops = holds }

    func waitForStops() async {
        while holdsStops { try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// Fails the next list of sources and sends no picture until it resumes, as on a connection that hiccups.
    func interrupt() { (failsSources, isInterrupted) = (true, true) }

    func resume() {
        isInterrupted = false
        sendPicture()
    }

    /// Has a text field of `kind` on a page take the focus, and forgets the secrets typed before.
    func focus(_ kind: TakeoverFieldKind, at origin: String, supportsCredentialFill: Bool?) {
        secrets = []
        page = TakeoverUpdateResponse(
            accepted: true, geometryGeneration: 1, textInputFocused: true, textInputKind: kind,
            textInputHasUsername: true, textInputHasPassword: true, siteOrigin: origin,
            supportsCredentialFill: supportsCredentialFill)
    }

    func update(_ request: TakeoverUpdateRequest) -> TakeoverUpdateResponse {
        secrets += request.events.filter { $0.secretOrigin != nil }
        return page
    }

    func answersSources() -> Bool {
        defer { failsSources = false }
        return !failsSources
    }

    func setMode(_ mode: ScreenShareMode) -> ScreenShareMode {
        modes.append(mode)
        return mode
    }

    func sendPicture() {
        guard let picture, !isInterrupted else { return }
        sequence += 1
        media?.send(MediaFrame(picture, sequence: sequence))
    }

    func handleOpen() async -> ScreenShareOpenResponse {
        openCount += 1
        let takeoverID = UUID()
        if let picture { media = await MediaHost.shared.open(picture, sequence: sequence) }
        let offer =
            media?.offer
            ?? MediaSessionOffer(
                version: MediaWire.version, port: 49_999,
                token: Data(repeating: 0x01, count: MediaWire.tokenBytes),
                certSHA256: Data(repeating: 0x02, count: 32), maxFPS: 120, codec: .h264)
        if emitImmediateDisconnect, let session {
            Task {
                try? await Task.sleep(for: .milliseconds(30))
                if let event = try? ScreenShareWire.encodeEnded(
                    TakeoverEndedEvent(takeoverID: takeoverID, reason: .disconnected))
                {
                    try? await session.emit(event: event, requiredScope: .approve)
                }
            }
        }
        return ScreenShareOpenResponse(
            takeoverID: takeoverID, geometryGeneration: 1, contentWidth: 3024, contentHeight: 1964,
            title: "Built-in Display", mode: .view, media: offer)
    }

    func dial(_: OhmCore.LinkRoute) async throws -> any LinkPipe {
        let (client, server) = await InMemoryLinkPipe.makePair()
        let host = self.host
        let owner = self
        _ = Task {
            guard
                let channel = try? await SecureChannel.establish(over: server, localIdentity: host, isInitiator: false)
            else { return }
            let session = LinkSession(channel: channel, grantedScope: .approve)
            await session.register(
                StubScreenShareCapability(mac: owner))
            await session.start()
            await owner.setSession(session)
        }
        return LoopbackLinkPipe(client, remoteHost: remoteHost)
    }

    private func setSession(_ session: LinkSession) { self.session = session }
}

private actor DeltaScriptedMac: LinkTransport, AgentRelayHosting {
    nonisolated let supportedKinds: Set<LinkRouteKind> = [.bonjourLAN]
    private let host: DeviceIdentity
    private let sessionID: UUID
    private var session: LinkSession?
    private var messages: [RemoteChatMessage]
    private(set) var lastRequest: RemoteChatSessionRequest?
    private(set) var fullFetchCount = 0
    private var corruptNextRevision = false
    private var deltaSyncVersion = RemoteChatList.currentDeltaSyncVersion

    init(host: DeviceIdentity, sessionID: UUID) {
        self.host = host
        self.sessionID = sessionID
        let base = Date(timeIntervalSinceReferenceDate: 700_000_000)
        messages = [
            RemoteChatMessage(id: UUID(), role: "user", text: "Prompt 0", timestamp: base),
            RemoteChatMessage(
                id: UUID(), role: "assistant", text: "Reply 0", timestamp: base.addingTimeInterval(1),
                memoryReceipts: [
                    RemoteChatMemoryReceipt(
                        id: "note-0", title: "Note 0", filePath: "note-0.md", scopeLabel: "Space",
                        matchReason: "Match", score: 0.9, excerpt: "Excerpt", tokenCost: 12)
                ]),
            RemoteChatMessage(id: UUID(), role: "user", text: "Prompt 1", timestamp: base.addingTimeInterval(10)),
            RemoteChatMessage(id: UUID(), role: "assistant", text: "Reply 1", timestamp: base.addingTimeInterval(11)),
        ]
    }

    func updateLastTurn(reply: String) {
        let last = messages[messages.count - 1]
        messages[messages.count - 1] = RemoteChatMessage(
            id: last.id, role: last.role, text: reply, timestamp: last.timestamp)
    }

    func advertise(deltaSyncVersion version: Int) { deltaSyncVersion = version }

    func corruptNextIncrementalRevision() { corruptNextRevision = true }

    func listChatSessions() -> RemoteChatList {
        let digests = messages.map { RemoteChatMessageDigest(id: $0.id, digest: $0.contentDigest) }
        var summary = RemoteChatSessionSummary(
            id: sessionID, title: "Delta chat", spaceName: "Work", preview: "Done",
            isRunning: false, messageCount: messages.count)
        summary.sessionRevision = RemoteChatSessionDetail.revision(of: digests)
        var list = RemoteChatList([summary], isComplete: true)
        list.deltaSyncVersion = deltaSyncVersion
        return list
    }

    func fetchChatSession(_ req: RemoteChatSessionRequest) -> RemoteChatSessionDetail? {
        lastRequest = req
        let digests = messages.map { RemoteChatMessageDigest(id: $0.id, digest: $0.contentDigest) }
        let rev = RemoteChatSessionDetail.revision(of: digests)
        var summary = RemoteChatSessionSummary(
            id: sessionID, title: "Delta chat", spaceName: "Work", preview: "Done",
            isRunning: false, messageCount: messages.count)
        summary.sessionRevision = rev
        if corruptNextRevision {
            corruptNextRevision = false
            summary.sessionRevision = rev &+ 1
            return RemoteChatSessionDetail(
                session: summary, messages: [messages[messages.count - 1]], isIncremental: true)
        }
        if req.sinceRevision == rev {
            return RemoteChatSessionDetail(session: summary, messages: [], unchanged: true)
        }
        if let known = req.knownMessageDigests, !known.isEmpty {
            let knownMap = Dictionary(known.map { ($0.id, $0.digest) }, uniquingKeysWith: { _, last in last })
            let changed = zip(messages, digests).compactMap { msg, dig in
                knownMap[dig.id] == dig.digest ? nil : msg
            }
            if changed.isEmpty {
                return RemoteChatSessionDetail(session: summary, messages: [], unchanged: true)
            }
            return RemoteChatSessionDetail(session: summary, messages: changed, isIncremental: true)
        }
        fullFetchCount += 1
        return RemoteChatSessionDetail(session: summary, messages: messages)
    }

    func dial(_: OhmCore.LinkRoute) async throws -> any LinkPipe {
        let (client, server) = await InMemoryLinkPipe.makePair()
        let host = self.host
        let owner = self
        _ = Task {
            guard
                let channel = try? await SecureChannel.establish(over: server, localIdentity: host, isInitiator: false)
            else { return }
            let session = LinkSession(channel: channel, grantedScope: .approve)
            await session.register(
                AgentRelayCapability { owner })
            await session.start()
            await owner.setSession(session)
        }
        return client
    }

    private func setSession(_ session: LinkSession) { self.session = session }
}
