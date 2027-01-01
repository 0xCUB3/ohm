import Foundation

@MainActor
protocol BrowserAutomaticPictureInPictureClient: AnyObject {
    var isPictureInPictureActive: Bool { get }
    /// Whether the page plays a video that floats: one playing with sound,
    /// or, when `includesMuted`, a playing video without sound.
    func canAutomaticallyEnterPictureInPicture(includesMuted: Bool) -> Bool
    func beginAutomaticPictureInPicture(includesMuted: Bool, completion: @escaping @MainActor (Bool) -> Void)
    func cancelAutomaticPictureInPicture()
}

/// One reservation per application, including all windows and private Spaces.
/// Automatic requests never displace another Ohm or system PiP session.
@MainActor
final class BrowserAutomaticPictureInPictureCoordinator {
    // MARK: - Static Variables

    static let shared = BrowserAutomaticPictureInPictureCoordinator()

    // MARK: - Types

    struct Trigger: Sendable {
        static let tabSwitch = Self(preference: \.automaticallyEntersPictureInPicture)
        static let appSwitch = Self(preference: \.floatsVideoOnAppSwitch)
        static let desktopSwitch = Self(preference: \.floatsVideoOnDesktopSwitch)

        fileprivate let preference: KeyPath<AppPreferences, Bool> & Sendable
    }

    private struct Departure {
        weak var client: (any BrowserAutomaticPictureInPictureClient)?
        let trigger: Trigger
        let awaitsEntry: Bool
        let authorize: @MainActor () -> Bool
    }

    // MARK: - Variables

    private let isEnabled: @MainActor (Trigger) -> Bool
    private let floatsMutedVideo: @MainActor () -> Bool
    private let isSystemOccupied: @MainActor () -> Bool
    private let clients = NSHashTable<AnyObject>.weakObjects()
    private let hiddenClients = NSHashTable<AnyObject>.weakObjects()
    private(set) weak var automaticClient: (any BrowserAutomaticPictureInPictureClient)?
    private weak var reservedClient: (any BrowserAutomaticPictureInPictureClient)?
    private var reservation: UUID?
    private weak var returningClient: (any BrowserAutomaticPictureInPictureClient)?
    private var departure: Departure?

    // MARK: - Initializers

    init(
        isEnabled: @escaping @MainActor (Trigger) -> Bool = {
            BrowserAppPreferenceStore.shared.preferences[keyPath: $0.preference]
        },
        floatsMutedVideo: @escaping @MainActor () -> Bool = { BrowserAppPreferenceStore.shared.floatsMutedVideo },
        isSystemOccupied: @escaping @MainActor () -> Bool = { BrowserDesktopPictureInPictureAccess.isSystemOccupied() }
    ) {
        self.isEnabled = isEnabled
        self.floatsMutedVideo = floatsMutedVideo
        self.isSystemOccupied = isSystemOccupied
    }

    // MARK: - Actions - Automatic Picture in Picture

    func register(_ client: any BrowserAutomaticPictureInPictureClient) {
        clients.add(client)
    }

    func request(
        from client: any BrowserAutomaticPictureInPictureClient,
        for trigger: Trigger,
        authorize: @escaping @MainActor () -> Bool
    ) {
        guard !hiddenClients.contains(client), isEnabled(trigger), authorize() else { return }
        let isActive = client.isPictureInPictureActive
        if returningClient === client, reservedClient === client || isActive {
            // A new departure can arrive before the previous entry or return
            // settles. Keep only the latest request from that source.
            departure = Departure(client: client, trigger: trigger, awaitsEntry: !isActive, authorize: authorize)
            return
        }

        beginEntry(from: client, manual: false)
    }

    func requestManualEntry(from client: any BrowserAutomaticPictureInPictureClient) {
        sourceDidAppear(client)
        beginEntry(from: client, manual: true)
    }

    private func beginEntry(from client: any BrowserAutomaticPictureInPictureClient, manual: Bool) {
        let includesMuted = manual || floatsMutedVideo()
        guard reservedClient == nil, client.canAutomaticallyEnterPictureInPicture(includesMuted: includesMuted),
            !clients.allObjects.contains(where: {
                ($0 as? any BrowserAutomaticPictureInPictureClient)?.isPictureInPictureActive == true
            }), !isSystemOccupied()
        else { return }
        register(client)
        if returningClient === client { returningClient = nil }
        if departure?.client === client { departure = nil }
        let token = UUID()
        reservedClient = client
        reservation = token
        client.beginAutomaticPictureInPicture(includesMuted: includesMuted) { [weak self, weak client] entered in
            guard let self, reservation == token else { return }
            reservedClient = nil
            reservation = nil
            if entered { automaticClient = manual ? nil : client }
            guard let client, returningClient === client else { return }
            if entered, departure?.client === client, departure?.awaitsEntry == true {
                // The earlier request opened PiP after the source left again.
                departure = nil
                returningClient = nil
            } else if !entered {
                presentationEnded(for: client)
            }
        }
    }

    /// A hide supersedes any departure queued while the player was redocking.
    /// Keep the source inline until its next visit, even with redocking off.
    func hide(_ client: any BrowserAutomaticPictureInPictureClient) {
        cancel(client)
        hiddenClients.add(client)
    }

    func sourceDidAppear(_ client: any BrowserAutomaticPictureInPictureClient) {
        hiddenClients.remove(client)
    }

    func returnToSource(_ client: any BrowserAutomaticPictureInPictureClient) {
        if departure?.client === client { departure = nil }
        if reservedClient === client || client.isPictureInPictureActive {
            returningClient = client
        }
    }

    func presentationEnded(for client: any BrowserAutomaticPictureInPictureClient) {
        guard !client.isPictureInPictureActive else { return }
        if automaticClient === client { automaticClient = nil }
        guard returningClient === client, reservedClient !== client else { return }
        returningClient = nil
        guard let departure, departure.client === client else { return }
        self.departure = nil
        request(from: client, for: departure.trigger, authorize: departure.authorize)
    }

    func cancel(_ client: any BrowserAutomaticPictureInPictureClient) {
        hiddenClients.remove(client)
        if automaticClient === client { automaticClient = nil }
        if returningClient === client { returningClient = nil }
        if departure?.client === client { departure = nil }
        if reservedClient === client {
            reservedClient = nil
            reservation = nil
        }
        client.cancelAutomaticPictureInPicture()
    }
}
