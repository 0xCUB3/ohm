#if OHM_CHROMIUM_HOST
    import Foundation

    /// The extensions a profile's folder says Chromium keeps, read without
    /// starting it, so what a person added in Chromium is in their one list
    /// from the first launch that has one. Chromium says the rest once it runs.
    struct ChromiumExtensionFiles {
        // MARK: - Types

        /// The parts of a manifest the list shows.
        private struct Manifest: Decodable {
            struct Options: Decodable {
                let page: String?
            }

            let name: String
            let version: String
            let description: String?
            let defaultLocale: String?
            let hostPermissions: [String]?
            let permissions: [Permission]?
            let contentScripts: [ContentScript]?
            let optionsPage: String?
            let optionsUI: Options?
            let theme: Presence?
            let app: Presence?

            enum CodingKeys: String, CodingKey {
                case name, version, description, permissions, theme, app
                case defaultLocale = "default_locale"
                case hostPermissions = "host_permissions"
                case contentScripts = "content_scripts"
                case optionsPage = "options_page"
                case optionsUI = "options_ui"
            }

            /// Whether it asks for any website.
            var asksForSites: Bool {
                !(hostPermissions ?? []).isEmpty || !(contentScripts ?? []).isEmpty
                    || permissions?.contains { $0.names?.contains("://") == true || $0.names == "<all_urls>" } == true
            }
        }

        private struct ContentScript: Decodable {}

        /// Something whose being there is all that matters.
        private struct Presence: Decodable {}

        /// A permission, which a few extensions spell as a record.
        private struct Permission: Decodable {
            let names: String?
            init(from decoder: any Decoder) throws { names = try? decoder.singleValueContainer().decode(String.self) }
        }

        /// What Chromium's preferences keep of one extension.
        private struct Settings: Decodable {
            struct Granted: Decodable {
                let hosts: [String]?
                enum CodingKeys: String, CodingKey { case hosts = "explicit_host" }
            }

            /// Why it is off, as a list or an older version's bit field.
            struct Reasons: Decodable {
                let isEmpty: Bool
                init(from decoder: any Decoder) throws {
                    let value = try decoder.singleValueContainer()
                    isEmpty = try (try? value.decode([Int].self).isEmpty) ?? (value.decode(Int.self) == 0)
                }
            }

            let location: Int?
            let path: String?
            let state: Int?
            let isFromStore: Bool?
            let withholds: Bool?
            let reasons: Reasons?
            let granted: Granted?

            enum CodingKeys: String, CodingKey {
                case location, path, state
                case isFromStore = "from_webstore"
                case withholds = "withholding_permissions"
                case reasons = "disable_reasons"
                case granted = "runtime_granted_permissions"
            }
        }

        private struct Preferences: Decodable {
            struct Extensions: Decodable {
                let settings: [String: Lenient<Settings>]?
                let pinned: [String]?
                enum CodingKeys: String, CodingKey {
                    case settings
                    case pinned = "pinned_extensions"
                }
            }

            let extensions: Extensions?
        }

        /// A value that is nil where it does not read, so one entry never costs the rest.
        private struct Lenient<Value: Decodable>: Decodable {
            let value: Value?
            init(from decoder: any Decoder) throws { value = try? Value(from: decoder) }
        }

        private struct Message: Decodable { let message: String }

        // MARK: - Static Variables

        /// Chromium's own parts, which a person never added.
        private static let componentLocations: Set<Int> = [5, 10]
        /// Extensions a policy installed, which a person can't change.
        private static let policyLocations: Set<Int> = [7, 9]
        private static let preferenceNames = ["Secure Preferences", "Preferences"]
        private static let userDataSwitch = "--user-data-dir="

        // MARK: - Variables

        /// The profile's folder, or nil where Chromium never opened it.
        private let folder: URL?

        // MARK: - Initializers

        /// The folder of `profileID`, `Ohm-` and its identity, in the engine's
        /// user data folder, which a launch names with `--user-data-dir` or
        /// which is Ohm's own in the home folder.
        init(profileID: UUID) {
            let named = CommandLine.arguments.last { $0.hasPrefix(Self.userDataSwitch + "/") }
                .map { String($0.dropFirst(Self.userDataSwitch.count)) }
            let home = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()
            self.init(
                profileID: profileID,
                root: URL(fileURLWithPath: named ?? home + "/Library/Application Support/Ohm/Chromium"))
        }

        init(profileID: UUID, root: URL) {
            let name = "Ohm-\(profileID.uuidString)"
            folder = (try? FileManager.default.contentsOfDirectory(atPath: root.path))?
                .first { $0.caseInsensitiveCompare(name) == .orderedSame }.map(root.appendingPathComponent)
        }

        // MARK: - Actions - Reading

        /// The extensions the person added, the pinned ones first in their order.
        func installed() -> [InstalledExtension] {
            guard let folder else { return [] }
            let preferences = Self.preferenceNames.compactMap {
                Self.read(Preferences.self, at: folder.appendingPathComponent($0))?.extensions
            }
            let pinned = preferences.lazy.compactMap(\.pinned).first ?? []
            var settings: [String: Settings] = [:]
            for kept in preferences {
                for (id, entry) in kept.settings ?? [:] where settings[id] == nil { settings[id] = entry.value }
            }
            return settings.compactMap { extensionItem($0, $1, isPinned: pinned.contains($0), in: folder) }
                .sorted { first, second in
                    let places = [first, second].map { pinned.firstIndex(of: $0.id) ?? pinned.count }
                    return places[0] == places[1]
                        ? first.name.localizedStandardCompare(second.name) == .orderedAscending
                        : places[0] < places[1]
                }
        }

        private func extensionItem(_ id: String, _ settings: Settings, isPinned: Bool, in folder: URL)
            -> InstalledExtension?
        {
            guard let location = settings.location, !Self.componentLocations.contains(location),
                let path = settings.path
            else { return nil }
            let files =
                path.hasPrefix("/")
                ? URL(fileURLWithPath: path) : folder.appendingPathComponent("Extensions").appendingPathComponent(path)
            guard let manifest = Self.read(Manifest.self, at: files.appendingPathComponent("manifest.json")),
                manifest.theme == nil, manifest.app == nil
            else { return nil }
            let messages = manifest.defaultLocale.flatMap {
                Self.read(
                    [String: Lenient<Message>].self, at: files.appendingPathComponent("_locales/\($0)/messages.json"))
            }
            let options = manifest.optionsUI?.page ?? manifest.optionsPage
            return InstalledExtension(
                id: id, name: Self.localized(manifest.name, messages), version: manifest.version,
                description: Self.localized(manifest.description ?? "", messages),
                enabled: settings.reasons?.isEmpty ?? (settings.state != 0),
                changeable: !Self.policyLocations.contains(location), permissions: [],
                fromWebStore: settings.isFromStore ?? false,
                optionsURL: options.map { "chrome-extension://\(id)/\($0.trimmingPrefix("/"))" },
                pinned: isPinned, siteAccess: manifest.asksForSites ? Self.access(settings) : nil,
                unavailableEngines: [])
        }

        private static func access(_ settings: Settings) -> ExtensionSiteAccess {
            guard settings.withholds == true else { return ExtensionSiteAccess(onlyOnSites: false, sites: []) }
            let hosts = (settings.granted?.hosts ?? []).compactMap { pattern in
                pattern.split(separator: "/").dropFirst().first.map(String.init)
            }
            return ExtensionSiteAccess(onlyOnSites: true, sites: hosts.filter { $0 != "*" })
        }

        /// `text`, or the message it names, as `__MSG_name__` does.
        private static func localized(_ text: String, _ messages: [String: Lenient<Message>]?) -> String {
            guard text.hasPrefix("__MSG_"), text.hasSuffix("__") else { return text }
            let name = text.dropFirst("__MSG_".count).dropLast(2)
            return messages?.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value.value?.message ?? text
        }

        private static func read<Value: Decodable>(_ type: Value.Type, at file: URL) -> Value? {
            (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(type, from: $0) }
        }
    }
#endif
