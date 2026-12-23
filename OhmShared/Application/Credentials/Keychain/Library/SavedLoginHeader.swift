import Foundation

/// What a stored login says in the open, as far as filing and filling it ask.
/// It needs nothing of the core, so the AutoFill extension, which has no room
/// for one, reads logins as the app does.
struct SavedLoginHeader: Decodable, Sendable {
    // MARK: - Types

    struct Site: Decodable, Hashable, Sendable {
        let scheme: String
        let host: String
        let port: Int

        var address: String { "\(scheme)://\(host.contains(":") ? "[\(host)]" : host):\(port)" }
    }

    /// What a login signs in to: a page's form, a server that asks by itself,
    /// or an account from elsewhere.
    struct Scope: Decodable, Hashable, Sendable {
        static let webForm = Scope(kind: "webForm", detail: nil)

        let kind: String
        /// The server's realm or the provider's name.
        let detail: String?

        init(kind: String, detail: String?) { (self.kind, self.detail) = (kind, detail) }

        init(from decoder: any Decoder) throws {
            struct Detail: Decodable {
                struct Provider: Decodable { let name: String }
                let realm: String?
                let _0: Provider?
            }
            let container = try decoder.singleValueContainer().decode([String: Detail].self)
            guard let (kind, detail) = container.first else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "No scope"))
            }
            self.init(kind: kind, detail: detail._0?.name ?? detail.realm)
        }
    }

    // MARK: - Variables

    let id: UUID
    let spaceID: UUID
    let origin: Site
    let sites: [Site]
    let scope: Scope
    let username: String
    let updatedAt: Date
    let passwordChangedAt: Date?
    let lastUsedAt: Date?

    /// When its password was new.
    var changedAt: Date { passwordChangedAt ?? updatedAt }

    /// What makes two logins the same person's at the same sites.
    var subject: Data {
        let places = Set([origin] + sites).map(\.address).sorted()
        return Data(([username, scope.kind, scope.detail ?? ""] + places).joined(separator: "\n").utf8)
    }

    // MARK: - Initializers

    private enum CodingKeys: String, CodingKey {
        case id, spaceID, origin, sites, scope, username, updatedAt, passwordChangedAt, lastUsedAt
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIdentity(forKey: .id)
        spaceID = try container.decodeIdentity(forKey: .spaceID)
        origin = try container.decode(Site.self, forKey: .origin)
        sites = (try? container.decodeIfPresent([Site].self, forKey: .sites)) ?? []
        scope = try container.decodeIfPresent(Scope.self, forKey: .scope) ?? .webForm
        username = try container.decode(String.self, forKey: .username)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        passwordChangedAt = try container.decodeIfPresent(Date.self, forKey: .passwordChangedAt)
        lastUsedAt = try container.decodeIfPresent(Date.self, forKey: .lastUsedAt)
    }
}
