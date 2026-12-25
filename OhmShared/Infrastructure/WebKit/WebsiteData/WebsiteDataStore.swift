import Foundation
import WebKit

@MainActor
enum BrowserWebsiteDataStore {
    // MARK: - Static Variables

    private static let cacheTypes: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache]

    private static let kinds: [String: WebsiteDataKind] = [
        WKWebsiteDataTypeCookies: .cookies, WKWebsiteDataTypeDiskCache: .cache,
        WKWebsiteDataTypeMemoryCache: .cache, WKWebsiteDataTypeFetchCache: .storage,
        WKWebsiteDataTypeSessionStorage: .storage, WKWebsiteDataTypeLocalStorage: .storage,
        WKWebsiteDataTypeWebSQLDatabases: .storage, WKWebsiteDataTypeIndexedDBDatabases: .storage,
        WKWebsiteDataTypeServiceWorkerRegistrations: .storage, WKWebsiteDataTypeFileSystem: .storage,
        WKWebsiteDataTypeMediaKeys: .storage, WKWebsiteDataTypeHashSalt: .storage,
    ]

    /// Private cookie property naming the top-level partition site (`scheme://site`) for CHIPS cookies.
    private nonisolated static let storagePartitionKey = HTTPCookiePropertyKey("StoragePartition")
    /// Private WebKit selector used to flush `Cookies.binarycookies` atomically before quit or backgrounding.
    private static let flushCookiesSelector = NSSelectorFromString("_flushCookiesToDiskWithCompletionHandler:")

    private static let categoryTypes: [BrowsingDataCategory: Set<String>] = [
        .history: [], .siteData: WKWebsiteDataStore.allWebsiteDataTypes().subtracting(cacheTypes), .cache: cacheTypes,
    ]

    // MARK: - Actions - Stores

    static func launchScoped(
        forProfile profileID: UUID, environment: BrowserLaunchEnvironment = .current
    ) -> WKWebsiteDataStore {
        environment.usesEphemeralProfileStorage
            ? .nonPersistent() : persistent(forProfile: profileID, environment: environment)
    }

    static func persistent(
        forProfile profileID: UUID, environment: BrowserLaunchEnvironment = .current
    ) -> WKWebsiteDataStore {
        WKWebsiteDataStore(forIdentifier: environment.websiteDataStoreIdentifier(forProfileID: profileID))
    }

    /// Returns `dataStore` plus the legacy extension cookie store when that store still exists on disk.
    private static func storesClearing(_ dataStore: WKWebsiteDataStore) async -> [WKWebsiteDataStore] {
        guard let identifier = dataStore.identifier else { return [dataStore] }
        let hostedID = BrowserLegacyExtensionWebsiteDataStore.identifier(forProfileID: identifier)
        let hasHosted = await WKWebsiteDataStore.allDataStoreIdentifiers.contains(hostedID)
        return hasHosted ? [dataStore, WKWebsiteDataStore(forIdentifier: hostedID)] : [dataStore]
    }

    // MARK: - Actions - Clearing

    /// Clears `categories` for `hosts` in `dataStore` by registrable domain; returns whether removed cookies are gone.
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
        let records = await dataRecords(ofTypes: dataTypes, in: dataStore).filter { r in
            hosts.contains { matchesDataRecord(displayName: r.displayName, host: $0) }
        }
        // Include each matching record's registrable domain so subdomain and partitioned cookies go with it.
        let sites = (hosts + records.map(\.displayName)).map(normalizedHost).filter { !$0.isEmpty }
        let cookieStore = dataStore.httpCookieStore
        let removed =
            dataTypes.contains(WKWebsiteDataTypeCookies)
            ? await allCookies(in: cookieStore).filter {
                matchesRemovalSite($0.domain, partition: partitionHost(from: $0), sites: sites)
            } : []
        for cookie in removed {
            await withCheckedContinuation { c in cookieStore.delete(cookie) { c.resume() } }
        }
        if !records.isEmpty {
            await withCheckedContinuation { c in dataStore.removeData(ofTypes: dataTypes, for: records) { c.resume() } }
        }
        guard !removed.isEmpty else { return true }
        let remaining = Set(await allCookies(in: cookieStore).map(CookieIdentity.init))
        return removed.allSatisfy { !remaining.contains(CookieIdentity($0)) }
    }

    static func clear(_ categories: [BrowsingDataCategory], since: Date?, in dataStore: WKWebsiteDataStore) async {
        let dataTypes = types(of: categories)
        guard !dataTypes.isEmpty else { return }
        for store in await storesClearing(dataStore) {
            await withCheckedContinuation { continuation in
                store.removeData(ofTypes: dataTypes, modifiedSince: since ?? .distantPast) { continuation.resume() }
            }
        }
    }

    private static func types(of categories: [BrowsingDataCategory]) -> Set<String> {
        categories.reduce(into: Set<String>()) { $0.formUnion(categoryTypes[$1] ?? []) }
    }

    // MARK: - Actions - Listing

    static func storedSites(in dataStore: WKWebsiteDataStore) async -> [StoredSite] {
        await dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), in: dataStore).compactMap { record in
            let kept = Set(record.dataTypes.compactMap { kinds[$0] })
            guard !kept.isEmpty else { return nil }
            return StoredSite(site: record.displayName, kinds: WebsiteDataKind.all.filter(kept.contains))
        }
    }

    // MARK: - Actions - Cookies

    /// Returns cookies for `host`'s registrable site, those partitioned under it, and matching `signInHosts`.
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
                if let partition = partitionHost(from: cookie) {
                    partition == site || isSubdomain(partition, of: site)
                } else {
                    domain == site || isSubdomain(domain, of: site)
                        || signInHosts.contains {
                            domain == $0 || cookie.domain.hasPrefix(".") && isSubdomain($0, of: domain)
                        }
                }
            return isKept ? SiteCookie(cookie, partition: partitionValue(of: cookie)) : nil
        }
    }

    /// Writes `cookies` into `dataStore`, replacing matching entries, and invokes `done` on the main actor.
    static func keep(_ cookies: [SiteCookie], in dataStore: WKWebsiteDataStore, done: @escaping @MainActor () -> Void) {
        let group = DispatchGroup()
        for cookie in cookies {
            guard let kept = cookie.httpCookie(partitionKey: storagePartitionKey) else { continue }
            group.enter()
            dataStore.httpCookieStore.setCookie(kept) { group.leave() }
        }
        group.notify(queue: .main) { MainActor.assumeIsolated(done) }
    }

    /// Flushes persistent cookies atomically to disk before quit or backgrounding.
    static func flushCookies(in dataStore: WKWebsiteDataStore) async {
        let cookieStore = dataStore.httpCookieStore
        guard cookieStore.responds(to: flushCookiesSelector),
            let imp = class_getMethodImplementation(type(of: cookieStore), flushCookiesSelector)
        else {
            _ = await allCookies(in: cookieStore)
            return
        }
        typealias FlushFn = @convention(c) (AnyObject, Selector, @escaping @convention(block) () -> Void) -> Void
        await withCheckedContinuation { continuation in
            unsafeBitCast(imp, to: FlushFn.self)(cookieStore, flushCookiesSelector) { continuation.resume() }
        }
    }

    /// Session-only cookies held only in memory and omitted from `Cookies.binarycookies`.
    static func sessionCookies(in dataStore: WKWebsiteDataStore) async -> [SiteCookie] {
        await allCookies(in: dataStore.httpCookieStore).compactMap { cookie in
            guard cookie.isSessionOnly, cookie.expiresDate == nil else { return nil }
            return SiteCookie(cookie, partition: partitionValue(of: cookie))
        }
    }

    /// Restores session cookies whose slot is absent in `dataStore` so fresher values win.
    static func restoreSessionCookies(_ cookies: [SiteCookie], into dataStore: WKWebsiteDataStore) async {
        guard !cookies.isEmpty else { return }
        let existing = Set(await allCookies(in: dataStore.httpCookieStore).map(SessionCookieKey.init))
        let missing = cookies.filter { !existing.contains(SessionCookieKey($0)) }
        guard !missing.isEmpty else { return }
        await withCheckedContinuation { continuation in keep(missing, in: dataStore) { continuation.resume() } }
    }

    /// Whether `cookie` belongs to any host in `hosts` for site-data removal.
    nonisolated static func matchesCookieForRemoval(_ cookie: SiteCookie, hosts: [String]) -> Bool {
        let sites = hosts.map(normalizedHost).filter { !$0.isEmpty }
        guard !sites.isEmpty else { return false }
        let domain = cookie.hostOnly ? cookie.domain : ".\(cookie.domain)"
        return matchesRemovalSite(domain, partition: partitionHost(from: cookie.partition), sites: sites)
    }

    // MARK: - Actions - Matching

    /// Whether a data record `displayName` matches `host`, its parent, or a subdomain.
    nonisolated static func matchesDataRecord(displayName: String, host: String) -> Bool {
        let (record, host) = (normalizedHost(displayName), normalizedHost(host))
        return !record.isEmpty && !host.isEmpty
            && (record == host || host.hasSuffix(".\(record)") || record.hasSuffix(".\(host)"))
    }

    /// Includes parent domains for deletion; this is not request eligibility matching.
    nonisolated static func includesCookieDomainForRemoval(_ domain: String, host: String) -> Bool {
        let (domain, host) = (normalizedHost(domain), normalizedHost(host))
        return !domain.isEmpty && !host.isEmpty && (domain == host || host.hasSuffix(".\(domain)"))
    }

    private nonisolated static func matchesRemovalSite(_ domain: String, partition: String?, sites: [String]) -> Bool {
        sites.contains { site in
            includesCookieDomainForRemoval(domain, host: site) || isSubdomain(domain, of: site)
                || partition.map { $0 == site || isSubdomain($0, of: site) } == true
        }
    }

    private nonisolated static func partitionHost(from cookie: HTTPCookie) -> String? {
        partitionHost(from: partitionValue(of: cookie))
    }

    private nonisolated static func partitionHost(from raw: String?) -> String? {
        guard let raw, let host = URL(string: raw)?.host(), !host.isEmpty else { return nil }
        return normalizedHost(host)
    }

    private nonisolated static func isSubdomain(_ domain: String, of site: String) -> Bool {
        let site = normalizedHost(site)
        return !site.isEmpty && normalizedHost(domain).hasSuffix(".\(site)")
    }

    fileprivate nonisolated static func normalizedHost(_ value: String) -> String {
        value.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }

    fileprivate nonisolated static func partitionValue(of cookie: HTTPCookie) -> String? {
        cookie.properties?[storagePartitionKey] as? String
    }

    // MARK: - Actions - WebKit

    private static func allCookies(in cookieStore: WKHTTPCookieStore) async -> [HTTPCookie] {
        await withCheckedContinuation { continuation in
            cookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
    }

    private static func dataRecords(
        ofTypes dataTypes: Set<String>, in dataStore: WKWebsiteDataStore
    ) async -> [WKWebsiteDataRecord] {
        await withCheckedContinuation { continuation in
            dataStore.fetchDataRecords(ofTypes: dataTypes) { continuation.resume(returning: $0) }
        }
    }
}

