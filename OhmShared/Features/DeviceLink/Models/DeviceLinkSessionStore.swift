import Foundation
import Observation

/// Device Link: the devices this one is paired with, the ones nearby, and,
/// on a Mac, hosting so an iPhone, iPad or another Mac can send tabs and run
/// Ask here. Nothing listens or dials until the person pairs, browses nearby
/// devices, turns hosting on, or asks a paired Mac.
@Observable
@MainActor
final class DeviceLinkSessionStore {
    // MARK: - Static Variables

    /// Whether the person left hosting on, which a Mac picks up at launch.
    static let hostingPreferenceKey = "ohm.deviceLink.hosting"

    // MARK: - Variables

    private(set) var paired: [BrowserLinkedDevice] = []
    private(set) var nearby: [BrowserNearbyDevice] = []
    private(set) var lifecycle = BrowserDeviceLinkLifecycle.idle
    /// The invite this Mac shows while it pairs.
    private(set) var invite: BrowserDeviceInvite?
    private(set) var isHosting = false

    /// Whether this device can host, which only a Mac does.
    var canHost: Bool { hosting != nil }
    var pairedMacs: [BrowserLinkedDevice] { paired.filter(\.isMac) }

    @ObservationIgnored let bridge: OhmDeviceLinkBridge
    @ObservationIgnored private let hosting: (any BrowserDeviceLinkHosting)?
    @ObservationIgnored private var browsing: Task<Void, Never>?

    // MARK: - Initializers

    init(bridge: OhmDeviceLinkBridge, hosting: (any BrowserDeviceLinkHosting)?) {
        self.bridge = bridge
        self.hosting = hosting
        bridge.onChange = { [weak self] in self?.refresh() }
        refresh()
    }

    // MARK: - Actions - Pairing

    /// Whether `input` is a Mac's invite link, `ohm://pair?d=…` or its
    /// `pair.ohm.app` form. A bare address carries no key to check the Mac
    /// against, so pairing takes only an invite or a nearby Mac's code.
    static func isInviteLink(_ input: String) -> Bool {
        guard
            let components = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
            components.queryItems?.contains(where: { $0.name == "d" && $0.value?.isEmpty == false }) == true
        else { return false }
        let host = components.host?.lowercased()
        return (components.scheme?.lowercased() == "ohm" && host == "pair") || host == "pair.ohm.app"
    }

    /// Pairs with the Mac whose invite link or scanned QR payload `input` is.
    @discardableResult
    func link(using input: String) async -> BrowserLinkedDevice? {
        guard Self.isInviteLink(input) else {
            lifecycle = .failed(
                String(localized: "That isn’t an Ohm invite link. Copy the whole ohm://pair link from the Mac."))
            return nil
        }
        lifecycle = .linking
        do {
            let device = try await bridge.link(using: input)
            lifecycle = .idle
            return device
        } catch {
            lifecycle = .failed(error.localizedDescription)
            return nil
        }
    }

    /// Pairs with nearby device `id` using the six-digit code it shows.
    @discardableResult
    func link(nearby id: String, code: String) async -> BrowserLinkedDevice? {
        lifecycle = .linking
        do {
            let device = try await bridge.link(nearby: id, code: code)
            lifecycle = .idle
            return device
        } catch {
            lifecycle = .failed(error.localizedDescription)
            return nil
        }
    }

    /// Forgets device `id` and ends its link.
    func revoke(_ id: UUID) async {
        let closing = bridge.detach(id)
        let persistenceError = bridge.lastError
        await hosting?.revoke(id)
        await closing?.value
        if let persistenceError {
            lifecycle = .failed(persistenceError.localizedDescription)
        }
    }

    func setAccess(_ access: BrowserDeviceLinkAccess, for id: UUID) async {
        guard bridge.setAccess(access, for: id) else {
            if let persistenceError = bridge.lastError {
                lifecycle = .failed(persistenceError.localizedDescription)
            }
            return
        }
        await hosting?.setAccess(access, for: id)
    }

    /// Looks for Device Link on the local network until `stopBrowsingNearby`.
    func startBrowsingNearby() {
        guard browsing == nil else { return }
        let stream = bridge.nearbyDevices()
        browsing = Task { [weak self] in
            for await devices in stream {
                self?.nearby = devices
            }
        }
    }

    func stopBrowsingNearby() {
        browsing?.cancel()
        browsing = nil
        nearby = []
    }

    // MARK: - Actions - Hosting

    /// Turns hosting on or off, and remembers the choice for the next launch.
    func setHosting(_ isOn: Bool) async {
        guard let hosting else { return }
        UserDefaults.standard.set(isOn, forKey: Self.hostingPreferenceKey)
        if isOn {
            do {
                try await hosting.start()
                lifecycle = .idle
            } catch {
                lifecycle = .failed(error.localizedDescription)
            }
        } else {
            invite = nil
            await hosting.stop()
        }
        isHosting = hosting.isHosting
    }

    /// Stops hosting for this run only, keeping the choice for the next
    /// launch, and closes every link this device dialed.
    func suspendHosting() async {
        invite = nil
        await hosting?.stop()
        await bridge.closeAll()
        isHosting = false
    }

    /// Shows a fresh invite for two minutes while this Mac hosts. Pairing
    /// never turns hosting on: the person allows linked devices first.
    func beginPairing() async {
        guard let hosting, hosting.isHosting else { return }
        invite = await hosting.beginPairing()
    }

    func cancelPairing() async {
        invite = nil
        await hosting?.cancelPairing()
    }

    // MARK: - Actions - Tabs

    /// The tabs paired device `id` shares.
    func tabs(on id: UUID) async throws -> [BrowserRemoteTab] {
        try await bridge.tabs(on: id)
    }

    /// Sends `link` to paired device `id`, which opens it.
    func sendTab(_ link: BrowserCopiedLink, title: String?, to id: UUID) async throws {
        guard let address = link.url?.absoluteString else { return }
        try await bridge.sendTab(address: address, title: title, to: id)
    }

    // MARK: - Actions - State

    private func refresh() {
        paired = bridge.pairedDevices
        isHosting = hosting?.isHosting ?? false
    }
}
