import Foundation
import WebKit

/// One extension a profile has, as it is kept between launches. The order of
/// a profile's records is the order its toolbar icons show in.
struct WebKitExtensionRecord: Codable, Equatable, Identifiable {
    let id: String
    var name: String
    var version: String
    var summary: String
    var enabled = true
    var pinned = true
    /// What the person let it use, when they added it and since.
    var permissions: Set<String>
    var sites: Set<String>
}

@available(macOS 15.4, *)
extension WebKitExtensionRecord {
    // MARK: - Initializers

    @MainActor
    init(id: String, granting web: WKWebExtension) {
        self.init(
            id: id, name: web.displayName ?? id, version: web.displayVersion ?? web.version ?? "",
            summary: web.displayDescription ?? "",
            permissions: Set(web.requestedPermissions.map(\.rawValue)),
            sites: Set(web.allRequestedMatchPatterns.map(\.string)))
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
        let known: [(Permission, String)] = [
            (.tabs, String(localized: "Read your browsing history")),
            (.webNavigation, String(localized: "Read your browsing history")),
            (.cookies, String(localized: "Read and change cookies on the sites it can use")),
            (.webRequest, String(localized: "See the requests those sites make")),
            (.declarativeNetRequest, String(localized: "Block content on any page")),
            (.clipboardWrite, String(localized: "Change what you copy and paste")),
            (.nativeMessaging, String(localized: "Communicate with other apps on this Mac")),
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
