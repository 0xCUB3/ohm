import Foundation
import OhmCore
import OhmDeviceLink
import Security

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

/// Ohm's Device Link under Ohm: this device's signing identity, the devices
/// it is paired with, and the links it dials to them. It owns what both a
/// client and the Mac's host need, and makes nothing, no key, socket or
/// browser, until something first asks for it.
///
/// Only this file, the remote Ask backend and the Mac's host import Ohm's
/// Device Link, so Ohm's own `LinkRoute` and `ShareableTab` keep their
/// names everywhere else; Ohm's are spelled with their module here.
@MainActor
final class OhmDeviceLinkBridge {
    // MARK: - Types

    private struct Link {
        let session: LinkSession
        let route: LinkRouteKind
    }

    enum Failure: LocalizedError {
        case unreadableInvite
        case addressWithoutInvite
        case unknownDevice

        var errorDescription: String? {
            switch self {
            case .unreadableInvite: String(localized: "That isn’t an Ohm invite.")
            case .addressWithoutInvite: String(localized: "Use an invite link or select a nearby Mac to pair.")
            case .unknownDevice: String(localized: "That device is no longer paired.")
            }
        }
    }

    // MARK: - Static Variables

    private static let handshakeTimeout: Duration = .seconds(6)

    // MARK: - Variables

    /// Called after the paired devices change.
    var onChange: (() -> Void)?

    private let archive = OhmLocalArchive<[LinkedDevice]>("DeviceLink", "paired.json")
    private lazy var devices: [LinkedDevice] = archive.read() ?? []
    private var reachable: Set<UUID> = []
    private var links: [UUID: Link] = [:]
    private var dials: [UUID: Task<Link, Error>] = [:]
    private var lanTransport: LANLinkTransport?
    private lazy var directTransport = DirectURLLinkTransport()
    private var candidates: [String: LinkCandidate] = [:]
    private var identityTask: Task<DeviceIdentity, Never>?

    var pairedDevices: [BrowserLinkedDevice] {
        devices.map { device in
            BrowserLinkedDevice(
                id: device.id, name: device.name, symbol: device.kind.symbolName, isMac: device.kind.isMac,
                access: device.grantedScope >= .approve ? .askAndTabs : .tabsOnly, pairedAt: device.pairedAt,
                lastSeenAt: device.lastSeenAt, isReachable: reachable.contains(device.id))
        }
    }

    // MARK: - Actions - Paired Devices

    /// The paired device whose key has `fingerprint`, as the host asks of a
    /// device that connects.
    func device(fingerprint: String) -> LinkedDevice? {
        devices.first { $0.publicKeyFingerprint == fingerprint }
    }

    /// Keeps `device`, replacing one with its ID or key.
    func remember(_ device: LinkedDevice) {
        devices.removeAll { $0.id == device.id || $0.publicKeyFingerprint == device.publicKeyFingerprint }
        devices.insert(device, at: 0)
        save()
    }

    func forget(_ id: UUID) async {
        devices.removeAll { $0.id == id }
        reachable.remove(id)
        save()
        if let link = links.removeValue(forKey: id) { await link.session.close() }
    }

