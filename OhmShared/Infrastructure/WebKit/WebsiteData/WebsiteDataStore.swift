import Foundation
import WebKit

@MainActor
enum BrowserWebsiteDataStore {
    // MARK: - Static Variables

    /// The data types WebKit keeps to load sites faster, which clearing the
    /// cache removes and clearing site data leaves.
    private static let cacheTypes: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache]

    /// What WebKit's types are, as the website data list names them. A type
    /// that is not a site's own data, such as Screen Time's, names nothing.
    private static let kinds: [String: WebsiteDataKind] = [
        WKWebsiteDataTypeCookies: .cookies,
        WKWebsiteDataTypeDiskCache: .cache,
        WKWebsiteDataTypeMemoryCache: .cache,
        WKWebsiteDataTypeFetchCache: .storage,
        WKWebsiteDataTypeSessionStorage: .storage,
        WKWebsiteDataTypeLocalStorage: .storage,
        WKWebsiteDataTypeWebSQLDatabases: .storage,
        WKWebsiteDataTypeIndexedDBDatabases: .storage,
        WKWebsiteDataTypeServiceWorkerRegistrations: .storage,
        WKWebsiteDataTypeFileSystem: .storage,
        WKWebsiteDataTypeMediaKeys: .storage,
        WKWebsiteDataTypeHashSalt: .storage,
    ]

    /// Where a cookie's properties name the top-level site it is partitioned
    /// under, as `scheme://site`, for one a third party set while embedded in
    /// that site. WebKit has no public constant for it; a cookie without it is
    /// partitioned under no site.
    private static let storagePartitionKey = HTTPCookiePropertyKey("StoragePartition")
    /// WebKit's private cookie-store flush selector, used to commit
    /// `Cookies.binarycookies` atomically before quit or backgrounding.
    private static let flushCookiesSelector = NSSelectorFromString("_flushCookiesToDiskWithCompletionHandler:")

    /// The data types each category of browsing data covers in WebKit, which
    /// keeps no record of visits.
    private static let categoryTypes: [BrowsingDataCategory: Set<String>] = [
        .history: [],
        .siteData: WKWebsiteDataStore.allWebsiteDataTypes().subtracting(cacheTypes),
        .cache: cacheTypes,
    ]

    // MARK: - Actions - Stores

    static func launchScoped(
        forProfile profileID: UUID,
        environment: BrowserLaunchEnvironment = .current
    ) -> WKWebsiteDataStore {
        guard
            !environment.usesEphemeralProfileStorage
        else {
            return .nonPersistent()
        }
        return persistent(forProfile: profileID, environment: environment)
    }

    /// The profile's persistent store, which a named isolated launch keeps
    /// apart from the installed app's.
    static func persistent(
        forProfile profileID: UUID,
        environment: BrowserLaunchEnvironment = .current
    ) -> WKWebsiteDataStore {
        WKWebsiteDataStore(forIdentifier: environment.websiteDataStoreIdentifier(forProfileID: profileID))
    }

    /// `dataStore` and, for one on disk, the obsolete store that copied its
    /// cookies for extensions, when that one still exists.
    private static func storesClearing(_ dataStore: WKWebsiteDataStore) async -> [WKWebsiteDataStore] {
        guard let identifier = dataStore.identifier else { return [dataStore] }
        let hostedID = BrowserLegacyExtensionWebsiteDataStore.identifier(forProfileID: identifier)
        guard await WKWebsiteDataStore.allDataStoreIdentifiers.contains(hostedID) else { return [dataStore] }
        return [dataStore, WKWebsiteDataStore(forIdentifier: hostedID)]
    }

    // MARK: - Actions - Clearing

    /// Clears what the sites of `hosts` keep in `dataStore` in `categories`:
    /// their cookies, storage and service workers, their cache, or both, by
    /// the registrable domain WebKit groups them under. Answers whether the
    /// cookies it removed are gone; WebKit reports nothing about the rest.
    static func clearSites(
        _ hosts: [String], _ categories: [BrowsingDataCategory], in dataStore: WKWebsiteDataStore
    ) async -> Bool {
        let hosts = hosts.map(normalizedHost).filter { !$0.isEmpty }
        let dataTypes = types(of: categories)
        guard !hosts.isEmpty, !dataTypes.isEmpty else { return false }
        var cleared = true
        for store in await storesClearing(dataStore) {
            cleared = await clearSites(hosts, dataTypes, inStore: store) && cleared
        }
        return cleared
    }

    private static func clearSites(_ hosts: [String], _ dataTypes: Set<String>, inStore dataStore: WKWebsiteDataStore)
        async -> Bool
    {
        let records = await dataRecords(ofTypes: dataTypes, in: dataStore).filter { record in
            hosts.contains { matchesDataRecord(displayName: record.displayName, host: $0) }
        }
        // A record names the registrable domain, so its subdomains' cookies
        // go with it, beside the cookies each host and its parents set, and
        // those third parties set while embedded in one of them.
        let sites = hosts + records.map(\.displayName)
        let cookieStore = dataStore.httpCookieStore
        let removed =
            dataTypes.contains(WKWebsiteDataTypeCookies)
            ? await allCookies(in: cookieStore).filter { cookie in
                let partition = partitionHost(of: cookie)
                return sites.contains { site in
                    includesCookieDomainForRemoval(cookie.domain, host: site) || isSubdomain(cookie.domain, of: site)
                        || partition.map { $0 == normalizedHost(site) || isSubdomain($0, of: site) } == true
                }
            } : []
        for cookie in removed { await delete(cookie, from: cookieStore) }
        if !records.isEmpty { await removeData(ofTypes: dataTypes, for: records, in: dataStore) }
        guard !removed.isEmpty else { return true }
        let remaining = Set(await allCookies(in: cookieStore).map(CookieIdentity.init))
        return removed.allSatisfy { !remaining.contains(CookieIdentity($0)) }
    }

    /// Clears what changed in `dataStore` since `since`, or ever when it is
    /// nil, in `categories`. WebKit hosts no extensions, so all of it is web data.
    static func clear(_ categories: [BrowsingDataCategory], since: Date?, in dataStore: WKWebsiteDataStore) async {
        let dataTypes = types(of: categories)
        guard !dataTypes.isEmpty else { return }
        for store in await storesClearing(dataStore) {
            await withCheckedContinuation { continuation in
                store.removeData(ofTypes: dataTypes, modifiedSince: since ?? .distantPast) { continuation.resume() }
            }
        }
    }

    /// The WebKit data types `categories` cover.
    private static func types(of categories: [BrowsingDataCategory]) -> Set<String> {
        categories.reduce(into: Set<String>()) { $0.formUnion(categoryTypes[$1] ?? []) }
    }

    // MARK: - Actions - Listing

    /// The sites that keep data in `dataStore`, by the registrable domain
    /// WebKit groups them under, with the kinds each keeps.
    static func storedSites(in dataStore: WKWebsiteDataStore) async -> [StoredSite] {
        await dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), in: dataStore).compactMap { record in
            let kept = Set(record.dataTypes.compactMap { kinds[$0] })
            guard !kept.isEmpty else { return nil }
            return StoredSite(site: record.displayName, kinds: WebsiteDataKind.all.filter(kept.contains))
        }
    }

    // MARK: - Actions - Cookies

    /// The cookies `dataStore` keeps for the site of `host`, the registrable
    /// domain WebKit groups it under, with those third parties set partitioned
    /// under it, and the unpartitioned ones a request to one of `signInHosts`
    /// would carry. No other cookie leaves the store.
    static func siteCookies(
        of host: String, signingInAt signInHosts: [String], in dataStore: WKWebsiteDataStore
    ) async -> [SiteCookie] {
        let host = normalizedHost(host)
        let site =
            await dataRecords(ofTypes: [WKWebsiteDataTypeCookies], in: dataStore)
            .map { normalizedHost($0.displayName) }
            .first { host == $0 || isSubdomain(host, of: $0) } ?? host
        return await allCookies(in: dataStore.httpCookieStore).compactMap { cookie in
            let domain = normalizedHost(cookie.domain)
            let isKept =
                if let partition = partitionHost(of: cookie) {
                    partition == site || isSubdomain(partition, of: site)
                } else {
                    domain == site || isSubdomain(domain, of: site)
                        || signInHosts.contains {
                            domain == $0 || cookie.domain.hasPrefix(".") && isSubdomain($0, of: domain)
                        }
                }
            return isKept ? SiteCookie(cookie, partition: cookie.properties?[storagePartitionKey] as? String) : nil
        }
    }

    /// Keeps `cookies` in `dataStore`, each in place of the same one it has,
    /// then calls `done`. WebKit takes them all in this turn, so data cleared
    /// from then on includes them.
    static func keep(_ cookies: [SiteCookie], in dataStore: WKWebsiteDataStore, done: @escaping @MainActor () -> Void) {
        let group = DispatchGroup()
        for cookie in cookies {
            guard let kept = cookie.httpCookie(partitionKey: storagePartitionKey) else { continue }
            group.enter()
            dataStore.httpCookieStore.setCookie(kept) { group.leave() }
        }
        group.notify(queue: .main) { MainActor.assumeIsolated(done) }
    }

    /// Flushes `dataStore`'s persistent cookies atomically to disk before quit
    /// or backgrounding so WebKit's networking process does not leave a partial
    /// write or drop recent logins and token rotations.
    static func flushCookies(in dataStore: WKWebsiteDataStore) async {
        let cookieStore = dataStore.httpCookieStore
        if cookieStore.responds(to: flushCookiesSelector),
            let imp = class_getMethodImplementation(type(of: cookieStore), flushCookiesSelector)
        {
            typealias FlushFn = @convention(c) (AnyObject, Selector, @escaping @convention(block) () -> Void) -> Void
            let flush = unsafeBitCast(imp, to: FlushFn.self)
            await withCheckedContinuation { continuation in
                flush(cookieStore, flushCookiesSelector) {
                    continuation.resume()
                }
            }
            return
        }
        _ = await allCookies(in: cookieStore)
    }

    /// The session-only cookies currently in `dataStore`, which WebKit keeps
    /// only in memory and omits from `Cookies.binarycookies`.
    static func sessionCookies(in dataStore: WKWebsiteDataStore) async -> [SiteCookie] {
        await allCookies(in: dataStore.httpCookieStore).compactMap { cookie in
            guard cookie.isSessionOnly, cookie.expiresDate == nil else { return nil }
            return SiteCookie(cookie, partition: cookie.properties?[storagePartitionKey] as? String)
        }
    }

    /// Restores saved session cookies into `dataStore`, skipping any cookie
    /// whose identity already exists in `dataStore` so fresher values win.
    static func restoreSessionCookies(_ cookies: [SiteCookie], into dataStore: WKWebsiteDataStore) async {
        guard !cookies.isEmpty else { return }
        let cookieStore = dataStore.httpCookieStore
        let existing = Set(await allCookies(in: cookieStore).map(SessionCookieKey.init))
        let missing = cookies.filter { !existing.contains(SessionCookieKey($0)) }
        guard !missing.isEmpty else { return }
        await withCheckedContinuation { continuation in
            keep(missing, in: dataStore) { continuation.resume() }
        }
    }

    /// Whether `cookie` belongs to any host in `hosts` for site-data removal.
    nonisolated static func matchesCookieForRemoval(_ cookie: SiteCookie, hosts: [String]) -> Bool {
        let sites = hosts.map(normalizedHost).filter { !$0.isEmpty }
        guard !sites.isEmpty else { return false }
        let domain = cookie.hostOnly ? cookie.domain : ".\(cookie.domain)"
        let partition = cookie.partition.flatMap { URL(string: $0)?.host() }.map(normalizedHost)
        return sites.contains { site in
            includesCookieDomainForRemoval(domain, host: site) || isSubdomain(domain, of: site)
                || partition.map { $0 == site || isSubdomain($0, of: site) } == true
        }
    }

    // MARK: - Actions - Matching

    /// Whether a website data record named `displayName` belongs to `host`:
    /// the host itself, a parent of it, or a subdomain of it.
    nonisolated static func matchesDataRecord(displayName: String, host: String) -> Bool {
        let record = normalizedHost(displayName)
        let host = normalizedHost(host)
        guard !record.isEmpty, !host.isEmpty else { return false }
        return record == host
            || host.hasSuffix(".\(record)")
            || record.hasSuffix(".\(host)")
    }

    /// Site-data deletion intentionally includes parent domains. This is not
    /// request eligibility: it does not model host-only, Secure, path or SameSite.
    nonisolated static func includesCookieDomainForRemoval(_ domain: String, host: String) -> Bool {
        let domain = normalizedHost(domain)
        let host = normalizedHost(host)
        guard !domain.isEmpty, !host.isEmpty else { return false }
        return domain == host || host.hasSuffix(".\(domain)")
    }

    /// The host of the top-level site `cookie` is partitioned under, or nil
    /// for a cookie that is not partitioned.
    private static func partitionHost(of cookie: HTTPCookie) -> String? {
        guard let partition = cookie.properties?[storagePartitionKey] as? String,
            let host = URL(string: partition)?.host(), !host.isEmpty
        else { return nil }
        return normalizedHost(host)
    }

    /// Whether a cookie set on `domain` belongs to a subdomain of `site`.
    private nonisolated static func isSubdomain(_ domain: String, of site: String) -> Bool {
        let domain = normalizedHost(domain)
        let site = normalizedHost(site)
        return !site.isEmpty && domain.hasSuffix(".\(site)")
    }

    private nonisolated static func normalizedHost(_ value: String) -> String {
        value.lowercased().trimmingCharacters(
            in: CharacterSet(charactersIn: ".")
        )
    }

    // MARK: - Actions - WebKit

    private static func allCookies(
        in cookieStore: WKHTTPCookieStore
    ) async -> [HTTPCookie] {
        await withCheckedContinuation { continuation in
            cookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
    }

    private static func delete(
        _ cookie: HTTPCookie,
        from cookieStore: WKHTTPCookieStore
    ) async {
        await withCheckedContinuation { continuation in
            cookieStore.delete(cookie) { continuation.resume() }
        }
    }

    private static func dataRecords(
        ofTypes dataTypes: Set<String>,
        in dataStore: WKWebsiteDataStore
    ) async -> [WKWebsiteDataRecord] {
        await withCheckedContinuation { continuation in
            dataStore.fetchDataRecords(ofTypes: dataTypes) {
                continuation.resume(returning: $0)
            }
        }
    }

    private static func removeData(
        ofTypes dataTypes: Set<String>,
        for records: [WKWebsiteDataRecord],
        in dataStore: WKWebsiteDataStore
    ) async {
        await withCheckedContinuation { continuation in
            dataStore.removeData(ofTypes: dataTypes, for: records) {
                continuation.resume()
            }
        }
    }
}

