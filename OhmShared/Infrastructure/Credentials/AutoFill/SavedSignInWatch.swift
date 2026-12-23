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
    private static let interval = Duration.seconds(15)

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

    // MARK: - Actions - Watching

    /// Takes charge: looks as Ohm comes to the front, which `came` posts, and
    /// now and then until it leaves, which `left` posts.
    func start(came: Notification.Name, left: Notification.Name) {
        Self.active = self
        Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: came).map({ _ in }) {
                guard let self else { return }
                watching?.cancel()
                watching = Task { [weak self] in await self?.watch() }
            }
        }
        Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: left).map({ _ in }) {
                guard let self else { return }
                watching?.cancel()
            }
        }
        watching = Task { [weak self] in await self?.watch() }
    }

    private func watch() async {
        await look(anew: true)
        while !Task.isCancelled {
            try? await Task.sleep(for: Self.interval)
            guard !Task.isCancelled else { return }
            await look()
        }
    }

    /// A Space that locks takes what was saved in it out of AutoFill at once.
    private func followLocks() {
        withObservationTracking {
            _ = locks()
        } onChange: { [weak self] in
            Task { @MainActor in
                await self?.look()
                self?.followLocks()
            }
        }
    }

    /// Looks at what is saved, one look at a time. `anew` also brings in what is
    /// yet to be moved into the library or iCloud.
    func look(anew: Bool = false) async {
        let earlier = looking
        let look = Task {
            await earlier?.value
            if anew {
                await vault.lookAgain()
                await passkeys.lookAgain()
            }
            guard let inventory = try? await vault.inventory(), let passkeys = try? await passkeys.passkeys() else {
                return
            }
            let index = SavedSignInIndex(inventory: inventory, passkeys: passkeys)
            if index != known {
                known = index
                revision += 1
            }
            if Self.active === self { try? await lockNote.write(Set(locks().filter { $0.value == .locked }.keys)) }
            await SystemAutofill.shared.publish(index)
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
