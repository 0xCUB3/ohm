import Foundation
import OhmCore
import Testing

@testable import OhmDeviceLink
@testable import OhmDeviceLinkHost

/// Linking a nearby device by comparing a number on both screens.
struct LinkRequestTests {
    // MARK: - Types

    /// A Mac that hosts, what its screen asks, and what it keeps.
    private struct Mac {
        let listener = InMemoryListenerTransport()
        let kept = LockedBox<[String: LinkedDevice]>([:])
        let onScreen = LockedBox<DeviceLinkRequest?>(nil)
        let server: DeviceLinkHostServer

        init(asks: Bool = true) async {
            let (kept, onScreen) = (kept, onScreen)
            listener.acceptsDials = true
            let ask: @Sendable (UUID, DeviceLinkRequest?) async -> Void = { id, request in
                onScreen.mutate { if request != nil || $0?.id == id { $0 = request } }
            }
            server = DeviceLinkHostServer(
                identity: DeviceIdentity(name: "Mac mini", kind: .macDesktop), transport: listener,
                lookupPeer: { kept.value[$0] }, lookupTrustDial: { .ask },
                onPeerPaired: { device in kept.mutate { $0[device.publicKeyFingerprint] = device } },
                onLinkRequest: asks ? ask : nil)
            await server.startHosting()
        }

        func dial(_ device: DeviceIdentity, secret: Data? = nil) async throws -> SecureChannel {
            try await DeviceLinkRouteDialer.dial(
                routes: [LinkRoute(kind: .bonjourLAN, endpoint: "Mac mini", serviceName: "Mac mini")],
                localIdentity: device, expectedPeerFingerprint: nil, preSharedSecret: secret, asksToLink: secret == nil,
                lanTransport: listener, directTransport: listener
            ).channel
        }

        /// The question on the screen, once `isShown` holds of it.
        func question(where isShown: (DeviceLinkRequest?) -> Bool = { $0 != nil }) async throws -> DeviceLinkRequest? {
            for _ in 0..<500 where !isShown(onScreen.value) { try await Task.sleep(for: .milliseconds(10)) }
            #expect(isShown(onScreen.value))
            return onScreen.value
        }
    }

    // MARK: - Variables

    private let phone = DeviceIdentity(name: "Alexander’s iPhone", kind: .iPhone)

    // MARK: - Tests

