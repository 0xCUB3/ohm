import Foundation
import WebKit

/// One extension WebKit runs in a profile, as it is kept between launches.
/// The profile's list of extensions, their order and what the person chose are
/// the core's; this is what WebKit was last told, and what it needs to run.
struct WebKitExtensionRecord: Codable, Equatable, Identifiable {
    let id: String
    var name: String
    var version: String
    var summary: String
    var enabled = true
    var pinned = true
    /// What the person let it use, when they added it and since. With
    /// `onlyOnSites`, `sites` holds no more than the websites they allowed.
    var permissions: Set<String>
    var sites: Set<String>
    var onlyOnSites: Bool?
    /// Whether it asks for websites at all, which `sites` can't say once the
    /// person allows none.
    var asksForSites: Bool?
    /// Whether it was added while no page used the profile and never started.
    var isNew: Bool?
    /// Its settings page, once WebKit ran it.
    var options: String?
    /// Its file in the shared packages folder. An earlier release kept each
    /// profile's own copy, which has none.
    var package: String?
}

extension WebKitExtensionRecord {
    // MARK: - Variables

    /// Where the person lets it use websites, as every engine is told.
    var siteAccess: ExtensionSiteAccess? {
        guard asksForSites ?? !sites.isEmpty else { return nil }
        guard onlyOnSites == true else { return ExtensionSiteAccess(onlyOnSites: false, sites: []) }
        return ExtensionSiteAccess(onlyOnSites: true, sites: Set(sites.compactMap(Self.host(of:))).sorted())
    }

    // MARK: - Actions - Sites

    /// The match pattern for `site`, a host or `*.` and a domain.
    static func pattern(for site: String) -> String { "*://\(site)/*" }

    private static func host(of pattern: String) -> String? {
        pattern.split(separator: "/", omittingEmptySubsequences: true).dropFirst().first.map(String.init)
    }
}

@available(macOS 15.4, *)
extension WebKitExtensionRecord {
    // MARK: - Initializers

    @MainActor
    init(id: String, granting web: WKWebExtension, onlyOnSites: Bool = false, package: String? = nil) {
        self.init(
            id: id, name: web.displayName ?? id, version: web.version ?? "", summary: web.displayDescription ?? "",
            permissions: Set(web.requestedPermissions.map(\.rawValue)),
            sites: onlyOnSites ? [] : Set(web.allRequestedMatchPatterns.map(\.string)),
            onlyOnSites: onlyOnSites, asksForSites: !web.allRequestedMatchPatterns.isEmpty, package: package)
    }

    // MARK: - Actions - Updating

    /// This record once the person's extension became `web`, from `package`.
    @MainActor
    func updated(to web: WKWebExtension, package: String) -> Self {
        var next = self
        next.name = web.displayName ?? id
        next.version = web.version ?? version
        next.summary = web.displayDescription ?? summary
        next.package = package
        return next
    }

    /// Whether `web` asks for no more than the person already gave, so it can
    /// take this version's place without asking them.
    @MainActor
    func covers(_ web: WKWebExtension) -> Bool {
        guard web.requestedPermissions.allSatisfy({ permissions.contains($0.rawValue) }) else { return false }
        let held = sites.compactMap { try? WKWebExtension.MatchPattern(string: $0) }
        return onlyOnSites == true && asksForSites == true
            || web.allRequestedMatchPatterns.allSatisfy { asked in held.contains { $0.matches(asked) } }
    }

    // MARK: - Actions - Access

    /// Gives `context` exactly what the person allowed. WebKit runs a script
    /// once for each site granted that a page matches, so a site a broader one
    /// covers is left out.
    @MainActor
    func grant(to context: WKWebExtensionContext) {
        for permission in permissions {
            context.setPermissionStatus(.grantedExplicitly, for: WKWebExtension.Permission(rawValue: permission))
        }
        let patterns = sites.compactMap { try? WKWebExtension.MatchPattern(string: $0) }
        var granted: [WKWebExtension.MatchPattern] = []
        for pattern in patterns.sorted(by: { ($0.breadth, $0.string) < ($1.breadth, $1.string) })
        where !granted.contains(where: { $0.matches(pattern) }) {
            granted.append(pattern)
            context.setPermissionStatus(.grantedExplicitly, for: pattern)
        }
    }
}

@available(macOS 15.4, *)
extension WKWebExtension {
    // MARK: - Actions - Access

    /// What `record` lets its extension do, in the words the person reads.
    static func descriptions(of record: WebKitExtensionRecord) -> [String] {
        descriptions(
            permissions: Set(record.permissions.map(Permission.init(rawValue:))),
            sites: Set(record.sites.compactMap { try? MatchPattern(string: $0) }))
    }

    /// What the extension may do once added, in the words the person reads.
    var accessDescriptions: [String] {
        Self.descriptions(permissions: requestedPermissions, sites: allRequestedMatchPatterns)
    }

    static func descriptions(permissions: Set<Permission>, sites: Set<MatchPattern>) -> [String] {
        var lines: [String] = []
        if sites.contains(where: \.matchesAllHosts) {
            lines.append(String(localized: "Read and change your data on all websites"))
        } else if !sites.isEmpty {
            let hosts = Set(sites.compactMap(\.host).map { $0.replacingOccurrences(of: "*.", with: "") }).sorted()
            lines.append(String(localized: "Read and change your data on \(hosts.formatted(.list(type: .and)))"))
        }
        #if os(macOS)
            let nativeMessaging = String(localized: "Communicate with other apps on this Mac")
        #else
            let nativeMessaging = String(localized: "Communicate with other apps on this device")
        #endif
        let known: [(Permission, String)] = [
            (.tabs, String(localized: "Read your browsing history")),
            (.webNavigation, String(localized: "Read your browsing history")),
            (.cookies, String(localized: "Read and change cookies on the sites it can use")),
            (.webRequest, String(localized: "See the requests those sites make")),
            (.declarativeNetRequest, String(localized: "Block content on any page")),
            (.clipboardWrite, String(localized: "Change what you copy and paste")),
            (.nativeMessaging, nativeMessaging),
        ]
        for (permission, line) in known where permissions.contains(permission) && !lines.contains(line) {
            lines.append(line)
        }
        return lines
    }
}

@available(macOS 15.4, *)
extension WKWebExtension.MatchPattern {
    // MARK: - Variables

    /// Orders every site before a domain with its subdomains, and that before
    /// a single host. WebKit says a single host matches its whole domain.
    fileprivate var breadth: Int {
        matchesAllHosts ? 0 : host?.hasPrefix("*.") == true ? 1 : 2
    }
}
