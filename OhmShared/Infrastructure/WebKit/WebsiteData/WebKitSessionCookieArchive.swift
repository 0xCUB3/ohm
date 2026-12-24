import Foundation

/// Persists WebKit session-only cookies (such as YouTube's `wide=1` theater
/// mode flag) per persistent profile across app restarts, and clears them
/// whenever site data or a profile is erased. Private and ephemeral launches
/// never read or write disk.
@MainActor
final class WebKitSessionCookieArchive {
    // MARK: - Types

    private enum StoredSameSite: String, Codable {
        case unspecified
        case none
        case lax
        case strict

        init(_ value: CookieSameSite) {
            switch value {
            case .unspecified: self = .unspecified
            case .none: self = .none
            case .lax: self = .lax
            case .strict: self = .strict
            }
        }

        var cookieSameSite: CookieSameSite {
            switch self {
            case .unspecified: .unspecified
            case .none: .none
            case .lax: .lax
            case .strict: .strict
            }
        }
    }

    private struct StoredCookie: Codable {
        let name: String
        let value: String
        let domain: String
        let hostOnly: Bool
        let path: String
        let secure: Bool
        let httpOnly: Bool
        let sameSite: StoredSameSite
        let partition: String?

        init(_ cookie: SiteCookie) {
            name = cookie.name
            value = cookie.value
            domain = cookie.domain
            hostOnly = cookie.hostOnly
            path = cookie.path
            secure = cookie.secure
            httpOnly = cookie.httpOnly
            sameSite = StoredSameSite(cookie.sameSite)
            partition = cookie.partition
        }

        var siteCookie: SiteCookie {
            SiteCookie(
                name: name, value: value, domain: domain, hostOnly: hostOnly, path: path, expires: nil,
                secure: secure, httpOnly: httpOnly, sameSite: sameSite.cookieSameSite, partition: partition)
        }
    }

    // MARK: - Variables

    private let directory: URL?
    private let storeIdentifier: (UUID) -> UUID
    private let fileManager: FileManager
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    // MARK: - Initializers

    init(
        directory: URL?,
        storeIdentifier: @escaping (UUID) -> UUID = { $0 },
        fileManager: FileManager = .default
    ) {
        self.directory = directory
        self.storeIdentifier = storeIdentifier
        self.fileManager = fileManager
    }

    convenience init(
        environment: BrowserLaunchEnvironment = .current,
        keepsProfilesInMemory: Bool
    ) {
        let base =
            keepsProfilesInMemory
            ? nil
            : (try? BrowserStore.sessionDirectory(for: environment))?
                .appendingPathComponent("SessionCookies", isDirectory: true)
        self.init(
            directory: base,
            storeIdentifier: { environment.websiteDataStoreIdentifier(forProfileID: $0) })
    }

    // MARK: - Actions

    func load(for profileID: UUID) -> [SiteCookie] {
        guard let url = fileURL(for: profileID),
            let data = try? Data(contentsOf: url),
            let stored = try? decoder.decode([StoredCookie].self, from: data)
        else { return [] }
        return stored.map(\.siteCookie)
    }

    func save(_ cookies: [SiteCookie], for profileID: UUID) {
        guard let directory, let url = fileURL(for: profileID) else { return }
        guard !cookies.isEmpty else {
            try? fileManager.removeItem(at: url)
            return
        }
        do {
            try fileManager.createDirectory(
                at: directory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            let data = try encoder.encode(cookies.map(StoredCookie.init))
            try data.write(to: url, options: .atomic)
            try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {}
    }

    func remove(for profileID: UUID) {
        guard let url = fileURL(for: profileID) else { return }
        try? fileManager.removeItem(at: url)
    }

    func removeSites(_ hosts: [String], for profileID: UUID) {
        let kept = load(for: profileID).filter { !BrowserWebsiteDataStore.matchesCookieForRemoval($0, hosts: hosts) }
        save(kept, for: profileID)
    }

    private func fileURL(for profileID: UUID) -> URL? {
        directory?.appendingPathComponent("\(storeIdentifier(profileID).uuidString.lowercased()).json")
    }
}