    @Test("A device links once both screens confirmed one number, in either order", arguments: [true, false])
    func bothScreensConfirm(macFirst: Bool) async throws {
        let mac = await Mac()
        // An invite link waiting for another device doesn't get in the way.
        _ = await mac.server.startPairingCeremony(routes: [])
        let channel = try await mac.dial(phone)
        let number = try await channel.askToLink()
        let asked = try #require(try await mac.question())
        #expect(asked.number == number && asked.deviceName == phone.name && asked.scope == .approve)

        let linking = Task { try await channel.waitUntilLinked() }
        if macFirst {
            await mac.server.answerLinkRequest(asked.id, connects: true)
        } else {
            try await channel.confirmLink()
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(mac.kept.value.isEmpty)
        #expect(mac.onScreen.value == asked)
        if macFirst {
            try await channel.confirmLink()
        } else {
            await mac.server.answerLinkRequest(asked.id, connects: true)
        }
        try await linking.value
        #expect(mac.kept.value[phone.fingerprint]?.grantedScope == .approve)
        _ = try await mac.question { $0 == nil }

        // The channel the number vouched for carries the calls.
        let session = LinkSession(channel: channel, grantedScope: .tabsOnly, hostTrustDial: .look)
        await session.start()
        #expect(await session.answersPing(within: .seconds(3)))
        await session.close()
        await mac.server.stopHosting()
    }

    @Test("Someone between the two screens shows each a different number")
    func relayShowsDifferentNumbers() async throws {
        let mac = await Mac()
        let relay = DeviceIdentity(name: "Mac mini", kind: .macDesktop)
        let (client, server) = await InMemoryLinkPipe.makePair()
        async let toPhone = SecureChannel.establish(over: server, localIdentity: relay, isInitiator: false)
        let fromPhone = try await SecureChannel.establish(
            over: client, localIdentity: phone, isInitiator: true, asksToLink: true)
        let relayed = try await toPhone
        async let shownOnPhone = fromPhone.askToLink()
        _ = try await relayed.takeLinkRequest()
        _ = try await mac.dial(relay).askToLink()
        let asked = try #require(try await mac.question())
        #expect(try await shownOnPhone != asked.number)

        // The relay can't have the phone keep it either: the person there hasn't confirmed.
        try await relayed.send(.link(.linked))
        await #expect(throws: DeviceLinkError.self) { try await fromPhone.waitUntilLinked() }
        await mac.server.stopHosting()
    }

    @Test("A device that swaps its nonce after seeing the Mac's never reaches the screen")
    func swappedNonceIsRefused() async throws {
        let mac = await Mac()
        let channel = try await mac.dial(phone)
        try await channel.send(.link(.commitment(Data(repeating: 1, count: 32))))
        guard case .hostNonce = try await channel.receiveLinkMessage() else { throw DeviceLinkError.timeout }
        try await channel.send(.link(.deviceNonce(Data(repeating: 1, count: 32))))
        await #expect(throws: (any Error).self) { _ = try await channel.receiveLinkMessage(timeout: .seconds(3)) }
        #expect(mac.onScreen.value == nil && mac.kept.value.isEmpty)
        await mac.server.stopHosting()
    }

    @Test("One question at a time, and a canceled device waits")
    func questionsAreLimited() async throws {
        let mac = await Mac()
        let channel = try await mac.dial(phone)
        _ = try await channel.askToLink()
        let asked = try #require(try await mac.question())
        let other = DeviceIdentity(name: "iPad", kind: .iPad)
        await #expect(throws: LinkRefusal.busy) { _ = try await mac.dial(other).askToLink() }
        #expect(mac.onScreen.value == asked)

        try await channel.confirmLink()
        await mac.server.answerLinkRequest(asked.id, connects: false)
        await #expect(throws: LinkRefusal.canceled) { try await channel.waitUntilLinked() }
        _ = try await mac.question { $0 == nil }
        await #expect(throws: LinkRefusal.tooOften) { _ = try await mac.dial(phone).askToLink() }

        // A device that goes away takes its question with it, and a Mac that stops hosting ends one.
        let leaving = try await mac.dial(other)
        _ = try await leaving.askToLink()
        _ = try await mac.question()
        await leaving.close()
        _ = try await mac.question { $0 == nil }
        let last = try await mac.dial(other)
        _ = try await last.askToLink()
        _ = try await mac.question()
        await mac.server.stopHosting()
        #expect(mac.onScreen.value == nil && mac.kept.value.isEmpty)
    }

    @Test("The desk caps questions in a window, forgets them with time, and links only in time")
    func deskLimits() {
        var desk = LinkRequestDesk()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let later = start.addingTimeInterval(LinkRequestDesk.window)
        func opened(_ id: UUID, _ device: String, _ now: Date) -> LinkRefusal? { desk.open(id, for: device, now: now) }
        func agreed(_ id: UUID, _ party: LinkRequestDesk.Party, _ now: Date) -> Bool { desk.agree(id, party, now: now) }

        for index in 0..<LinkRequestDesk.limit {
            let id = UUID()
            #expect(opened(id, "device \(index)", start) == nil)
            desk.ask(now: start)
            desk.close(id)
        }
        #expect(opened(UUID(), "another", start) == .tooOften)
        // Devices that never reach the screen don't use up the questions.
        desk = LinkRequestDesk()
        for index in 0..<LinkRequestDesk.tries {
            let id = UUID()
            #expect(opened(id, "device \(index)", start) == nil)
            desk.close(id)
        }
        #expect(opened(UUID(), "another", start) == .tooOften)
        let id = UUID()
        #expect(opened(id, "another", later) == nil)
        #expect(!agreed(id, .person, later))
        #expect(!agreed(id, .person, later))
        #expect(!agreed(id, .device, later.addingTimeInterval(LinkRequestDesk.lifetime)))
        #expect(!agreed(UUID(), .device, later))
        #expect(agreed(id, .device, later))
        #expect(!agreed(id, .device, later))
    }

    @Test("A Mac with nobody at its screen links by invite only, and a linked device keeps its narrower access")
    func inviteOnlyAndKnownDevices() async throws {
        let headless = await Mac(asks: false)
        await #expect(throws: LinkRefusal.inviteOnly) { _ = try await headless.dial(phone).askToLink() }
        let invite = await headless.server.startPairingCeremony(routes: [], grantedScope: .tabsOnly)
        await headless.server.stopHosting()
        await headless.server.startHosting()
        _ = try await headless.dial(phone, secret: invite.preSharedSecretData)
        for _ in 0..<500 where headless.kept.value.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let known = try #require(headless.kept.value[phone.fingerprint])
        #expect(known.grantedScope == .tabsOnly)
        await headless.server.stopHosting()

        let mac = await Mac()
        mac.kept.mutate { $0[phone.fingerprint] = known }
        _ = try await mac.dial(phone).askToLink()
        #expect(try await mac.question()?.scope == .tabsOnly)
        await mac.server.stopHosting()
    }

    @Test("A device's name is one short line of plain characters")
    func displayNames() {
        #expect(AuthenticatedPeer.displayName("  Alex\u{202E}\n\u{0007}ander’s “iPhone”  ") == "Alex ander’s iPhone")
        #expect(AuthenticatedPeer.displayName(String(repeating: "a", count: 5000)).count == 64)
        let zalgo = "a" + String(repeating: "\u{0301}", count: 5000)
        #expect(AuthenticatedPeer.displayName(zalgo).unicodeScalars.count <= 64)
        let nameless = AuthenticatedPeer(
            deviceID: UUID(), name: "\u{200B}", kind: .iPad, publicKeyData: Data(), fingerprint: "")
        #expect(nameless.displayName == "iPad")
        // A name can't pass for the number the person looks for.
        #expect(AuthenticatedPeer.displayName("iPhone 123 45\u{2465}") == "iPhone")
        #expect(AuthenticatedPeer.displayName("iPad Pro 13-inch (M5)") == "iPad Pro 13-inch (M5)")
    }

    @Test("Canceling as the question leaves the Mac's screen keeps nothing")
    func cancelBeatsAgreement() async throws {
        let listener = InMemoryListenerTransport()
        listener.acceptsDials = true
        let kept = LockedBox<[LinkedDevice]>([])
        let onScreen = LockedBox<DeviceLinkRequest?>(nil)
        let isLeaving = LockedBox(false)
        let server = DeviceLinkHostServer(
            identity: DeviceIdentity(name: "Mac mini", kind: .macDesktop), transport: listener,
            lookupPeer: { _ in nil },
            lookupTrustDial: { .ask }, onPeerPaired: { device in kept.mutate { $0.append(device) } },
            onLinkRequest: { _, request in
                onScreen.mutate { $0 = request }
                guard request == nil else { return }
                isLeaving.mutate { $0 = true }
                try? await Task.sleep(for: .milliseconds(300))
            })
        await server.startHosting()
        let channel = try await DeviceLinkRouteDialer.dial(
            routes: [LinkRoute(kind: .bonjourLAN, endpoint: "Mac mini", serviceName: "Mac mini")],
            localIdentity: phone, expectedPeerFingerprint: nil, asksToLink: true, lanTransport: listener,
            directTransport: listener
        ).channel
        _ = try await channel.askToLink()
        try await channel.confirmLink()
        for _ in 0..<500 where onScreen.value == nil { try await Task.sleep(for: .milliseconds(10)) }
        let id = try #require(onScreen.value?.id)
        try await Task.sleep(for: .milliseconds(100))
        async let connecting: Void = server.answerLinkRequest(id, connects: true)
        for _ in 0..<500 where !isLeaving.value { try await Task.sleep(for: .milliseconds(5)) }
        await server.answerLinkRequest(id, connects: false)
        await connecting
        #expect(kept.value.isEmpty && onScreen.value == nil)
        await server.stopHosting()
    }

    @Test("A device removed while it reconnects can't use an invite it has no secret for")
    func removedDeviceCannotSpendAnInvite() async throws {
        let listener = InMemoryListenerTransport()
        listener.acceptsDials = true
        let known = LinkedDevice(
            id: phone.deviceID, name: phone.name, kind: .iPhone, publicKeyFingerprint: phone.fingerprint,
            publicKeyData: phone.publicKeyData, grantedScope: .approve, routes: [])
        let lookups = LockedBox(0)
        let kept = LockedBox<[LinkedDevice]>([])
        let server = DeviceLinkHostServer(
            identity: DeviceIdentity(name: "Mac mini", kind: .macDesktop), transport: listener,
            lookupPeer: { _ in
                lookups.mutate { $0 += 1 }
                return lookups.value == 1 ? known : nil
            },
            lookupTrustDial: { .ask }, onPeerPaired: { device in kept.mutate { $0.append(device) } })
        await server.startHosting()
        _ = await server.startPairingCeremony(routes: [])
        let channel = try await DeviceLinkRouteDialer.dial(
            routes: [LinkRoute(kind: .bonjourLAN, endpoint: "Mac mini", serviceName: "Mac mini")],
            localIdentity: phone, expectedPeerFingerprint: nil, lanTransport: listener, directTransport: listener
        ).channel
        await #expect(throws: (any Error).self) { _ = try await channel.receive(timeout: .seconds(3)) }
        #expect(lookups.value == 2 && kept.value.isEmpty)
        await server.stopHosting()
    }
}