/// Identifies a cookie including value so surviving deletions are distinguished from re-set cookies.
private struct CookieIdentity: Hashable {
    let name: String
    let domain: String
    let path: String
    let value: String

    init(_ cookie: HTTPCookie) {
        (name, domain, path, value) = (cookie.name, cookie.domain.lowercased(), cookie.path, cookie.value)
    }
}

/// Identifies a cookie slot without value so restored session cookies never overwrite existing ones.
private struct SessionCookieKey: Hashable {
    let name: String
    let domain: String
    let path: String
    let partition: String

    init(_ cookie: HTTPCookie) {
        self.init(
            name: cookie.name, domain: cookie.domain, path: cookie.path,
            partition: BrowserWebsiteDataStore.partitionValue(of: cookie))
    }

    init(_ cookie: SiteCookie) {
        self.init(name: cookie.name, domain: cookie.domain, path: cookie.path, partition: cookie.partition)
    }

    private init(name: String, domain: String, path: String, partition: String?) {
        (self.name, self.path) = (name, path)
        self.domain = BrowserWebsiteDataStore.normalizedHost(domain)
        self.partition = partition?.lowercased() ?? ""
    }
}

extension SiteCookie {
    private static let httpOnlyKey = HTTPCookiePropertyKey("HttpOnly")
    private static let sameSitePolicies: [(CookieSameSite, String)] = [
        (.lax, HTTPCookieStringPolicy.sameSiteLax.rawValue),
        (.strict, HTTPCookieStringPolicy.sameSiteStrict.rawValue), (.none, "none"),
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
            sameSite: policy.flatMap { Self.sameSiteByPolicy[$0] } ?? .unspecified, partition: partition)
    }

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
