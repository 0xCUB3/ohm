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

    /// Gives `context` exactly what the person allowed.
    @MainActor
    func grant(to context: WKWebExtensionContext) {
        for permission in permissions {
            context.setPermissionStatus(.grantedExplicitly, for: WKWebExtension.Permission(rawValue: permission))
        }
        for site in sites {
            guard let pattern = try? WKWebExtension.MatchPattern(string: site) else { continue }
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