    func setAccess(_ access: BrowserDeviceLinkAccess, for id: UUID) {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return }
        devices[index].grantedScope = Self.scope(for: access)
        save()
    }

    static func scope(for access: BrowserDeviceLinkAccess) -> DeviceLinkScope {
        access == .askAndTabs ? .approve : .tabsOnly
    }

    // MARK: - Actions - Linking

    /// Pairs with the Mac an invite link, QR payload or address names.
    func link(using input: String) async throws -> BrowserLinkedDevice {
        switch UniversalLinkInputParser.parse(input) {
        case .invite(let invite)?:
            guard !invite.isExpired() else { throw DeviceLinkError.pairingExpired }
            let device = LinkedDevice(
                id: invite.hostID, name: invite.hostName, kind: invite.hostKind,
                publicKeyFingerprint: invite.fingerprint,
                publicKeyData: Data(base64Encoded: invite.publicKeyBase64) ?? Data(), grantedScope: .tabsOnly,
                routes: invite.routes)
            return try await pair(device, preSharedSecret: invite.preSharedSecretData)
        case .directRoute?:
            // A host drops a device that dials it without a pairing secret.
            throw Failure.addressWithoutInvite
        case .pairingCode?, nil:
            throw Failure.unreadableInvite
        }
    }

    /// Pairs with nearby device `id` using the six-digit `code` it shows.
    func link(nearby id: String, code: String) async throws -> BrowserLinkedDevice {
        guard let candidate = candidates[id] else { throw Failure.unknownDevice }
        let device = LinkedDevice(
            name: candidate.name, kind: candidate.kind, publicKeyFingerprint: "", grantedScope: .tabsOnly,
            routes: [candidate.route])
        return try await pair(device, preSharedSecret: DeviceInvitePayload.codeOnlyPSK(code))
    }

    /// Devices advertising Device Link nearby, while the stream is read.
    func nearbyDevices() -> AsyncStream<[BrowserNearbyDevice]> {
        AsyncStream { continuation in
            let task = Task { @MainActor [weak self] in
                guard let deviceID = await self?.identity().deviceID else { return continuation.finish() }
                for await list in BonjourLinkDiscovery(localDeviceID: deviceID).candidates() {
                    self?.candidates = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    continuation.yield(
                        list.map { BrowserNearbyDevice(id: $0.id, name: $0.name, symbol: $0.kind.symbolName) })
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func pair(_ device: LinkedDevice, preSharedSecret: Data?) async throws -> BrowserLinkedDevice {
        let link = try await dial(device, preSharedSecret: preSharedSecret)
        let peer = await link.session.channel.peer
        let paired = LinkedDevice(
            id: peer.deviceID, name: peer.name, kind: peer.kind, publicKeyFingerprint: peer.fingerprint,
            publicKeyData: peer.publicKeyData, grantedScope: device.grantedScope, routes: device.routes)
        links[paired.id] = link
        reachable.insert(paired.id)
        remember(paired)
        guard let shown = pairedDevices.first(where: { $0.id == paired.id }) else { throw Failure.unknownDevice }
        return shown
    }

    // MARK: - Actions - Calls

    func tabs(on id: UUID) async throws -> [BrowserRemoteTab] {
        try await call(id) { try await $0.listShareableTabs() }.map { tab in
            BrowserRemoteTab(
                id: tab.id, title: tab.title, address: tab.urlString, spaceName: tab.spaceName, isActive: tab.isActive)
        }
    }

    func sendTab(address: String, title: String?, to id: UUID) async throws {
        try await call(id) { try await $0.sendTab(urlString: address, title: title) }
    }

    /// Runs `body` against device `id`'s link, dialing it first when needed
    /// and once more when a kept link turns out to be dead.
    func call<T: Sendable>(_ id: UUID, _ body: @escaping @Sendable (DeviceLinkClient) async throws -> T)
        async throws -> T
    {
        guard let device = devices.first(where: { $0.id == id }) else { throw Failure.unknownDevice }
        let wasKept = links[id] != nil
        let link = try await connect(device)
        do {
            let value = try await body(DeviceLinkClient(session: link.session))
            seen(id)
            return value
        } catch {
            guard Self.isTransportFailure(error) else { throw error }
            await drop(id, link)
            guard wasKept else { throw error }
            let fresh = try await connect(device)
            let value = try await body(DeviceLinkClient(session: fresh.session))
            seen(id)
            return value
        }
    }

    /// Subscribes to live `RemoteAgentStreamEvent` frames pushed by `id` for `sessionID`.
    func subscribeAgentEvents(_ id: UUID, sessionID: UUID) async -> AsyncStream<RemoteAgentStreamEvent>? {
        guard let device = devices.first(where: { $0.id == id }),
              let link = try? await connect(device)
        else { return nil }
        let raw = await DeviceLinkClient(session: link.session).subscribeAgentEvents(sessionID: sessionID)
        return AsyncStream { continuation in
            let task = Task {
                for await item in raw {
                    continuation.yield(item.event)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Closes every link, as the app quits.
    func closeAll() async {
        let open = links
        links.removeAll()
        reachable.removeAll()
        for link in open.values { await link.session.close() }
    }

    private func connect(_ device: LinkedDevice) async throws -> Link {
        if let link = links[device.id] { return link }
        if let pending = dials[device.id] { return try await pending.value }
        let dial = Task { try await self.dial(device, preSharedSecret: nil) }
        dials[device.id] = dial
        defer { dials[device.id] = nil }
        do {
            let link = try await dial.value
            links[device.id] = link
            return link
        } catch {
            reachable.remove(device.id)
            onChange?()
            throw error
        }
    }

    private func dial(_ device: LinkedDevice, preSharedSecret: Data?) async throws -> Link {
        // Pin the Mac's key whenever it is known; pairing with a nearby Mac's
        // code pins it on first contact.
        let pinned = device.publicKeyData.isEmpty ? nil : device.publicKeyFingerprint
        let identity = await identity()
        var lastError: Error = DeviceLinkError.transportClosed
        for route in device.routes.sorted(by: { Self.rank($0.kind) < Self.rank($1.kind) }) {
            guard let transport = transport(for: route.kind, deviceID: identity.deviceID) else { continue }
            do {
                let pipe = try await transport.dial(route)
                // A peer that never answers the handshake would hang it; closing the pipe ends the wait.
                let watchdog = Task {
                    try await Task.sleep(for: Self.handshakeTimeout)
                    await pipe.close()
                }
                defer { watchdog.cancel() }
                do {
                    let channel = try await SecureChannel.establish(
                        over: pipe, localIdentity: identity, isInitiator: true, expectedPeerFingerprint: pinned,
                        preSharedSecret: preSharedSecret)
                    // A client serves nothing, so the Mac can't call into it.
                    let session = LinkSession(channel: channel, grantedScope: .tabsOnly, hostTrustDial: .look)
                    await session.start()
                    return Link(session: session, route: route.kind)
                } catch {
                    await pipe.close()
                    throw error
                }
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private func drop(_ id: UUID, _ link: Link) async {
        if links[id]?.session === link.session { links[id] = nil }
        reachable.remove(id)
        onChange?()
        await link.session.close()
    }

    private func seen(_ id: UUID) {
        let becameReachable = reachable.insert(id).inserted
        if let index = devices.firstIndex(where: { $0.id == id }),
            Date().timeIntervalSince(devices[index].lastSeenAt) > 60
        {
            devices[index].lastSeenAt = Date()
            save()
        } else if becameReachable {
            onChange?()
        }
    }

    private func transport(for kind: LinkRouteKind, deviceID: UUID) -> (any LinkTransport)? {
        switch kind {
        case .bonjourLAN:
            if let lanTransport { return lanTransport }
            let made = LANLinkTransport(localDeviceID: deviceID)
            lanTransport = made
            return made
        case .tailscaleHTTPS, .directURL: return directTransport
        case .cloudMailbox: return nil
        }
    }

    private func save() {
        archive.write(devices)
        onChange?()
    }

    private static func rank(_ kind: LinkRouteKind) -> Int {
        switch kind {
        case .bonjourLAN: 0
        case .tailscaleHTTPS: 1
        case .directURL: 2
        case .cloudMailbox: 3
        }
    }

    /// Dead or unreachable links are worth one redial; errors the peer
    /// reported are not.
    private static func isTransportFailure(_ error: Error) -> Bool {
        if error is DecodingError { return false }
        guard let linkError = error as? DeviceLinkError else { return true }
        switch linkError {
        case .transportClosed, .peerRevoked, .timeout, .invalidFrame: return true
        default: return false
        }
    }

    // MARK: - Actions - Identity

    /// This device's Device Link identity, read from the Keychain or made and
    /// kept there the first time it is needed. The Keychain is used off the
    /// main actor, so a Keychain prompt never stalls the app.
    func identity() async -> DeviceIdentity {
        if let identityTask { return await identityTask.value }
        #if os(macOS)
            let task = Task.detached(priority: .userInitiated) {
                let name = Host.current().localizedName ?? String(localized: "Mac")
                return DeviceLinkKeychain.identity(
                    name: name, kind: name.localizedCaseInsensitiveContains("book") ? .macBook : .macDesktop)
            }
        #else
            let (name, kind) = (
                UIDevice.current.name, UIDevice.current.userInterfaceIdiom == .pad ? DeviceKind.iPad : .iPhone
            )
            let task = Task.detached(priority: .userInitiated) { DeviceLinkKeychain.identity(name: name, kind: kind) }
        #endif
        identityTask = task
        return await task.value
    }
}

/// Where this device keeps its Device Link signing key: the Keychain, read
/// and written only off the main actor.
private enum DeviceLinkKeychain {
    private struct StoredIdentity: Codable {
        let deviceID: UUID
        let signingKeyData: Data
    }

    private static let service = ProductIdentity.bundleIdentifier + ".devicelink"
    private static let account = "identity.v1"

    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    /// The kept identity named `name`, or a fresh one, kept from now on.
    static func identity(name: String, kind: DeviceKind) -> DeviceIdentity {
        dispatchPrecondition(condition: .notOnQueue(.main))
        if let data = read(), let stored = try? JSONDecoder().decode(StoredIdentity.self, from: data),
            let identity = DeviceIdentity(
                deviceID: stored.deviceID, name: name, kind: kind, signingKeyData: stored.signingKeyData)
        {
            return identity
        }
        let fresh = DeviceIdentity(name: name, kind: kind)
        if let data = try? JSONEncoder().encode(
            StoredIdentity(deviceID: fresh.deviceID, signingKeyData: fresh.signingKeyData))
        {
            write(data)
        }
        return fresh
    }

    private static func read() -> Data? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    private static func write(_ data: Data) {
        var added = query
        added[kSecValueData as String] = data
        added[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemDelete(query as CFDictionary)
        SecItemAdd(added as CFDictionary, nil)
    }
}
