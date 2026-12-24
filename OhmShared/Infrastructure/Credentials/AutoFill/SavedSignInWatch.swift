import Foundation
import Observation
import OhmCore

/// Notices what other devices, the AutoFill extension and this app save, so it
/// shows and fills without a restart, and tells the system's AutoFill what
/// there is. The Keychain says nothing when iCloud brings something, so it is
/// looked at again while Ohm is in front.
@Observable
@MainActor
final class SavedSignInWatch {
    // MARK: - Static Variables

    static weak var active: SavedSignInWatch?
    private static let interval = Duration.seconds(60)
    private static let moveCooldown = Duration.seconds(30)

    /// Has the watch in charge look, for a store that just changed something.
    nonisolated static let changed: @Sendable () -> Void = { Task { @MainActor in await active?.look() } }

    // MARK: - Variables

    /// Changes whenever anything saved does.
    private(set) var revision = 0
    @ObservationIgnored private let vault: any CredentialVault
    @ObservationIgnored private let passkeys: any VaultPasskeyStoring
    @ObservationIgnored private let locks: @MainActor () -> [UUID: CredentialSpaceLock]
    @ObservationIgnored private let lockNote: CredentialLockNote
    @ObservationIgnored private var known: SavedSignInIndex?
    @ObservationIgnored private var knownLocks: [UUID: CredentialSpaceLock]?
    @ObservationIgnored private var knownLockedSpaces: Set<UUID>?
    @ObservationIgnored private var isActive = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var lastMoveAt: ContinuousClock.Instant?
    @ObservationIgnored private var watching: Task<Void, Never>?
    @ObservationIgnored private var looking: Task<Void, Never>?

    // MARK: - Initializers

    init(
        vault: any CredentialVault, passkeys: any VaultPasskeyStoring,
        locks: @escaping @MainActor () -> [UUID: CredentialSpaceLock],
        store: any CredentialKeychainStoring = SecurityCredentialKeychainStore()
    ) {
        self.vault = vault
        self.passkeys = passkeys
        self.locks = locks
        lockNote = CredentialLockNote(store: store, prefix: CredentialKeychainNamespace.productionPrefix)
        followLocks()
    }

    isolated deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    // MARK: - Actions - Watching

    /// Takes charge: looks as Ohm comes to the front, which `came` posts, and
    /// now and then until it leaves, which `left` posts. Behind other apps, or
    /// started there, Ohm leaves the Keychain and the battery alone.
    func start(came: Notification.Name, left: Notification.Name) {
        Self.active = self
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = [came, left].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if name == came {
                        guard !self.isActive else { return }
                        self.isActive = true
                        self.watching?.cancel()
                        self.watching = Task { await self.watch() }
                    } else {
                        self.isActive = false
                        self.watching?.cancel()
                        self.watching = nil
                    }
                }
            }
        }
    }

    private func watch() async {
        let shouldMove = lastMoveAt.map { ContinuousClock.now - $0 >= Self.moveCooldown } ?? true
        await look(anew: shouldMove, checksAutofill: true)
        while !Task.isCancelled {
            try? await Task.sleep(for: Self.interval)
            guard !Task.isCancelled else { return }
            await look()
        }
    }

    /// A Space that locks takes what was saved in it out of AutoFill at once.
    private func followLocks() {
        let current = withObservationTracking {
            locks()
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.followLocks()
            }
        }
        let previous = knownLocks
        knownLocks = current
        if let previous, previous != current {
            Task { await look() }
        }
    }

    /// Looks at what is saved, one look at a time. `anew` also brings in what is
    /// yet to be moved into the library or iCloud.
    func look(anew: Bool = false, checksAutofill: Bool = false) async {
        let earlier = looking
        let look = Task {
            await earlier?.value
            if anew {
                lastMoveAt = .now
                await vault.lookAgain()
                await passkeys.lookAgain()
            }
            guard let inventory = try? await vault.inventory(), let passkeys = try? await passkeys.passkeys() else {
                DiagnosticLog.credentialLibrary.logger.error("What is saved couldn’t be read")
                return
            }
            let index = SavedSignInIndex(inventory: inventory, passkeys: passkeys)
            let indexChanged = index != known
            if indexChanged {
                known = index
                revision += 1
            }
            let lockedSpaces = Set(locks().filter { $0.value == .locked }.keys)
            if Self.active === self, lockedSpaces != knownLockedSpaces,
                (try? await lockNote.write(lockedSpaces)) != nil
            {
                knownLockedSpaces = lockedSpaces
            }
            if anew || checksAutofill || indexChanged || SystemAutofill.shared.isOn == nil {
                await SystemAutofill.shared.publish(index)
            }
        }
        looking = look
        await look.value
    }
}

/// What is saved and may be seen now, without its secrets.
struct SavedSignInIndex: Equatable, Sendable {
    let logins: [CredentialDescriptor]
    let extras: [UUID: BrowserCredentialExtrasSummary]
    let passkeys: [VaultPasskeyMetadata]

    init(inventory: CredentialInventory, passkeys: [VaultPasskeyMetadata]) {
        logins = inventory.descriptors
        extras = inventory.extras
        self.passkeys = passkeys
    }
}
