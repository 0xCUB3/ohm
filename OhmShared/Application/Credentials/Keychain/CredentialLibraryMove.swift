import Foundation

/// Settles what Spaces still keep before the library is first read, and again
/// now and then, since iCloud may bring what an older build on another device
/// saved. What can't be settled stays where it is for the next time and never
/// keeps the library from being read.
actor CredentialLibraryMove {
    // MARK: - Static Variables

    private static let interval: TimeInterval = 10 * 60
    private static let logger = DiagnosticLog.credentialLibrary.logger

    // MARK: - Variables

    let migration: CredentialLibraryMigration
    private var current: Task<Void, Never>?
    private var settledAt: Date?

    // MARK: - Initializers

    init(_ migration: CredentialLibraryMigration) {
        self.migration = migration
    }

    // MARK: - Actions - Moving

    func finish() async {
        if let settledAt, (0..<Self.interval).contains(Date().timeIntervalSince(settledAt)) { return }
        let task =
            current
            ?? Task { [migration] in
                do {
                    try await migration.run()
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
