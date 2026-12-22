import Foundation

/// What importing a batch does to a vault, item by item. An import that stopped goes on by planning the
/// items it didn't finish against the vault as it left it.
public struct CXFImportPlan: Sendable {
    // MARK: - Types

    /// One write. A new login has its identity already, so a later item can add to it.
    public enum Step: Sendable {
        case addLogin(id: UUID, CXFImportedLogin)
        case updateLogin(id: UUID, CXFImportedLogin)
        case addPasskey(id: UUID, CXFImportedPasskey)
    }

    /// What becomes of one incoming item.
    public struct Item: Sendable {
        public let title: String
        public let steps: [Step]
        public let outcome: CXFImportOutcome
        /// What of the item the vault can't hold.
        public let omissions: [CXFOmission]
        /// Whether the vault keeps another login for the same account beside this one.
        public let keepsBoth: Bool
    }

    // MARK: - Variables

    public let exporterDisplayName: String
    public let items: [Item]

    /// What the plan comes to when all of it is applied.
    public var report: CXFImportReport {
        var report = CXFImportReport(exporterDisplayName: exporterDisplayName, total: items.count)
        for item in items { report.record(item) }
        return report
    }

    // MARK: - Initializers

    /// Plans `batch` against what the vault keeps and against the items before it in the batch.
    /// Everything usable in an item ends up in a login or passkey that is in the vault or planned:
    /// one that keeps all of it already, one it adds to without replacing anything, or a new one.
    public init(
        batch: CXFImportBatch,
        existingLogins: [CXFStoredLogin],
        existingPasskeys: Set<CXFExistingPasskeyKey>,
        limits: CXFVaultLimits
    ) {
        var logins = LoginIndex(existingLogins)
        var passkeys = existingPasskeys
        exporterDisplayName = batch.exporterDisplayName
        items = batch.items.map { item in
            var steps: [Step] = []
            var omissions = Set(item.omissions)
            var isKept = false
            var keepsBoth = false

            for incoming in item.logins {
                guard let login = incoming.fitting(limits, omissions: &omissions) else { continue }
                isKept = true
                let candidates = logins.candidates(for: login)
                let merges = candidates.compactMap { stored in
                    stored.adding(login, limits: limits).map { (stored: stored, merged: $0) }
                }
                // One that gains nothing comes first, so importing the same data again changes nothing.
                if let merge = merges.first(where: { $0.stored == $0.merged }) ?? merges.first {
                    guard merge.merged != merge.stored else { continue }
                    steps.append(.updateLogin(id: merge.stored.id, login))
                    logins.save(merge.merged)
                } else {
                    let id = UUID()
                    steps.append(.addLogin(id: id, login))
                    logins.save(CXFStoredLogin(id: id, login))
                    keepsBoth = keepsBoth || !candidates.isEmpty
                }
            }

            for passkey in item.passkeys {
                isKept = true
                let key = CXFExistingPasskeyKey(rpId: passkey.rpId, credentialID: passkey.credentialID)
                guard passkeys.insert(key).inserted else { continue }
                steps.append(.addPasskey(id: UUID(), passkey))
            }

            return Item(
                title: item.title,
                steps: steps,
                outcome: isKept ? CXFImportOutcome(steps) : .notImported,
                omissions: omissions.isEmpty && !isKept ? [.noPassword] : omissions.sorted(),
                keepsBoth: keepsBoth)
        }
    }

    // MARK: - Types

    /// The vault's logins by each website and username they sign in with, in the order they were saved.
    private struct LoginIndex {
        private struct Account: Hashable {
            let origin: String
            let username: String
        }

        private var logins: [UUID: CXFStoredLogin] = [:]
        private var accounts: [Account: [UUID]] = [:]

        init(_ existing: [CXFStoredLogin]) {
            for login in existing { save(login) }
        }

        mutating func save(_ login: CXFStoredLogin) {
            let known = logins.updateValue(login, forKey: login.id)
            for origin in login.origins where known?.origins.contains(origin) != true {
                accounts[Account(origin: origin, username: login.username), default: []].append(login.id)
            }
        }

        func candidates(for login: CXFImportedLogin) -> [CXFStoredLogin] {
            var seen: Set<UUID> = []
            return login.origins
                .flatMap { accounts[Account(origin: $0, username: login.username)] ?? [] }
                .filter { seen.insert($0).inserted }
                .compactMap { logins[$0] }
        }
    }
}

extension CXFImportedLogin {
    // MARK: - Actions - Fitting

    /// The login as the vault can keep it: websites in the vault's spelling and a note no longer than it
    /// holds. Adds what doesn't fit to `omissions`, and answers nil when none of the websites do.
    fileprivate func fitting(_ limits: CXFVaultLimits, omissions: inout Set<CXFOmission>) -> CXFImportedLogin? {
        var kept: [String] = []
        for origin in origins.compactMap(limits.canonicalOrigin) where !kept.contains(origin) { kept.append(origin) }
        guard let first = kept.first else {
            omissions.insert(.noWebsite)
            return nil
        }
        if kept.count > limits.maximumOrigins {
            omissions.insert(.extraWebsites)
            kept = Array(kept.prefix(limits.maximumOrigins))
        }
        if let notes, notes.count > limits.maximumNotesLength { omissions.insert(.longNotes) }
        return CXFImportedLogin(
            itemID: itemID, title: title, origin: first, additionalOrigins: Array(kept.dropFirst()),
            username: username.trimmingCharacters(in: .whitespacesAndNewlines), password: password, totp: totp,
            notes: notes.map { String($0.prefix(limits.maximumNotesLength)) }, createdAt: createdAt,
            lastModifiedAt: lastModifiedAt)
    }
}
