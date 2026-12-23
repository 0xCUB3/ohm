import Foundation

/// Settles what Spaces still keep before the library is first read, then takes
/// what only this device has into iCloud where syncing is on. It does so again
/// now and then, since iCloud may bring what an older build on another device
/// saved. What can't be settled stays where it is for the next time and never
/// keeps the library from being read.
actor CredentialLibraryMove {
    // MARK: - Static Variables

    private static let interval: TimeInterval = 10 * 60
    private static let logger = DiagnosticLog.credentialLibrary.logger

    // MARK: - Variables

    let migration: CredentialLibraryMigration
    private let library: CredentialLibrary
    private let syncs: @Sendable () -> Bool
    private var current: Task<Void, Never>?
    private var settledAt: Date?

    // MARK: - Initializers

    init(
        _ library: CredentialLibrary, locks: @escaping CredentialSpaceLocks, syncs: @escaping @Sendable () -> Bool
    ) {
        self.library = library
        self.syncs = syncs
        migration = CredentialLibraryMigration(
            store: library.store, prefix: library.prefix, shelf: library.shelf, locks: locks)
    }

    // MARK: - Actions - Moving

    /// Looks again at the next read, as syncing was turned on or the app came
    /// back to what other devices and the AutoFill extension saved.
    func lookAgain() { settledAt = nil }

    func finish() async {
        if let settledAt, (0..<Self.interval).contains(Date().timeIntervalSince(settledAt)) { return }
        let task =
            current
            ?? Task { [migration, library, syncs] in
                do {
                    try await migration.run()
                    if syncs() { try await library.raiseAll() }
                } catch {
                    Self.logger.error("Some saved logins wait to be moved: \(String(describing: type(of: error)))")
                }
            }
        current = task
        await task.value
        current = nil
        settledAt = Date()
    }
}