/// One cookie as a store keeps it, so a cookie that survived its deletion is
/// told apart from one a page set again since.
private struct CookieIdentity: Hashable {
    let name: String
    let domain: String
    let path: String
    let value: String

    init(_ cookie: HTTPCookie) {
        name = cookie.name
        domain = cookie.domain.lowercased()
        path = cookie.path
        value = cookie.value
    }
}

/// Identifies a cookie slot regardless of value so restored session cookies
/// never overwrite a cookie already present in WebKit's store.
private struct SessionCookieKey: Hashable {
    let name: String
    let domain: String
    let path: String
    let partition: String

    init(_ cookie: HTTPCookie) {
        name = cookie.name
        domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        path = cookie.path
        partition = (cookie.properties?[HTTPCookiePropertyKey("StoragePartition")] as? String)?.lowercased() ?? ""
    }

    init(_ cookie: SiteCookie) {
        name = cookie.name
        domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        path = cookie.path
        partition = cookie.partition?.lowercased() ?? ""
    }
}

extension SiteCookie {
    /// Foundation has a property for this one but no name for it.
    private static let httpOnlyKey = HTTPCookiePropertyKey("HttpOnly")
    /// How WebKit names the policies of `sameSitePolicy`, which Foundation
    /// names only two of. WebKit reads a cookie whose site set none as "none".
    private static let sameSitePolicies: [(CookieSameSite, String)] = [
        (.lax, HTTPCookieStringPolicy.sameSiteLax.rawValue), (.strict, HTTPCookieStringPolicy.sameSiteStrict.rawValue),
        (.none, "none"),
    ]
    private static let sameSiteByPolicy = Dictionary(
        uniqueKeysWithValues: sameSitePolicies.map { ($0.1.lowercased(), $0.0) })

    fileprivate init(_ cookie: HTTPCookie, partition: String?) {
        let policy = cookie.sameSitePolicy?.rawValue.lowercased()
        self.init(
            name: cookie.name, value: cookie.value,
            domain: cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")),
            hostOnly: !cookie.domain.hasPrefix("."), path: cookie.path, expires: cookie.expiresDate,
            secure: cookie.isSecure, httpOnly: cookie.isHTTPOnly,
            sameSite: policy.flatMap { Self.sameSiteByPolicy[$0] } ?? .unspecified,
            partition: partition)
    }

    /// The cookie as WebKit keeps it, or nil for one it cannot.
    fileprivate func httpCookie(partitionKey: HTTPCookiePropertyKey) -> HTTPCookie? {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: name, .value: value, .domain: hostOnly ? domain : ".\(domain)", .path: path,
        ]
        properties[.expires] = expires
        if secure { properties[.secure] = "TRUE" }
        if httpOnly { properties[Self.httpOnlyKey] = "TRUE" }
        properties[.sameSitePolicy] = Self.sameSitePolicies.first { $0.0 == sameSite }?.1
        properties[partitionKey] = partition
        return HTTPCookie(properties: properties)
    }
}
