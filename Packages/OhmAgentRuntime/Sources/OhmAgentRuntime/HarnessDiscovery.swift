import CryptoKit
import Darwin
import Foundation
import OSLog
import OhmCore
import Security
import Synchronization

private func trimmedNonEmpty(_ raw: String?) -> String? { SubprocessLifecycle.sanitizedNonEmpty(raw) }

private func isMissingFileError(_ error: Error) -> Bool {
    let ns = error as NSError
    if ns.domain == NSCocoaErrorDomain, ns.code == NSFileReadNoSuchFileError || ns.code == NSFileNoSuchFileError {
        return true
    }
    if ns.domain == NSPOSIXErrorDomain, ns.code == Int(ENOENT) { return true }
    return (ns.userInfo[NSUnderlyingErrorKey] as? NSError).map(isMissingFileError) ?? false
}

@discardableResult
private func withFileLock<T>(
    at lockURL: URL, createDirectory: Bool = true, label: String = "file",
    directoryAttributes: [FileAttributeKey: Any]? = nil, _ body: () throws -> T
) throws -> T {
    guard lockURL.isFileURL else { return try body() }
    let dir = lockURL.deletingLastPathComponent()
    if createDirectory {
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true, attributes: directoryAttributes)
    } else if !FileManager.default.fileExists(atPath: dir.path) {
        return try body()
    }
    func lockError(_ code: Int32, _ action: String) -> NSError {
        NSError(
            domain: NSPOSIXErrorDomain, code: Int(code),
            userInfo: [
                NSFilePathErrorKey: lockURL.path,
                NSLocalizedDescriptionKey: "Failed to \(action) \(label) lock: \(String(cString: strerror(code)))",
            ])
    }
    let fd = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw lockError(errno, "open") }
    defer {
        flock(fd, LOCK_UN)
        close(fd)
    }
    while flock(fd, LOCK_EX) != 0 {
        if errno == EINTR { continue }
        throw lockError(errno, "acquire")
    }
    return try body()
}

private func removeIfPresent(_ url: URL) throws {
    do { try FileManager.default.removeItem(at: url) } catch  where isMissingFileError(error) {}
}

public enum AntigravityProfileSupport {
    // MARK: - Static Variables

    private static let logger = Logger(subsystem: "app.ohm.browser", category: "AntigravityProfile")
    private static let profileLock = NSLock()
    private static var dirAttrs: [FileAttributeKey: Any] { [.posixPermissions: 0o700] }
    private static let sharedGeminiEntries = ["GEMINI.md", "skills", "config/skills"]
    private static let requestedPermissions = [
        "command", "unsandboxed", "write_file", "read_url", "execute_url", "mcp",
    ].map { "\($0)(*)" }

    public static let strippedEnvironmentKeys: Set<String> = [
        "GEMINI_API_KEY", "GOOGLE_API_KEY", "GOOGLE_APPLICATION_CREDENTIALS", "GOOGLE_CLOUD_PROJECT",
        "GOOGLE_CLOUD_LOCATION", "GOOGLE_CLOUD_QUOTA_PROJECT", "GOOGLE_GENAI_USE_VERTEXAI", "GCLOUD_PROJECT",
        "CLOUDSDK_CORE_PROJECT", "AGY_ACP_CCPA_PROJECT", "AGY_ACP_ENABLE_OAUTH", "GEMINI_HOME",
        "AGY_ACP_FORCE_FILE_STORAGE", "AGY_CLI_FORCE_FILE_TOKEN_STORAGE", "AGY_CLI_DISABLE_AUTO_UPDATE",
        "PYTHONUNBUFFERED",
    ]

    public static var defaultBaseDirectory: URL {
        let appSupport =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                "Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("Ohm/Ask", isDirectory: true)
    }

    // MARK: - Actions

    public static func sanitizedInstanceSegment(_ instanceID: String) -> String {
        guard let trimmed = trimmedNonEmpty(instanceID) else { return "antigravity" }
        var buffer = ""
        buffer.reserveCapacity(trimmed.utf8.count)
        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            let allowed =
                (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A)
                || v == 0x2D || v == 0x5F || v == 0x2E
            buffer.unicodeScalars.append(allowed ? scalar : "-")
        }
        var slice = buffer[...]
        while slice.first == "." { slice = slice.dropFirst() }
        while slice.last == "." { slice = slice.dropLast() }
        return slice.isEmpty ? "antigravity" : String(slice)
    }

    public static func profileDirectory(for instanceID: String, baseDirectory: URL? = nil) -> URL {
        (baseDirectory ?? defaultBaseDirectory)
            .appendingPathComponent("providers/antigravity/\(sanitizedInstanceSegment(instanceID))", isDirectory: true)
    }
    public static func acpDirectory(for profileDir: URL) -> URL {
        profileDir.appendingPathComponent("antigravity-acp", isDirectory: true)
    }
    public static func settingsFileURL(for profileDir: URL) -> URL {
        acpDirectory(for: profileDir).appendingPathComponent("settings.json")
    }
    public static func tokenFileURL(for profileDir: URL) -> URL {
        acpDirectory(for: profileDir).appendingPathComponent("antigravity-oauth-token")
    }
    public static func signedOutMarkerURL(for profileDir: URL) -> URL {
        acpDirectory(for: profileDir).appendingPathComponent(".signed-out")
    }
    public static func lockFileURL(for profileDir: URL) -> URL { profileDir.appendingPathComponent(".profile.lock") }
    public static func globalTokenFileURL(
        userHomeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL { userHomeDirectory.appendingPathComponent(".gemini/antigravity-acp/antigravity-oauth-token") }

    public static func settingsJSONData(
        authMethod: String, gcpProject: String? = nil, gcpLocation: String? = nil
    ) -> Data? {
        // Ohm answers what the agent asks, in Full Access too. Asking outranks any rule that would allow without it.
        var root: [String: Any] = [
            "auth": ["type": authMethod], "permissions": ["ask": requestedPermissions],
            "toolPermission": "request-review",
        ]
        var gcp: [String: String] = [:]
        if let project = trimmedNonEmpty(gcpProject) { gcp["project"] = project }
        if let location = trimmedNonEmpty(gcpLocation) { gcp["location"] = location }
        if !gcp.isEmpty { root["gcp"] = gcp }
        return try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }

    /// Creates the per-instance Antigravity profile directory, writes `settings.json` (without API keys),
    /// and copies `~/.gemini/antigravity-acp/antigravity-oauth-token` once with `0600` permissions if present
    /// and the user has not explicitly signed out of this Ohm profile.
    @discardableResult
    public static func prepareProfile(
        instanceID: String, authMethod: String? = nil, gcpProject: String? = nil, gcpLocation: String? = nil,
        baseDirectory: URL? = nil, userHomeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        prepareProfileDirectory(
            profileDirectory(for: instanceID, baseDirectory: baseDirectory), authMethod: authMethod,
            gcpProject: gcpProject, gcpLocation: gcpLocation, userHomeDirectory: userHomeDirectory)
    }

    @discardableResult
    public static func prepareProfileDirectory(
        _ profileDir: URL, authMethod: String? = nil, gcpProject: String? = nil, gcpLocation: String? = nil,
        userHomeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        do {
            try withProfileLock(profileDir) {
                let fm = FileManager.default
                for dir in [profileDir, acpDirectory(for: profileDir)] {
                    do { try ensurePrivateDirectory(dir, manager: fm) } catch {
                        logError("prepare Antigravity directory \(dir.path)", error)
                    }
                }
                if let data = settingsJSONData(
                    authMethod: normalizedAuthMethod(authMethod), gcpProject: gcpProject, gcpLocation: gcpLocation)
                {
                    writePrivate(data, to: settingsFileURL(for: profileDir), label: "settings")
                }
                let tokenURL = tokenFileURL(for: profileDir)
                let globalTokenURL = globalTokenFileURL(userHomeDirectory: userHomeDirectory)
                if !fm.fileExists(atPath: tokenURL.path),
                    !fm.fileExists(atPath: signedOutMarkerURL(for: profileDir).path),
                    let data = try? Data(contentsOf: globalTokenURL)
                {
                    writePrivate(data, to: tokenURL, label: "global token")
                }
                // Share global Gemini instructions and skills while keeping auth isolated.
                let globalGeminiDir = userHomeDirectory.appendingPathComponent(".gemini", isDirectory: true)
                for relative in sharedGeminiEntries {
                    let source = globalGeminiDir.appendingPathComponent(relative)
                    let dest = profileDir.appendingPathComponent(relative)
                    guard fm.fileExists(atPath: source.path),
                        (try? fm.attributesOfItem(atPath: dest.path)) == nil
                    else { continue }
                    let parent = dest.deletingLastPathComponent()
                    if !fm.fileExists(atPath: parent.path) {
                        try? fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: dirAttrs)
                    }
                    try? fm.createSymbolicLink(at: dest, withDestinationURL: source)
                }
            }
        } catch { logError("lock Antigravity profile \(profileDir.path)", error) }
        return profileDir
    }

    public static func markSignedOut(profileDir: URL) throws {
        try withProfileLock(profileDir) {
            try FileManager.default.createDirectory(
                at: acpDirectory(for: profileDir), withIntermediateDirectories: true, attributes: dirAttrs)
            // Write the signed-out marker before removing the token so readers always treat
            // the profile as signed out even if token removal fails.
            try PrivateFile.replace(signedOutMarkerURL(for: profileDir), with: Data())
            try removeIfPresent(tokenFileURL(for: profileDir))
        }
    }

    public static func clearSignedOutMarkerOrThrow(profileDir: URL) throws {
        try withProfileLock(profileDir, createDirectory: false) {
            try removeIfPresent(signedOutMarkerURL(for: profileDir))
        }
    }

    public static func normalizedAuthMethod(_ raw: String?) -> String {
        (trimmedNonEmpty(raw).flatMap(AntigravityAuthMethod.init(rawValue:)) ?? .oauthPersonal).rawValue
    }

    public static func arguments(profileDir: URL, baseArguments: [String] = ["acp"]) -> [String] {
        if baseArguments.contains("--gemini-dir") { return baseArguments }
        let extra = baseArguments.first == "acp" ? baseArguments.dropFirst() : baseArguments[...]
        return ["acp", "--gemini-dir", profileDir.path, "--app-data-dir", "antigravity-acp"] + extra
    }

    public static func environment(
        profileDir: URL, authMethod: String? = nil, apiKey: String? = nil,
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        let method = AntigravityAuthMethod(rawValue: normalizedAuthMethod(authMethod)) ?? .oauthPersonal
        var env = [
            "GEMINI_HOME": profileDir.path, "AGY_ACP_FORCE_FILE_STORAGE": "1",
            "AGY_CLI_DISABLE_AUTO_UPDATE": "true", "PYTHONUNBUFFERED": "1",
        ]
        switch method {
        case .oauthPersonal:
            env["SSH_CONNECTION"] = trimmedNonEmpty(baseEnvironment["SSH_CONNECTION"]) ?? "127.0.0.1 0 127.0.0.1 0"
            env["AGY_CLI_FORCE_FILE_TOKEN_STORAGE"] = "1"
        case .geminiAPIKey:
            if let key = trimmedNonEmpty(apiKey) { env["GEMINI_API_KEY"] = key }
        case .agentPlatform:
            if let key = trimmedNonEmpty(apiKey) { env["GOOGLE_API_KEY"] = key }
        case .oauthBusiness: break
        }
        return env
    }

    /// The CLI lists a row per effort. ACP selects a base model and a separate thought level.
    /// A novel suffix needs a known level of the same model to distinguish it from a name like Orchestrator (Neon).
    static func listedModels(from output: String) -> [HarnessListedModel] {
        struct Model: Hashable {
            let id: String
            let name: String
        }
        var candidates: [Model: (base: Model, level: HarnessReasoningEffort)] = [:]
        var effortModels = Set<Model>()
        var rows: [Model] = []
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: "\t", maxSplits: 1)
            guard fields.count == 2, !fields[0].contains(where: \.isWhitespace),
                let name = trimmedNonEmpty(String(fields[1]))
            else { continue }
            let row = Model(id: String(fields[0]), name: name)
            rows.append(row)
            guard let label = name.firstMatch(of: /\s\(([^()]+)\)$/),
                let level = HarnessReasoningEffort(rawValue: String(label.output.1).lowercased()),
                row.id.hasSuffix("-" + level.rawValue)
            else { continue }
            let base = Model(
                id: String(row.id.dropLast(level.rawValue.count + 1)), name: String(name[..<label.range.lowerBound]))
            candidates[row] = (base, level)
            if HarnessReasoningEffort.knownScale.contains(level) { effortModels.insert(base) }
        }
        var order: [String] = []
        var names: [String: String] = [:]
        var levels: [String: [HarnessReasoningEffort]] = [:]
        for row in rows {
            var (id, name) = (row.id, row.name)
            if let (base, level) = candidates[row], effortModels.contains(base) {
                (id, name) = (base.id, base.name)
                levels[id, default: []].append(level)
            }
            guard !id.isEmpty, !name.isEmpty, names[id] == nil else { continue }
            names[id] = name
            order.append(id)
        }
        return order.map { id in
            // The CLI lists model variants in no particular order. Only known levels have a rank.
            let offered = levels[id] ?? [.off]
            let scale = HarnessReasoningEffort.knownScale
            let ordered = scale.filter(offered.contains) + offered.filter { !scale.contains($0) }
            return HarnessListedModel(id: id, name: names[id] ?? id, summary: "", efforts: ordered.map(\.rawValue))
        }
    }

    public static func probeAuth(
        profileDir: URL, authMethod: String? = nil, gcpProject: String? = nil, gcpLocation: String? = nil,
        hasAPIKey: Bool = false, userHomeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> (status: HarnessAuthStatus, detail: String?) {
        let fm = FileManager.default
        let method = AntigravityAuthMethod(rawValue: normalizedAuthMethod(authMethod)) ?? .oauthPersonal
        let checkToken = {
            // Signed-out marker is authoritative even if a stale profile token file remains.
            !fm.fileExists(atPath: signedOutMarkerURL(for: profileDir).path)
                && (fm.fileExists(atPath: tokenFileURL(for: profileDir).path)
                    || fm.fileExists(atPath: globalTokenFileURL(userHomeDirectory: userHomeDirectory).path))
        }
        let hasToken: Bool
        do { hasToken = try withProfileLock(profileDir, createDirectory: false, checkToken) } catch {
            logError("lock Antigravity profile for auth probe", error)
            hasToken = checkToken()
        }
        switch method {
        case .geminiAPIKey: return hasAPIKey ? (.configured, "API key") : (.unauthenticated, nil)
        case .agentPlatform:
            if hasAPIKey { return (.configured, "API key") }
            if let project = trimmedNonEmpty(gcpProject), trimmedNonEmpty(gcpLocation) != nil {
                return (.configured, "Vertex AI · \(project)")
            }
            return (.unauthenticated, nil)
        case .oauthBusiness: return hasToken ? (.authenticated, "Gemini Enterprise") : (.unauthenticated, nil)
        case .oauthPersonal: return hasToken ? (.authenticated, "Google account") : (.unauthenticated, nil)
        }
    }

    // MARK: - Helpers

    private static func logError(_ message: String, _ error: Error) {
        logger.error("Failed to \(message, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }

    private static func ensurePrivateDirectory(_ dir: URL, manager: FileManager) throws {
        try manager.createDirectory(at: dir, withIntermediateDirectories: true, attributes: dirAttrs)
        try manager.setAttributes(dirAttrs, ofItemAtPath: dir.path)
    }

    private static func withProfileLock<T>(
        _ profileDir: URL, createDirectory: Bool = true, _ body: () throws -> T
    ) throws -> T {
        try profileLock.withLock {
            if !createDirectory, !FileManager.default.fileExists(atPath: profileDir.path) { return try body() }
            return try withFileLock(
                at: lockFileURL(for: profileDir), createDirectory: createDirectory,
                label: "Antigravity profile", directoryAttributes: createDirectory ? dirAttrs : nil, body)
        }
    }

    private static func writePrivate(_ data: Data, to url: URL, label: String) {
        do { try PrivateFile.replace(url, with: data) } catch { logError("write Antigravity \(label)", error) }
    }
}

public struct HarnessRuntimeFingerprint: Sendable, Equatable {
    public let providerID: String
    public let credentialEpoch: Int
    public let executablePath: String
    public let authMethod: String?
    public let homePath: String?
    public let customArguments: [String]?
    public let gcpProject: String?
    public let gcpLocation: String?
    public let hasAPIKey: Bool
    public let environmentDigest: Data
}

public enum ProviderSecretStoreError: LocalizedError, Sendable, Equatable {
    case keychainFailure(operation: String, status: OSStatus)

    public var errorDescription: String? {
        switch self {
        case .keychainFailure(let operation, let status): "Keychain \(operation) failed (OSStatus \(status))."
        }
    }
}

public protocol ProviderSecretStore: Sendable {
    func read(for providerID: String) -> String?
    func write(_ secret: String?, for providerID: String) throws
    func delete(for providerID: String) throws
}

/// Stores provider API keys in the macOS Keychain under a per-instance account
/// so secrets never sit in plaintext JSON on disk.
public final class KeychainProviderSecretStore: ProviderSecretStore {
    public static let defaultService = "app.ohm.browser.provider-api-key"

    private let service: String

    public init(service: String = KeychainProviderSecretStore.defaultService) { self.service = service }

    public func read(for providerID: String) -> String? {
        var query = baseQuery(for: providerID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data
        else { return nil }
        return trimmedNonEmpty(String(data: data, encoding: .utf8))
    }

    public func write(_ secret: String?, for providerID: String) throws {
        guard let trimmed = trimmedNonEmpty(secret) else { return try delete(for: providerID) }
        let data = Data(trimmed.utf8)
        let query = baseQuery(for: providerID)
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(attributes as CFDictionary, nil)
        if addStatus == errSecSuccess { return }
        if addStatus == errSecDuplicateItem {
            let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            guard status == errSecSuccess else {
                throw ProviderSecretStoreError.keychainFailure(operation: "update", status: status)
            }
            return
        }
        throw ProviderSecretStoreError.keychainFailure(operation: "add", status: addStatus)
    }

    public func delete(for providerID: String) throws {
        let status = SecItemDelete(baseQuery(for: providerID) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ProviderSecretStoreError.keychainFailure(operation: "delete", status: status)
        }
    }

    private func baseQuery(for providerID: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: providerID,
        ]
    }
}

/// Thread-safe in-memory secret store used by unit tests so SwiftPM tests never
/// prompt macOS Keychain.
public final class InMemoryProviderSecretStore: ProviderSecretStore {
    private let secrets: Mutex<[String: String]>

    public init(initial: [String: String] = [:]) { self.secrets = Mutex(initial) }
    public func read(for providerID: String) -> String? { secrets.withLock { $0[providerID] } }
    public func write(_ secret: String?, for providerID: String) throws {
        let trimmed = trimmedNonEmpty(secret)
        secrets.withLock { $0[providerID] = trimmed }
    }
    public func delete(for providerID: String) throws { secrets.withLock { _ = $0.removeValue(forKey: providerID) } }
}

public struct DiscoveredHarness: Sendable, Codable, Equatable, Identifiable {
    public var id: String { providerID }
    public let name: String
    public let providerID: String
    public let baseKindID: String?
    public let executablePath: String
    public let authStatus: HarnessAuthStatus
    public let version: String?
    public let authDetail: String?
    public let customArguments: [String]?
    public let displayNameOverride: String?
    public let authMethod: String?
    public let homePath: String?
    public let gcpProject: String?
    public let gcpLocation: String?
    public let hasAPIKey: Bool
    public let extraEnvironment: [String: String]
    public let strippedEnvironmentKeys: Set<String>
    public let profileDirectoryPath: String?
    /// The models the agent's own live catalog lists, empty when it has none or hasn't been read.
    public let listedModels: [HarnessListedModel]

    public init(
        name: String, executablePath: String, authStatus: HarnessAuthStatus, providerID: String? = nil,
        baseKindID: String? = nil, version: String? = nil, authDetail: String? = nil, customArguments: [String]? = nil,
        displayNameOverride: String? = nil, authMethod: String? = nil, homePath: String? = nil,
        gcpProject: String? = nil, gcpLocation: String? = nil, hasAPIKey: Bool = false,
        extraEnvironment: [String: String] = [:], strippedEnvironmentKeys: Set<String> = [],
        profileDirectoryPath: String? = nil, listedModels: [HarnessListedModel] = []
    ) {
        self.name = name
        self.providerID = providerID ?? HarnessProviderDescriptor.canonicalID(for: name)
        self.baseKindID = baseKindID
        self.executablePath = executablePath
        self.authStatus = authStatus
        self.version = version
        self.authDetail = authDetail
        self.customArguments = customArguments
        self.displayNameOverride = displayNameOverride
        self.authMethod = authMethod
        self.homePath = homePath
        self.gcpProject = gcpProject
        self.gcpLocation = gcpLocation
        self.hasAPIKey = hasAPIKey
        self.extraEnvironment = extraEnvironment
        self.strippedEnvironmentKeys = strippedEnvironmentKeys
        self.profileDirectoryPath = profileDirectoryPath
        self.listedModels = listedModels
    }

    public var effectiveBaseKindID: String { baseKindID ?? providerID }
    public var isAntigravity: Bool { effectiveBaseKindID == "antigravity" || providerID == "antigravity" }

    private var descriptor: HarnessProviderDescriptor? {
        HarnessProviderDescriptor.descriptor(forIDOrBinary: effectiveBaseKindID)
            ?? HarnessProviderDescriptor.descriptor(forIDOrBinary: providerID)
            ?? HarnessProviderDescriptor.descriptor(forIDOrBinary: name)
    }

    public var harnessKind: HarnessKind { descriptor?.harnessKind ?? .acp }
    public var displayName: String { trimmedNonEmpty(displayNameOverride) ?? descriptor?.displayName ?? name }

    public var acpArguments: [String] {
        if let customArguments { return customArguments }
        let baseName = URL(fileURLWithPath: executablePath).lastPathComponent.lowercased()
        if isAntigravity, ["antigravity", "agy", "antigravity-acp"].contains(baseName) { return ["acp"] }
        return descriptor?.defaultArguments ?? []
    }

    /// Captures the runtime, configuration, and credential inputs that determine
    /// whether a cached transport can safely be reused across turns.
    public func runtimeFingerprint(credentialEpoch: Int = 0) -> HarnessRuntimeFingerprint {
        var hasher = SHA256()
        func feed(_ text: String, _ separator: UInt8) {
            var copy = text
            copy.withUTF8 { hasher.update(bufferPointer: UnsafeRawBufferPointer($0)) }
            withUnsafeBytes(of: separator) { hasher.update(bufferPointer: $0) }
        }
        for key in extraEnvironment.keys.sorted() {
            feed(key, 0)
            feed(extraEnvironment[key] ?? "", 0xFF)
        }
        for key in strippedEnvironmentKeys.sorted() { feed(key, 0xFE) }
        return HarnessRuntimeFingerprint(
            providerID: providerID, credentialEpoch: credentialEpoch, executablePath: executablePath,
            authMethod: authMethod, homePath: homePath, customArguments: customArguments, gcpProject: gcpProject,
            gcpLocation: gcpLocation, hasAPIKey: hasAPIKey, environmentDigest: Data(hasher.finalize()))
    }

    /// Constructs the on-demand CLI transport for this harness so `OhmMacAskBackend` and `ohm` share one factory.
    /// `ohmMCPBaseArgs` starts the agent's own `ohm`.
    public func makeTransport(
        ohmBinaryPath: String = OhmCLIArgParser.currentExecutablePath(), ohmMCPBaseArgs: [String] = ["mcp"]
    ) -> any HarnessTransport {
        func envWithHome(_ key: String) -> [String: String] {
            var env = extraEnvironment
            if env[key] == nil, let expanded = HarnessDiscovery.expandTildePath(homePath) { env[key] = expanded }
            return env
        }
        switch harnessKind {
        case .claudeCode:
            return ClaudeCodeHarness(
                executablePath: executablePath, ohmBinaryPath: ohmBinaryPath, ohmMCPBaseArgs: ohmMCPBaseArgs,
                extraEnvironment: envWithHome("CLAUDE_CONFIG_DIR"))
        case .codex:
            return CodexHarness(
                executablePath: executablePath, mode: .appServer, ohmBinaryPath: ohmBinaryPath,
                ohmMCPBaseArgs: ohmMCPBaseArgs, extraEnvironment: envWithHome("CODEX_HOME"))
        case .pi:
            return PiHarness(
                executablePath: executablePath, ohmBinaryPath: ohmBinaryPath, ohmMCPBaseArgs: ohmMCPBaseArgs,
                extraEnvironment: extraEnvironment)
        case .foundationModels:
            return FoundationModelsHarness()
        case .acp:
            var (args, resolvedAuth, env, stripped) =
                (acpArguments, authMethod, extraEnvironment, strippedEnvironmentKeys)
            if isAntigravity {
                let profileDir =
                    trimmedNonEmpty(profileDirectoryPath).map {
                        AntigravityProfileSupport.prepareProfileDirectory(
                            URL(fileURLWithPath: $0, isDirectory: true), authMethod: authMethod,
                            gcpProject: gcpProject, gcpLocation: gcpLocation)
                    }
                    ?? AntigravityProfileSupport.prepareProfile(
                        instanceID: providerID, authMethod: authMethod, gcpProject: gcpProject, gcpLocation: gcpLocation
                    )
                let method = AntigravityProfileSupport.normalizedAuthMethod(authMethod)
                resolvedAuth = method
                args = AntigravityProfileSupport.arguments(profileDir: profileDir, baseArguments: args)
                if env.isEmpty {
                    env = AntigravityProfileSupport.environment(profileDir: profileDir, authMethod: method)
                }
                if stripped.isEmpty { stripped = AntigravityProfileSupport.strippedEnvironmentKeys }
            }
            // fx only runs in Full Access. Set in the session instead, the mode would be saved as the person's own.
            if effectiveBaseKindID == "fx" { env["FX_PERMISSION_MODE"] = "full-access" }
            return ACPHarness(
                executablePath: executablePath, arguments: args, displayName: displayName,
                ohmExecutablePath: ohmBinaryPath, ohmMCPBaseArgs: ohmMCPBaseArgs, authMethodID: resolvedAuth,
                extraEnvironment: env, strippedEnvironmentKeys: stripped,
                guardSetup: ACPGuard.byAgent[effectiveBaseKindID])
        }
    }
}

public struct HarnessDiscoveryReport: Sendable, Codable, Equatable {
    public let loginShell: String
    public let discoveryPATH: [String]
    public let harnesses: [DiscoveredHarness]

    public init(loginShell: String, discoveryPATH: [String], harnesses: [DiscoveredHarness]) {
        self.loginShell = loginShell
        self.discoveryPATH = discoveryPATH
        self.harnesses = harnesses
    }

    public func executablePath(for name: String) -> String? {
        let canonical = HarnessProviderDescriptor.canonicalID(for: name)
        return harnesses.first { $0.name == name || $0.providerID == canonical }?.executablePath
    }
}

/// Discovers installed on-demand CLI harnesses (`claude`, `codex`, `pi`, and ACP agents such as Antigravity)
/// using the user's real login shell PATH. Runs only on demand; spawns no background processes.
public enum HarnessDiscovery {
    // MARK: - Types

    private struct ClaudeAuth: Decodable {
        // MARK: - Types

        private enum CodingKeys: CodingKey { case planTier, subscriptionType, authMethod }

        // MARK: - Variables

        let planTier: String?
        let subscriptionType: String?
        let authMethod: String?

        var detail: String? {
            let subscription = planWords(subscriptionType)
            let tier = planWords(planTier)
            // A tier unrelated to the subscription may be an internal identifier.
            let moreSpecific = tier.count > subscription.count && (subscription.isEmpty || tier.contains(subscription))
            let words = moreSpecific ? tier : subscription
            guard !words.isEmpty else { return trimmedNonEmpty(authMethod) }
            let name = words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
            return "Claude \(name)"
        }

        // MARK: - Initializers

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            planTier = try? fields.decode(String.self, forKey: .planTier)
            subscriptionType = try? fields.decode(String.self, forKey: .subscriptionType)
            authMethod = try? fields.decode(String.self, forKey: .authMethod)
        }

        // MARK: - Actions

        private func planWords(_ value: String?) -> ArraySlice<Substring> {
            (value ?? "").lowercased().split { $0 == "_" || $0 == "-" || $0.isWhitespace }
                .drop { $0 == "default" || $0 == "claude" || $0 == "ai" }
        }
    }

    private enum Launch: Sendable {
        case runs(version: String?)
        case broken(reason: String)
        case timedOut
    }

    enum ProbeFailure: Error {
        case timedOut
        case notStarted(reason: String)
    }

    private struct BinaryStamp: Equatable, Sendable {
        let mtimeSec: Int64
        let mtimeNsec: Int64
        let size: Int64

        init?(path: String) {
            var st = stat()
            guard stat(path, &st) == 0 else { return nil }
            (mtimeSec, mtimeNsec, size) = (
                Int64(st.st_mtimespec.tv_sec), Int64(st.st_mtimespec.tv_nsec), Int64(st.st_size)
            )
        }

        func matches(_ entry: DiskCache.Entry) -> Bool {
            entry.mtimeSec == mtimeSec && entry.mtimeNsec == mtimeNsec && entry.size == size
        }
    }

    private struct DiskCache: Codable, Sendable {
        struct Entry: Codable, Sendable {
            let mtimeSec: Int64
            let mtimeNsec: Int64
            let size: Int64
            var lastUsedAt: Date
            let harness: DiscoveredHarness
        }
        struct PathEntry: Codable, Sendable {
            let rcStamp: String
            let entries: [String]
            var lastUsedAt: Date
        }
        var entries: [String: Entry] = [:]
        var paths: [String: PathEntry] = [:]

        mutating func prune(now: Date) {
            entries = entries.filter { now.timeIntervalSince($0.value.lastUsedAt) <= diskCacheMaxIdleAge }
            paths = paths.filter { now.timeIntervalSince($0.value.lastUsedAt) <= diskCacheMaxIdleAge }
        }
    }

    /// One scan that every caller asking for the same thing meanwhile waits on.
    private final class SharedScan: Sendable {
        private let group = DispatchGroup()
        private let report = Mutex<HarnessDiscoveryReport?>(nil)

        init() { group.enter() }
        func finish(_ found: HarnessDiscoveryReport) {
            report.withLock { $0 = found }
            group.leave()
        }
        func wait() -> HarnessDiscoveryReport? {
            group.wait()
            return report.withLock { $0 }
        }
    }

    private typealias Answer = (status: HarnessAuthStatus, detail: String?)
    private typealias Located = (index: Int, descriptor: HarnessProviderDescriptor, binary: String, path: String)

    // MARK: - Static Variables

    private static let cacheTTL: TimeInterval = 30.0
    private static let versionCacheTTL: TimeInterval = 300.0
    private static let diskCacheMaxIdleAge: TimeInterval = 14 * 24 * 3600
    /// How long an agent may take to answer. A first start after an update can take seconds.
    private static let answerTimeout: TimeInterval = 10.0
    private static let shellRCFiles = [
        ".zshrc", ".zprofile", ".zshenv", ".bashrc", ".bash_profile", ".profile", ".config/fish/config.fish",
    ]
    private static let diskCacheURL = AntigravityProfileSupport.defaultBaseDirectory.appendingPathComponent(
        "harness-catalog-cache.json")
    private static let diskDecoder = JSONDecoder()
    private static let diskEncoder = JSONEncoder()
    private static let diskCacheState = Mutex<(loaded: Bool, cache: DiskCache)>((false, DiskCache()))
    private static let pathCache = Mutex<[String: (rcStamp: String, entries: [String])]>([:])
    private static let versionCache = Mutex<[String: (version: String?, expiresAt: Date)]>([:])
    private static let scanCache = Mutex<[String: (report: HarnessDiscoveryReport, expiresAt: Date)]>([:])
    private static let runningScans = Mutex<[String: SharedScan]>([:])
    /// What each agent last said about itself, by provider and executable, however long ago.
    private static let lastKnown = Mutex<[String: DiscoveredHarness]>([:])

    // MARK: - Actions

    public static func invalidateCache() {
        pathCache.withLock { $0.removeAll() }
        versionCache.withLock { $0.removeAll() }
        // A scan already running may have asked before the change: no one joins it, and it caches nothing.
        runningScans.withLock { $0.removeAll() }
        scanCache.withLock { $0.removeAll() }
        lastKnown.withLock { $0.removeAll() }
        diskCacheState.withLock { $0 = (true, DiskCache()) }
        try? FileManager.default.removeItem(at: diskCacheURL)
    }

    public static func scan(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser, pathEntriesOverride: [String]? = nil,
        customBinaryPaths: [String: String] = [:], checkAuth: Bool = true, useCache: Bool = true
    ) -> HarnessDiscoveryReport {
        let home = homeDirectory.standardizedFileURL
        let shell = resolveLoginShell()
        let allowsDiskCache = pathEntriesOverride == nil && isRealHome(home)
        func discover(in pathEntries: [String]) -> HarnessDiscoveryReport {
            HarnessDiscoveryReport(
                loginShell: shell, discoveryPATH: pathEntries,
                harnesses: discoverHarnesses(
                    in: pathEntries, homeDirectory: home, customBinaryPaths: customBinaryPaths,
                    checkAuth: checkAuth, useCache: useCache, allowsDiskCache: allowsDiskCache,
                    includeOnDevice: pathEntriesOverride == nil))
        }
        if let pathEntriesOverride { return discover(in: pathEntriesOverride) }

        let cacheKey = scanKey(home: home, customBinaryPaths: customBinaryPaths, checkAuth: checkAuth)
        if useCache, let hit = scanCache.withLock({ $0[cacheKey] }), hit.expiresAt > Date() { return hit.report }
        let (scan, isRunning) = runningScans.withLock { scans -> (SharedScan, Bool) in
            if let running = scans[cacheKey] { return (running, true) }
            let started = SharedScan()
            scans[cacheKey] = started
            return (started, false)
        }
        if isRunning, let report = scan.wait() { return report }

        if !useCache { versionCache.withLock { $0.removeAll() } }
        let report = discover(in: captureLoginPATH(shell: shell, homeDirectory: home, useCache: useCache))
        runningScans.withLock { scans in
            guard scans[cacheKey] === scan else { return }
            scans[cacheKey] = nil
            scanCache.withLock { $0[cacheKey] = (report, Date().addingTimeInterval(cacheTTL)) }
        }
        scan.finish(report)
        return report
    }

    /// The agents installed now, each with what it last said about itself, without starting a process. Answers in
    /// about a millisecond however busy the Mac is; `isCurrent` is false when a scan could say more.
    static func latest(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        customBinaryPaths: [String: String] = [:]
    ) -> (report: HarnessDiscoveryReport, isCurrent: Bool) {
        let home = homeDirectory.standardizedFileURL
        let cacheKey = scanKey(home: home, customBinaryPaths: customBinaryPaths, checkAuth: true)
        if let hit = scanCache.withLock({ $0[cacheKey] }), hit.expiresAt > Date() { return (hit.report, true) }
        let shell = resolveLoginShell()
        let pathKey = "\(shell)|\(home.path)"
        let allowsDiskCache = isRealHome(home)
        if allowsDiskCache { loadDiskCacheIfNeeded() }
        let disk = allowsDiskCache ? diskCacheState.withLock { $0.cache } : DiskCache()
        let stamp = allowsDiskCache ? shellRCStamp(homeDirectory: home) : ""
        let pathEntries =
            pathCache.withLock { $0[pathKey]?.entries }
            ?? disk.paths[pathKey].flatMap { $0.rcStamp == stamp ? $0.entries : nil }
            ?? assumedPATH(homeDirectory: home)
        var harnesses = locate(in: pathEntries, homeDirectory: home, customBinaryPaths: customBinaryPaths).map {
            item in
            let key = knownKey(item)
            if let known = lastKnown.withLock({ $0[key] }) { return known }
            if let cached = disk.entries[key], BinaryStamp(path: item.path)?.matches(cached) == true {
                lastKnown.withLock { $0[key] = cached.harness }
                return cached.harness
            }
            return DiscoveredHarness(
                name: item.binary, executablePath: item.path, authStatus: .unknown, providerID: item.descriptor.id)
        }
        if FoundationModelsHarness.isAvailable,
            !harnesses.contains(where: { $0.providerID == FoundationModelsHarness.providerID })
        {
            harnesses.append(FoundationModelsHarness.discoveredHarness())
        }
        return (HarnessDiscoveryReport(loginShell: shell, discoveryPATH: pathEntries, harnesses: harnesses), false)
    }

    /// Resolves the user's login shell via `getpwuid_r(getuid(), ...)`.
    public static func resolveLoginShell() -> String {
        var pwd = passwd()
        var result: UnsafeMutablePointer<passwd>?
        let bufSize = max(Int(sysconf(_SC_GETPW_R_SIZE_MAX)), 4096)
        return withUnsafeTemporaryAllocation(of: CChar.self, capacity: bufSize) { buffer in
            let status = getpwuid_r(getuid(), &pwd, buffer.baseAddress, buffer.count, &result)
            if status == 0, let cShell = result?.pointee.pw_shell {
                let shell = String(cString: cShell)
                if !shell.isEmpty { return shell }
            }
            return "/bin/zsh"
        }
    }

    public static func shellRCStamp(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        let home = homeDirectory.standardizedFileURL.path
        return shellRCFiles.map { SubprocessLifecycle.fileStatStamp("\(home)/\($0)") ?? "\($0):missing" }
            .joined(separator: ";")
    }

    public static func captureLoginPATH(
        shell: String = resolveLoginShell(), homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        useCache: Bool = true
    ) -> [String] {
        let home = homeDirectory.standardizedFileURL
        let key = "\(shell)|\(home.path)"
        let stamp = shellRCStamp(homeDirectory: home)
        let allowsDiskCache = isRealHome(home)
        if useCache {
            if let hit = pathCache.withLock({ $0[key] }), hit.rcStamp == stamp { return hit.entries }
            if allowsDiskCache {
                loadDiskCacheIfNeeded()
                if let cached = diskCacheState.withLock({ $0.cache.paths[key] }), cached.rcStamp == stamp {
                    pathCache.withLock { $0[key] = (stamp, cached.entries) }
                    return cached.entries
                }
            }
        }
        let raw = shellPATH(shell)
        let entries = deduplicated(
            (raw ?? "").split(separator: ":").map(String.init) + assumedPATH(homeDirectory: home))
        // A shell too busy to answer says nothing about PATH, so the next scan asks it again.
        if raw != nil {
            pathCache.withLock { $0[key] = (stamp, entries) }
            if allowsDiskCache {
                updateDiskCache {
                    $0.paths[key] = DiskCache.PathEntry(rcStamp: stamp, entries: entries, lastUsedAt: Date())
                }
            }
        }
        return entries
    }

    public static func extractVersionString(from raw: String) -> String? {
        guard let trimmed = trimmedNonEmpty(raw),
            let match = trimmed.firstMatch(of: /v?(\d+\.\d+\.\d+(?:-[0-9A-Za-z.\-]+)?)/)
        else { return nil }
        let version = String(match.output.0)
        return version.hasPrefix("v") ? version : "v\(version)"
    }

    public static func probeAuth(
        providerID: String, executablePath: String, pathEntries: [String], homePath: String? = nil
    ) -> (status: HarnessAuthStatus, detail: String?) {
        let spec: (args: [String], envKey: String)
        switch providerID {
        case "claude": spec = (["auth", "status"], "CLAUDE_CONFIG_DIR")
        case "codex": spec = (["login", "status"], "CODEX_HOME")
        case "antigravity":
            return AntigravityProfileSupport.probeAuth(
                profileDir: AntigravityProfileSupport.profileDirectory(for: providerID))
        default: return (.unknown, nil)
        }
        var env = environment(pathEntries: pathEntries)
        if let expandedHome = expandTildePath(homePath) { env[spec.envKey] = expandedHome }
        do throws(ProbeFailure) {
            let result = try probe(
                executable: executablePath, arguments: spec.args, environment: env, timeoutSeconds: answerTimeout)
            guard result.exitCode == 0 else { return (.unauthenticated, nil) }
            return (.authenticated, parseAuthDetail(providerID: providerID, output: result.output))
        } catch { return answer(for: error) }
    }

    public static func expandTildePath(
        _ raw: String?, homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String? { trimmedNonEmpty(raw).map { SubprocessLifecycle.expandingTilde($0, home: homeDirectory.path) } }

    public static func parseAuthDetail(providerID: String, output: String) -> String? {
        guard let trimmed = trimmedNonEmpty(output) else { return nil }
        switch providerID {
        case "claude":
            return try? JSONDecoder().decode(ClaudeAuth.self, from: Data(trimmed.utf8)).detail
        case "codex":
            let line = trimmed.split(whereSeparator: \.isNewline).first.map(String.init) ?? trimmed
            guard let range = line.range(of: "Logged in using ", options: .caseInsensitive) else { return nil }
            return trimmedNonEmpty(String(line[range.upperBound...]))
        default: return nil
        }
    }

    /// The program a script needed and the shell couldn't find, such as `node`.
    static func missingProgram(in output: String) -> String? {
        output.firstMatch(of: /env: ([\w.\-]+): No such file|([\w.\-]+): (?:command )?not found/)
            .flatMap { $0.output.1 ?? $0.output.2 }.map(String.init)
    }

    static func probe(
        executable: String, arguments: [String], environment: [String: String]? = nil, input: Data? = nil,
        timeoutSeconds: TimeInterval
    ) throws(ProbeFailure) -> (exitCode: Int32, output: String) {
        let child: SubprocessLifecycle.SpawnedChild
        switch SubprocessLifecycle.spawnChild(
            arguments: [expandTildePath(executable) ?? executable] + arguments,
            environment: environment ?? ProcessInfo.processInfo.environment,
            workingDirectory: input == nil ? nil : FileManager.default.temporaryDirectory,
            pipeStdin: input != nil, ownSession: true)
        {
        case .success(let spawned): child = spawned
        case .failure(let error): throw .notStarted(reason: error.reason)
        }
        if let input, let inFD = child.stdin {
            // One short line, which the pipe holds whether or not the child ever reads it.
            SubprocessLifecycle.disableSigpipe(fd: inFD)
            _ = input.withUnsafeBytes { Darwin.write(inFD, $0.baseAddress, $0.count) }
            close(inFD)
        }
        let pid = child.pid
        let outFD = child.stdout
        defer { close(outFD) }
        func failTimedOut() -> ProbeFailure {
            SubprocessLifecycle.terminateProcessGroup(pid: pid)
            SubprocessLifecycle.reap(pid: pid, blocking: true)
            return .timedOut
        }
        guard SubprocessLifecycle.setNonBlocking(fd: outFD) else { throw failTimedOut() }

        let maxOutputBytes = 2 * 1024 * 1024
        var output = Data()
        var stdoutOpen = true
        let clock = ContinuousClock()
        let deadline = SubprocessLifecycle.deadline(after: timeoutSeconds)
        let status: Int32 = try withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 8192) {
            (readBuf) throws(ProbeFailure) in
            func pollAndDrain(until limit: ContinuousClock.Instant, cap: Int64) -> Int32 {
                var pfd = pollfd(fd: outFD, events: Int16(POLLIN), revents: 0)
                let ready = Darwin.poll(&pfd, 1, SubprocessLifecycle.remainingMilliseconds(until: limit, cap: cap))
                if ready > 0 {
                    while stdoutOpen {
                        let n = Darwin.read(outFD, readBuf.baseAddress, readBuf.count)
                        if n > 0 {
                            let remaining = maxOutputBytes - output.count
                            if remaining > 0 { output.append(contentsOf: readBuf[..<min(n, remaining)]) }
                            if clock.now >= limit { break }
                        } else if n < 0, errno == EINTR {
                            continue
                        } else if n < 0, errno == EAGAIN || errno == EWOULDBLOCK {
                            break
                        } else {
                            stdoutOpen = false
                        }
                    }
                } else if ready < 0, errno != EINTR {
                    stdoutOpen = false
                }
                return ready
            }

            var reapedStatus: Int32?
            while reapedStatus == nil {
                if clock.now >= deadline { throw failTimedOut() }
                if stdoutOpen {
                    _ = pollAndDrain(until: deadline, cap: 50)
                } else {
                    let ms = min(10, SubprocessLifecycle.remainingMilliseconds(until: deadline, cap: 50))
                    usleep(useconds_t(ms) * 1000)
                }
                var waitStatus: Int32 = 0
                let waited = waitpid(pid, &waitStatus, WNOHANG)
                if waited == pid {
                    reapedStatus = waitStatus
                } else if waited < 0, errno != EINTR {
                    break
                }
            }
            guard let reapedStatus else { throw failTimedOut() }
            // Child exited before EOF (or with buffered output remaining): drain briefly without hanging on descendants.
            let drainDeadline = clock.now.advanced(by: .milliseconds(20))
            while stdoutOpen, clock.now < drainDeadline {
                if pollAndDrain(until: drainDeadline, cap: 20) == 0 { break }
            }
            return reapedStatus
        }
        // Terminate before marking reaped so any descendant holding stdout open is cleaned up.
        SubprocessLifecycle.terminateProcessGroup(pid: pid)
        SubprocessLifecycle.reap(pid: pid)
        let signal = status & 0x7F
        return (signal == 0 ? ((status >> 8) & 0xFF) : (128 + signal), String(decoding: output, as: UTF8.self))
    }

    // MARK: - Helpers

    private static func isRealHome(_ home: URL) -> Bool {
        home.path == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
    }

    private static func scanKey(home: URL, customBinaryPaths: [String: String], checkAuth: Bool) -> String {
        let custom = customBinaryPaths.keys.sorted().map { "\($0)=\(customBinaryPaths[$0] ?? "")" }
        return "\(home.path)|\(checkAuth)|\(custom.joined(separator: ";"))"
    }

    // Earlier cached catalogs discarded unrecognized efforts and the agent's default before saving.
    private static func knownKey(_ item: Located) -> String { "v2|\(item.descriptor.id)|\(item.path)" }

    private static func loadDiskCacheIfNeeded() {
        guard diskCacheState.withLock({ !$0.loaded }) else { return }
        var cache =
            (try? Data(contentsOf: diskCacheURL)).flatMap { try? diskDecoder.decode(DiskCache.self, from: $0) }
            ?? DiskCache()
        cache.prune(now: Date())
        diskCacheState.withLock { if !$0.loaded { $0 = (true, cache) } }
    }

    private static func updateDiskCache(_ mutate: (inout DiskCache) -> Void) {
        loadDiskCacheIfNeeded()
        let snapshot = diskCacheState.withLock { state -> DiskCache in
            mutate(&state.cache)
            state.cache.prune(now: Date())
            return state.cache
        }
        guard let data = try? diskEncoder.encode(snapshot) else { return }
        try? FileManager.default.createDirectory(
            at: diskCacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? PrivateFile.replace(diskCacheURL, with: data)
    }

    /// The PATH Terminal has. fnm, nvm and mise are set up in files only an interactive shell reads, so it is asked as
    /// one first. Startup files can print too, so the answer is what stands between two marks.
    private static func shellPATH(_ shell: String) -> String? {
        let mark = "__OHM_PATH__"
        let env = ProcessInfo.processInfo.environment.merging(["TERM": "dumb"]) { $1 }
        for candidate in deduplicated([shell, "/bin/zsh"]) {
            for (flags, timeout) in [("-ilc", 5.0), ("-lc", 2.0)] {
                let answer = try? probe(
                    executable: candidate, arguments: [flags, "echo \(mark); /usr/bin/printenv PATH; echo \(mark)"],
                    environment: env, timeoutSeconds: timeout)
                let parts = answer?.output.components(separatedBy: mark) ?? []
                if parts.count > 2, let path = trimmedNonEmpty(parts[parts.count - 2]) { return path }
            }
        }
        return nil
    }

    /// Where agents are usually installed, for when the login shell hasn't said.
    private static func assumedPATH(homeDirectory: URL) -> [String] {
        let home = homeDirectory.path
        let envEntries = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").map(String.init) ?? []
        return deduplicated(
            envEntries + [
                "\(home)/.local/bin", "\(home)/.bun/bin", "\(home)/.cargo/bin", "\(home)/.volta/bin",
                "\(home)/.asdf/shims", "\(home)/.local/share/mise/shims", "/opt/homebrew/bin", "/usr/local/bin",
                "/usr/bin", "/bin",
            ])
    }

    private static func deduplicated(_ entries: [String]) -> [String] {
        var seen = Set<String>()
        seen.reserveCapacity(entries.count)
        return entries.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private static func locate(
        in pathEntries: [String], homeDirectory: URL, customBinaryPaths: [String: String]
    ) -> [Located] {
        let fm = FileManager.default
        let descriptors = HarnessProviderDescriptor.builtIn.filter { HarnessKind.agents.contains($0.harnessKind) }
        return descriptors.enumerated().compactMap { index, descriptor in
            if let rawCustom = trimmedNonEmpty(customBinaryPaths[descriptor.id]),
                let expanded = expandTildePath(rawCustom, homeDirectory: homeDirectory),
                fm.isExecutableFile(atPath: expanded)
            {
                return (index, descriptor, URL(fileURLWithPath: expanded).lastPathComponent, expanded)
            }
            for candidate in descriptor.binaryCandidates {
                if let resolved = locateExecutable(candidate, in: pathEntries, homeDirectory: homeDirectory) {
                    return (index, descriptor, candidate, resolved)
                }
            }
            return nil
        }
    }

    private static func discoverHarnesses(
        in pathEntries: [String], homeDirectory: URL, customBinaryPaths: [String: String], checkAuth: Bool,
        useCache: Bool, allowsDiskCache: Bool, includeOnDevice: Bool
    ) -> [DiscoveredHarness] {
        let found = locate(in: pathEntries, homeDirectory: homeDirectory, customBinaryPaths: customBinaryPaths)
        func appendOnDevice(to harnesses: [DiscoveredHarness]) -> [DiscoveredHarness] {
            guard includeOnDevice, FoundationModelsHarness.isAvailable,
                !harnesses.contains(where: { $0.providerID == FoundationModelsHarness.providerID })
            else { return harnesses }
            return harnesses + [FoundationModelsHarness.discoveredHarness()]
        }
        guard checkAuth, !found.isEmpty else {
            return appendOnDevice(
                to: found.map {
                    DiscoveredHarness(
                        name: $0.binary, executablePath: $0.path, authStatus: .unknown,
                        providerID: $0.descriptor.id)
                })
        }
        if allowsDiskCache { loadDiskCacheIfNeeded() }
        let now = Date()
        let group = DispatchGroup()
        let results = Mutex<[Int: DiscoveredHarness]>([:])
        let diskUpdates = Mutex<[String: DiskCache.Entry]>([:])
        for item in found {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                let key = knownKey(item)
                let stamp = allowsDiskCache ? BinaryStamp(path: item.path) : nil
                if useCache, allowsDiskCache, let stamp,
                    let cached = diskCacheState.withLock({ $0.cache.entries[key] }),
                    stamp.matches(cached), cached.harness.authStatus.isAnswer, cached.harness.authStatus != .broken,
                    !cached.harness.isAntigravity || !cached.harness.listedModels.isEmpty
                {
                    lastKnown.withLock { $0[key] = cached.harness }
                    results.withLock { $0[item.index] = cached.harness }
                    if now.timeIntervalSince(cached.lastUsedAt) > 3600 {
                        var touched = cached
                        touched.lastUsedAt = now
                        diskUpdates.withLock { $0[key] = touched }
                    }
                    return
                }
                let known = lastKnown.withLock { $0[key] }
                var (version, auth, models): (String?, Answer, [HarnessListedModel]?) = (
                    known?.version, (.unknown, nil), nil
                )
                switch probeLaunch(item, pathEntries: pathEntries) {
                case .broken(let reason): auth = (.broken, reason)
                case .timedOut: auth = (.timedOut, nil)
                case .runs(let foundVersion):
                    version = foundVersion ?? version
                    (auth, models) = ask(item, pathEntries: pathEntries)
                    if item.descriptor.harnessKind == .codex {
                        _ = CodexHarness.supportedFeatures(forExecutable: item.path)
                    }
                }
                let didAnswer = auth.status.isAnswer
                // An agent too busy to answer isn't news.
                if !didAnswer, let known, known.authStatus.isAnswer, known.authStatus != .broken {
                    auth = (known.authStatus, known.authDetail)
                }
                let harness = DiscoveredHarness(
                    name: item.binary, executablePath: item.path, authStatus: auth.status,
                    providerID: item.descriptor.id, version: version, authDetail: auth.detail,
                    listedModels: models ?? known?.listedModels ?? [])
                lastKnown.withLock { $0[key] = harness }
                results.withLock { $0[item.index] = harness }
                if allowsDiskCache, let stamp, didAnswer, auth.status != .broken {
                    diskUpdates.withLock {
                        $0[key] = DiskCache.Entry(
                            mtimeSec: stamp.mtimeSec, mtimeNsec: stamp.mtimeNsec, size: stamp.size,
                            lastUsedAt: now, harness: harness)
                    }
                }
            }
        }
        group.wait()
        let updates = diskUpdates.withLock { $0 }
        if !updates.isEmpty { updateDiskCache { $0.entries.merge(updates) { $1 } } }
        return appendOnDevice(to: results.withLock { map in map.keys.sorted().compactMap { map[$0] } })
    }

    private static func locateExecutable(_ name: String, in pathEntries: [String], homeDirectory: URL) -> String? {
        let fm = FileManager.default
        for dir in pathEntries {
            let candidate = URL(fileURLWithPath: expandTildePath(dir, homeDirectory: homeDirectory) ?? dir)
                .appendingPathComponent(name).path
            if fm.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    /// How `item` is signed in and which models it lists now, or nil for models when it didn't say.
    private static func ask(_ item: Located, pathEntries: [String]) -> (auth: Answer, models: [HarnessListedModel]?) {
        if let commands = AgentCommands.byAgent[item.descriptor.id], commands.models != nil {
            return ask(item, commands, pathEntries: pathEntries)
        }
        guard item.descriptor.harnessKind == .pi else {
            return (
                probeAuth(providerID: item.descriptor.id, executablePath: item.path, pathEntries: pathEntries),
                listModels(of: item, pathEntries: pathEntries)
            )
        }
        // Pi offers only the models it has a sign-in for, so one answer says both.
        do throws(ProbeFailure) {
            let result = try probe(
                executable: item.path, arguments: PiHarness.listModelsArguments,
                environment: environment(pathEntries: pathEntries), input: PiHarness.listModelsInput,
                timeoutSeconds: answerTimeout)
            guard let listed = PiHarness.listedModels(from: result.output) else {
                return ((.broken, reason(exitCode: result.exitCode, output: result.output)), nil)
            }
            return ((listed.models.isEmpty ? .unauthenticated : .authenticated, listed.provider), listed.models)
        } catch { return (answer(for: error), nil) }
    }

    private static func ask(
        _ item: Located, _ commands: AgentCommands, pathEntries: [String]
    ) -> (auth: Answer, models: [HarnessListedModel]?) {
        let env = environment(pathEntries: pathEntries)
        func answer<Value>(to question: AgentCommands.Question<Value>) throws(ProbeFailure) -> Value {
            let result = try probe(
                executable: item.path, arguments: question.arguments, environment: env, timeoutSeconds: answerTimeout)
            return question.read(result.exitCode, result.output)
        }
        do throws(ProbeFailure) {
            var auth: Answer = (.unknown, nil)
            if let signIn = commands.signIn { auth = try answer(to: signIn) }
            guard auth.status != .unauthenticated, let question = commands.models else { return (auth, nil) }
            let models = try answer(to: question)
            // An agent that only lists the models it can run is signed in when it has any.
            if commands.signIn == nil, !models.isEmpty { auth.status = .authenticated }
            return (auth, models.isEmpty ? nil : models)
        } catch { return (self.answer(for: error), nil) }
    }

    /// The models `item`'s own catalog lists now, or nil when it didn't say.
    private static func listModels(of item: Located, pathEntries: [String]) -> [HarnessListedModel]? {
        let models: [HarnessListedModel]
        switch item.descriptor.harnessKind {
        case .claudeCode:
            var env = environment(pathEntries: pathEntries)
            env["CLAUDE_CODE_DISABLE_CLAUDE_MDS"] = "1"
            let result = try? probe(
                executable: item.path, arguments: ClaudeCodeHarness.listModelsArguments, environment: env,
                input: ClaudeCodeHarness.listModelsInput, timeoutSeconds: answerTimeout)
            models = result.map { ClaudeCodeHarness.listedModels(from: $0.output) } ?? []
        case .codex: models = CodexHarness.listedModels()
        case .acp where item.descriptor.id == "antigravity":
            // The model list is independent of the sign-in for Ohm's isolated ACP profile.
            guard
                let result = try? probe(
                    executable: item.path, arguments: ["models"], environment: environment(pathEntries: pathEntries),
                    timeoutSeconds: answerTimeout), result.exitCode == 0
            else { return nil }
            models = AntigravityProfileSupport.listedModels(from: result.output)
        case .acp, .pi, .foundationModels: models = []
        }
        return models.isEmpty ? nil : models
    }

    /// Whether the program Ohm found runs, and its version. One that failed is asked again next time.
    private static func probeLaunch(_ item: Located, pathEntries: [String]) -> Launch {
        let now = Date()
        let cacheKey = SubprocessLifecycle.fileStatStamp(item.path)
        if let cacheKey, let cached = versionCache.withLock({ $0[cacheKey] }), cached.expiresAt > now {
            return .runs(version: cached.version)
        }
        do throws(ProbeFailure) {
            let env = environment(pathEntries: pathEntries)
            let result = try probe(
                executable: item.path, arguments: ["--version"], environment: env, timeoutSeconds: answerTimeout)
            let version = extractVersionString(from: result.output)
            if result.exitCode != 0, version == nil {
                return .broken(reason: reason(exitCode: result.exitCode, output: result.output))
            }
            if let question = AgentCommands.byAgent[item.descriptor.id]?.runsAgent {
                let check = try probe(
                    executable: item.path, arguments: question.arguments, environment: env,
                    timeoutSeconds: answerTimeout)
                guard question.read(check.exitCode, check.output) else {
                    return .broken(reason: "it isn't the \(item.descriptor.displayName) agent, or needs an update")
                }
            }
            if let cacheKey {
                versionCache.withLock { $0[cacheKey] = (version, now.addingTimeInterval(versionCacheTTL)) }
            }
            return .runs(version: version)
        } catch {
            switch error {
            case .timedOut: return .timedOut
            case .notStarted(let reason): return .broken(reason: reason)
            }
        }
    }

    private static func environment(pathEntries: [String]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        if !pathEntries.isEmpty { env["PATH"] = pathEntries.joined(separator: ":") }
        // A mise shim would first download what it stands for.
        env["MISE_OFFLINE"] = "1"
        return env
    }

    private static func answer(for failure: ProbeFailure) -> Answer {
        switch failure {
        case .timedOut: (.timedOut, nil)
        case .notStarted(let reason): (.broken, reason)
        }
    }

    /// Why a program that was found didn't run, as it says itself.
    private static func reason(exitCode: Int32, output: String) -> String {
        if let program = missingProgram(in: output) { return "\(program) is missing" }
        if exitCode == 128 + SIGKILL { return "macOS stopped it. Install it again" }
        let line = output.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return line.isEmpty ? "it stopped with code \(exitCode)" : ApprovalTextSanitizer.bounded(line, limit: 120)
    }
}

// MARK: - Local Provider Settings Service (Shared by Ohm.app and ohmd)

/// Persists provider enablement, custom instances, display names, default model/effort, and
/// optional custom CLI path/args under `~/Library/Application Support/Ohm/Ask/providers.json`,
/// storing API key secrets in Keychain and driving only the shared transports
/// (`CodexHarness`, `ClaudeCodeHarness`, `PiHarness`, `ACPHarness`).
public final class LocalProviderSettingsService: @unchecked Sendable {
    // MARK: - Static Variables

    private static let logger = Logger(subsystem: "app.ohm.browser", category: "ProviderSettings")
    private static let titleOverrides = ["claude": "Claude", "grok": "Grok Build", "custom": "Custom ACP"]
    private static let configDecoder = JSONDecoder()
    private static let configEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    /// Built-in catalog order.
    public static let catalogProviderIDs: [String] = [
        "codex", "claude", "antigravity", "pi", "opencode", "cursor", "grok", "kiro", "muse", "fx",
    ]
    private static let catalogProviderIDSet = Set(catalogProviderIDs)

    public static var catalogEntries: [RemoteProviderCatalogEntry] {
        catalogProviderIDs.compactMap { id in
            guard let descriptor = builtInDescriptor(id) else { return nil }
            return RemoteProviderCatalogEntry(
                id: id, title: displayTitle(for: id, fallback: descriptor.displayName),
                symbol: descriptor.symbolName, defaultBinary: descriptor.binaryCandidates.first ?? id,
                defaultArguments: defaultArguments(for: id, descriptor: descriptor),
                supportsCustomArguments: descriptor.supportsCustomArguments)
        }
    }

    public static var defaultStorageURL: URL {
        AntigravityProfileSupport.defaultBaseDirectory.appendingPathComponent("providers.json")
    }

    // MARK: - Variables

    private let storageURL: URL
    private let antigravityBaseDirectory: URL?
    private let userHomeDirectory: URL
    private let secretStore: any ProviderSecretStore
    private let catalog = HarnessModelCatalog()
    private let scanOverride: (@Sendable ([String: String], Bool) -> HarnessDiscoveryReport)?
    private let lock = Mutex<Void>(())
    private var _lastPersistenceError: String?
    private var unmigratedPlaintextProviderIDs: Set<String> = []
    private let isRefreshingBehind = Mutex(false)
    /// The last sign-in state of each agent with its own config folder, by provider, executable and folder.
    private let homeSignIns = Mutex<[String: (status: HarnessAuthStatus, detail: String?)]>([:])

    public var lastPersistenceError: String? { lock.withLock { _ in _lastPersistenceError } }

    // MARK: - Initializers

    public init(
        storageURL: URL = LocalProviderSettingsService.defaultStorageURL, antigravityBaseDirectory: URL? = nil,
        userHomeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        secretStore: (any ProviderSecretStore)? = nil,
        scanOverride: (@Sendable ([String: String], Bool) -> HarnessDiscoveryReport)? = nil
    ) {
        self.storageURL = storageURL
        self.antigravityBaseDirectory = antigravityBaseDirectory
        self.userHomeDirectory = userHomeDirectory
        self.secretStore =
            secretStore
            ?? (storageURL.standardizedFileURL == Self.defaultStorageURL.standardizedFileURL
                ? KeychainProviderSecretStore() : InMemoryProviderSecretStore())
        self.scanOverride = scanOverride
    }

    // MARK: - Actions

    public func loadConfig() -> MacProviderSettingsData {
        lock.withLock { _ in
            do {
                return try Self.withConfigFileLock(for: storageURL, createDirectory: false) {
                    try readConfigUnlocked(failOnCorrupt: false)
                }
            } catch {
                recordPersistenceError(error, context: "lock provider settings for read")
                return (try? readConfigUnlocked(failOnCorrupt: false, allowMigration: false))
                    ?? MacProviderSettingsData()
            }
        }
    }

    /// Scans local CLI harnesses and returns ONLY installed or user-added providers plus the full
    /// `+ Add provider` catalog.
    public func snapshot(forceRefresh: Bool = false) -> RemoteProviderSettingsSnapshot {
        let config = loadConfig()
        return buildSnapshot(config: config, report: runScan(config: config, forceRefresh: forceRefresh))
    }

    /// The Mac's providers as last known, without waiting for any agent to answer, which a paired device asks for.
    /// When that is out of date, or `forceRefresh`, one scan runs behind and the snapshot says so.
    public func latestSnapshot(forceRefresh: Bool = false) -> RemoteProviderSettingsSnapshot {
        guard scanOverride == nil else { return snapshot(forceRefresh: forceRefresh) }
        let config = loadConfig()
        let (report, isCurrent) = HarnessDiscovery.latest(customBinaryPaths: Self.customPaths(in: config))
        if forceRefresh || !isCurrent { refreshBehind(forceRefresh: forceRefresh) }
        return buildSnapshot(
            config: config, report: report, asksAgents: false, isRefreshing: isRefreshingBehind.withLock { $0 })
    }

    /// Applies `patch` atomically to disk and Keychain, logging and recording any persistence error.
    public func apply(_ patch: RemoteProviderSettingsPatch, forceRefresh: Bool = false)
        -> RemoteProviderSettingsSnapshot
    {
        do { return try applyOrThrow(patch, forceRefresh: forceRefresh) } catch {
            Self.logger.error(
                "Failed to apply provider settings patch: \(error.localizedDescription, privacy: .public)")
            return snapshot(forceRefresh: forceRefresh)
        }
    }

    /// Applies `patch` atomically to disk and Keychain, throwing if persistence fails.
    public func applyOrThrow(_ patch: RemoteProviderSettingsPatch, forceRefresh: Bool = false) throws
        -> RemoteProviderSettingsSnapshot
    {
        let (updated, antigravityToPrepare) = try lock.withLock { _ -> (MacProviderSettingsData, String?) in
            do {
                return try Self.withConfigFileLock(for: storageURL) {
                    var config = try readConfigUnlocked(failOnCorrupt: true)
                    let previousConfig = config
                    let change = Self.mutate(&config, with: patch)
                    var writtenSecret: (providerID: String, previous: String?, wasUnmigrated: Bool)?
                    if let write = change.secretWrite {
                        let previous = secretStore.read(for: write.providerID)
                        try secretStore.write(write.value, for: write.providerID)
                        writtenSecret = (
                            write.providerID, previous, unmigratedPlaintextProviderIDs.remove(write.providerID) != nil
                        )
                    }
                    do { try writeConfigUnlocked(config) } catch {
                        if let writtenSecret {
                            restoreSecret(writtenSecret.previous, for: writtenSecret.providerID)
                            if writtenSecret.wasUnmigrated {
                                unmigratedPlaintextProviderIDs.insert(writtenSecret.providerID)
                            }
                        }
                        throw error
                    }
                    if let deleteID = change.secretDeleteID {
                        do {
                            try secretStore.delete(for: deleteID)
                            unmigratedPlaintextProviderIDs.remove(deleteID)
                        } catch {
                            try? writeConfigUnlocked(previousConfig)
                            throw error
                        }
                    }
                    _lastPersistenceError = nil
                    return (config, change.prepareAntigravityID)
                }
            } catch {
                recordPersistenceError(error, context: "persist provider settings")
                throw error
            }
        }
        if let prepareID = antigravityToPrepare, let entry = updated.providers[prepareID] {
            _ = AntigravityProfileSupport.prepareProfile(
                instanceID: prepareID, authMethod: entry.authMethod, gcpProject: entry.gcpProject,
                gcpLocation: entry.gcpLocation, baseDirectory: antigravityBaseDirectory,
                userHomeDirectory: userHomeDirectory)
        }
        let shouldRescan =
            forceRefresh || patch.customBinaryPath != nil || patch.resetProvider == true
            || patch.addProviderKindID != nil || patch.authMethod != nil || patch.homePath != nil
            || patch.gcpProject != nil || patch.gcpLocation != nil || patch.apiKey != nil
        if shouldRescan { HarnessDiscovery.invalidateCache() }
        return buildSnapshot(config: updated, report: runScan(config: updated, forceRefresh: shouldRescan))
    }

    /// Returns enabled harnesses (built-in, user-added, and custom ACP instances) ready to construct
    /// transports via `DiscoveredHarness.makeTransport(...)`.
    public func enabledHarnesses(forceRefresh: Bool = false) -> [DiscoveredHarness] {
        let config = loadConfig()
        let report = runScan(config: config, forceRefresh: forceRefresh)
        let byID = Dictionary(report.harnesses.map { ($0.providerID, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        return orderedVisibleIDs(config: config, discoveredByID: byID).compactMap { id in
            let userConfig = config.providers[id] ?? ProviderUserConfig()
            guard userConfig.isEnabled,
                let harness = resolvedHarness(
                    id: id, userConfig: userConfig, discoveredByID: byID, discoveryPATH: report.discoveryPATH),
                seen.insert(harness.providerID).inserted
            else { return nil }
            return harness
        }
    }

    // MARK: - Helpers

    private struct PatchChange {
        var prepareAntigravityID: String?
        var secretWrite: (providerID: String, value: String)?
        var secretDeleteID: String?
    }

    private static func mutate(_ config: inout MacProviderSettingsData, with patch: RemoteProviderSettingsPatch)
        -> PatchChange
    {
        var change = PatchChange()
        if let defaultProviderID = patch.defaultProviderID {
            config.defaultProviderID = defaultProviderID.isEmpty ? nil : defaultProviderID
        }
        if let titleChoice = patch.titleChoice { config.titleChoice = titleChoice }

        if let addKind = trimmedNonEmpty(patch.addProviderKindID) {
            let newID = allocateInstanceID(for: addKind, existing: config)
            var entry = ProviderUserConfig(isEnabled: patch.isEnabled ?? true, baseKindID: addKind, isAdded: true)
            applyFields(of: patch, to: &entry)
            if addKind != "custom", newID != addKind, entry.displayNameOverride == nil {
                let base = displayTitle(
                    for: addKind,
                    fallback: HarnessProviderDescriptor.descriptor(forIDOrBinary: addKind)?.displayName ?? addKind)
                entry.displayNameOverride = "\(base) \(newID.split(separator: "-").last.map(String.init) ?? "2")"
            }
            config.providers[newID] = entry
            if !config.addedOrder.contains(newID) { config.addedOrder.append(newID) }
            if let normalizedKey = entry.apiKey { change.secretWrite = (newID, normalizedKey) }
            if addKind == "antigravity" { change.prepareAntigravityID = newID }
        } else if let providerID = patch.providerID {
            if patch.removeProvider == true {
                config.providers.removeValue(forKey: providerID)
                config.addedOrder.removeAll { $0 == providerID }
                if config.defaultProviderID == providerID { config.defaultProviderID = nil }
                change.secretDeleteID = providerID
            } else {
                var entry = config.providers[providerID] ?? ProviderUserConfig()
                if patch.resetProvider == true {
                    entry = ProviderUserConfig(
                        isEnabled: entry.isEnabled, baseKindID: entry.baseKindID, isAdded: entry.isAdded)
                    change.secretDeleteID = providerID
                }
                if let isEnabled = patch.isEnabled { entry.isEnabled = isEnabled }
                applyFields(of: patch, to: &entry)
                if patch.apiKey != nil {
                    change.secretWrite = entry.apiKey.map { (providerID, $0) }
                    change.secretDeleteID = entry.apiKey == nil ? providerID : nil
                }
                config.providers[providerID] = entry
                if (entry.baseKindID ?? providerID) == "antigravity",
                    patch.authMethod != nil || patch.gcpProject != nil || patch.gcpLocation != nil
                        || patch.resetProvider == true
                {
                    change.prepareAntigravityID = providerID
                }
            }
        }
        return change
    }

    private func refreshBehind(forceRefresh: Bool) {
        let starts = isRefreshingBehind.withLock { isRefreshing -> Bool in
            guard !isRefreshing else { return false }
            isRefreshing = true
            return true
        }
        guard starts else { return }
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            _ = snapshot(forceRefresh: forceRefresh)
            isRefreshingBehind.withLock { $0 = false }
        }
    }

    private func runScan(config: MacProviderSettingsData, forceRefresh: Bool) -> HarnessDiscoveryReport {
        let customPaths = Self.customPaths(in: config)
        return scanOverride?(customPaths, forceRefresh)
            ?? HarnessDiscovery.scan(customBinaryPaths: customPaths, checkAuth: true, useCache: !forceRefresh)
    }

    private static func customPaths(in config: MacProviderSettingsData) -> [String: String] {
        config.providers.reduce(into: [:]) { result, pair in
            if catalogProviderIDSet.contains(pair.key), let trimmed = trimmedNonEmpty(pair.value.customBinaryPath) {
                result[pair.key] = trimmed
            }
        }
    }

    private func homeSignIn(
        _ kindID: String, executablePath: String, home: String, discoveryPATH: [String], asksAgent: Bool
    ) -> (status: HarnessAuthStatus, detail: String?) {
        let key = "\(kindID)|\(executablePath)|\(home)"
        let known = homeSignIns.withLock { $0[key] } ?? (.unknown, nil)
        guard asksAgent else { return known }
        let answer = HarnessDiscovery.probeAuth(
            providerID: kindID, executablePath: executablePath, pathEntries: discoveryPATH, homePath: home)
        guard answer.status.isAnswer else { return known.status.isAnswer ? known : answer }
        homeSignIns.withLock { $0[key] = answer }
        return answer
    }

    private func orderedVisibleIDs(
        config: MacProviderSettingsData, discoveredByID: [String: DiscoveredHarness]
    ) -> [String] {
        var ids: [String] = []
        var seen = Set<String>()
        ids.reserveCapacity(Self.catalogProviderIDs.count + config.addedOrder.count)
        seen.reserveCapacity(Self.catalogProviderIDs.count + config.addedOrder.count)
        for id in Self.catalogProviderIDs {
            let userConfig = config.providers[id]
            let shown =
                discoveredByID[id] != nil || userConfig?.isAdded == true || userConfig?.isEnabled == false
                || userConfig?.customBinaryPath?.isEmpty == false
            if shown, seen.insert(id).inserted { ids.append(id) }
        }
        for id in config.addedOrder where config.providers[id] != nil && seen.insert(id).inserted { ids.append(id) }
        for id in config.providers.keys.sorted() where config.providers[id]?.isAdded == true && seen.insert(id).inserted
        {
            ids.append(id)
        }
        let onDeviceID = FoundationModelsHarness.providerID
        if discoveredByID[onDeviceID] != nil || config.providers[onDeviceID]?.isAdded == true,
            seen.insert(onDeviceID).inserted
        {
            ids.append(onDeviceID)
        }
        return ids
    }

    private static func applyFields(of patch: RemoteProviderSettingsPatch, to entry: inout ProviderUserConfig) {
        func assign(_ dst: inout String?, _ src: String?) { if let src { dst = trimmedNonEmpty(src) } }
        assign(&entry.displayNameOverride, patch.displayNameOverride)
        assign(&entry.defaultModelID, patch.defaultModelID)
        assign(&entry.defaultEffortID, patch.defaultEffortID)
        assign(&entry.customBinaryPath, patch.customBinaryPath)
        if let v = patch.customArguments { entry.customArguments = v.isEmpty ? nil : v }
        assign(&entry.authMethod, patch.authMethod)
        assign(&entry.homePath, patch.homePath)
        assign(&entry.gcpProject, patch.gcpProject)
        assign(&entry.gcpLocation, patch.gcpLocation)
        assign(&entry.apiKey, patch.apiKey)
    }

    private static func effectiveAuthMethod(baseKindID: String, raw: String?) -> String? {
        baseKindID == "antigravity" ? AntigravityProfileSupport.normalizedAuthMethod(raw) : raw
    }

    private static func homeEnvKey(for baseKindID: String) -> String? {
        baseKindID == "codex" ? "CODEX_HOME" : baseKindID == "claude" ? "CLAUDE_CONFIG_DIR" : nil
    }

    private func resolvedHarness(
        id: String, userConfig: ProviderUserConfig, discoveredByID: [String: DiscoveredHarness],
        discoveryPATH: [String] = [], asksAgents: Bool = true
    ) -> DiscoveredHarness? {
        let baseKindID = userConfig.baseKindID ?? id
        if baseKindID == FoundationModelsHarness.providerID {
            guard
                let base = discoveredByID[id] ?? discoveredByID[baseKindID]
                    ?? (scanOverride == nil && FoundationModelsHarness.isAvailable
                        ? FoundationModelsHarness.discoveredHarness() : nil)
            else { return nil }
            return DiscoveredHarness(
                name: base.name, executablePath: FoundationModelsHarness.builtinExecutablePath,
                authStatus: base.authStatus, providerID: id, baseKindID: baseKindID, version: base.version,
                authDetail: base.authDetail,
                displayNameOverride: userConfig.displayNameOverride ?? base.displayNameOverride)
        }
        let validCustomPath = HarnessDiscovery.expandTildePath(
            userConfig.customBinaryPath, homeDirectory: userHomeDirectory
        ).flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil }
        let base = discoveredByID[id] ?? (baseKindID != "custom" ? discoveredByID[baseKindID] : nil)
        guard let executablePath = validCustomPath ?? base?.executablePath else { return nil }

        let hasAPIKey = trimmedNonEmpty(userConfig.apiKey) != nil
        let profileDir =
            baseKindID == "antigravity"
            ? AntigravityProfileSupport.profileDirectory(for: id, baseDirectory: antigravityBaseDirectory) : nil
        let effectiveAuthMethod = Self.effectiveAuthMethod(baseKindID: baseKindID, raw: userConfig.authMethod)
        let expandedHome = HarnessDiscovery.expandTildePath(userConfig.homePath, homeDirectory: userHomeDirectory)
        let (extraEnv, strippedKeys): ([String: String], Set<String>) =
            if let profileDir {
                (
                    AntigravityProfileSupport.environment(
                        profileDir: profileDir, authMethod: effectiveAuthMethod, apiKey: userConfig.apiKey),
                    AntigravityProfileSupport.strippedEnvironmentKeys
                )
            } else if let expandedHome, let envKey = Self.homeEnvKey(for: baseKindID) {
                ([envKey: expandedHome], [])
            } else {
                ([:], [])
            }

        let resolvedAuth: (status: HarnessAuthStatus, detail: String?) =
            if let profileDir {
                AntigravityProfileSupport.probeAuth(
                    profileDir: profileDir, authMethod: effectiveAuthMethod, gcpProject: userConfig.gcpProject,
                    gcpLocation: userConfig.gcpLocation, hasAPIKey: hasAPIKey, userHomeDirectory: userHomeDirectory)
            } else if let base {
                if scanOverride == nil, Self.homeEnvKey(for: baseKindID) != nil, let expandedHome {
                    homeSignIn(
                        baseKindID, executablePath: executablePath, home: expandedHome, discoveryPATH: discoveryPATH,
                        asksAgent: asksAgents)
                } else {
                    (base.authStatus, base.authDetail)
                }
            } else {
                (.unknown, nil)
            }

        let defaultArgs =
            base?.customArguments
            ?? HarnessProviderDescriptor.descriptor(forIDOrBinary: baseKindID).map {
                Self.defaultArguments(for: baseKindID, descriptor: $0)
            } ?? []
        let rawBaseArgs = userConfig.customArguments ?? defaultArgs
        let resolvedArgs =
            profileDir.map {
                AntigravityProfileSupport.arguments(
                    profileDir: $0, baseArguments: rawBaseArgs.isEmpty ? ["acp"] : rawBaseArgs)
            } ?? (base != nil ? (userConfig.customArguments ?? base?.customArguments) : rawBaseArgs)

        let name =
            baseKindID == "custom"
            ? URL(fileURLWithPath: executablePath).lastPathComponent : (base?.name ?? baseKindID)
        return DiscoveredHarness(
            name: name, executablePath: executablePath, authStatus: resolvedAuth.status, providerID: id,
            baseKindID: baseKindID, version: base?.version, authDetail: resolvedAuth.detail,
            customArguments: resolvedArgs,
            displayNameOverride: userConfig.displayNameOverride ?? base?.displayNameOverride,
            authMethod: effectiveAuthMethod, homePath: userConfig.homePath, gcpProject: userConfig.gcpProject,
            gcpLocation: userConfig.gcpLocation, hasAPIKey: hasAPIKey, extraEnvironment: extraEnv,
            strippedEnvironmentKeys: strippedKeys, profileDirectoryPath: profileDir?.path,
            listedModels: base?.listedModels ?? [])
    }

    private func buildSnapshot(
        config: MacProviderSettingsData, report: HarnessDiscoveryReport, asksAgents: Bool = true,
        isRefreshing: Bool = false
    ) -> RemoteProviderSettingsSnapshot {
        let byID = Dictionary(report.harnesses.map { ($0.providerID, $0) }, uniquingKeysWith: { first, _ in first })
        var titleModels: [(model: ChatTitleModel, cost: Double)] = []
        let statuses: [RemoteProviderStatus] = orderedVisibleIDs(config: config, discoveredByID: byID).map { id in
            let userConfig = config.providers[id] ?? ProviderUserConfig()
            let baseKindID = userConfig.baseKindID ?? id
            let descriptor = Self.builtInDescriptor(baseKindID)
            let resolved = resolvedHarness(
                id: id, userConfig: userConfig, discoveredByID: byID, discoveryPATH: report.discoveryPATH,
                asksAgents: asksAgents)
            let listed = (byID[id] ?? byID[baseKindID])?.listedModels ?? []
            let models: [RemoteProviderModel] =
                descriptor.map { desc in
                    let catalogModels = catalog.models(for: desc.harnessKind, agentName: desc.id, listed: listed)
                    let hasSavedMatch =
                        userConfig.defaultModelID.map { saved in
                            catalogModels.contains { $0.id == saved }
                        } ?? false
                    return catalogModels.map { model in
                        let isDefault = hasSavedMatch ? (model.id == userConfig.defaultModelID) : model.isDefault
                        let effort = (isDefault ? userConfig.defaultEffortID : nil) ?? model.defaultEffort.rawValue
                        return RemoteProviderModel(
                            id: model.id, title: model.name,
                            efforts: model.efforts.map { RemoteProviderEffort(id: $0.rawValue, title: $0.title) },
                            defaultEffortID: effort, isDefault: isDefault)
                    }
                } ?? []
            let baseTitle = Self.displayTitle(for: baseKindID, fallback: descriptor?.displayName ?? "Custom ACP")
            let isBuiltInInstalled =
                (Self.catalogProviderIDSet.contains(id) || id == FoundationModelsHarness.providerID)
                && byID[id] != nil
            let status = RemoteProviderStatus(
                id: id, baseKindID: baseKindID,
                title: trimmedNonEmpty(userConfig.displayNameOverride) ?? baseTitle,
                displayNameOverride: userConfig.displayNameOverride,
                symbol: descriptor?.symbolName ?? "terminal",
                isInstalled: resolved != nil, isEnabled: userConfig.isEnabled, version: resolved?.version,
                authStatus: (resolved?.authStatus ?? .unavailable).rawValue, authDetail: resolved?.authDetail,
                signInHint: descriptor?.signInHint, detectedBinaryPath: resolved?.executablePath,
                customBinaryPath: userConfig.customBinaryPath,
                defaultArguments: descriptor.map { Self.defaultArguments(for: baseKindID, descriptor: $0) } ?? [],
                customArguments: userConfig.customArguments,
                supportsCustomArguments: descriptor?.supportsCustomArguments ?? true,
                isRemovable: userConfig.isAdded || !isBuiltInInstalled,
                defaultModelID: userConfig.defaultModelID, defaultEffortID: userConfig.defaultEffortID,
                authMethod: Self.effectiveAuthMethod(baseKindID: baseKindID, raw: userConfig.authMethod),
                homePath: userConfig.homePath, gcpProject: userConfig.gcpProject, gcpLocation: userConfig.gcpLocation,
                hasAPIKey: trimmedNonEmpty(userConfig.apiKey) != nil, models: models)
            titleModels += catalog.titleModels(of: status, listed: listed)
            return status
        }
        return RemoteProviderSettingsSnapshot(
            checkedAt: Date(), defaultProviderID: config.defaultProviderID, providers: statuses,
            catalog: Self.catalogEntries, isRefreshing: isRefreshing,
            // The cheapest first where catalogs have prices, else as each provider ranks its own.
            titleModels: titleModels.enumerated().sorted { ($0.element.cost, $0.offset) < ($1.element.cost, $1.offset) }
                .map(\.element.model),
            titleChoice: config.titleChoice ?? .automatic)
    }

    private static func builtInDescriptor(_ id: String) -> HarnessProviderDescriptor? {
        HarnessProviderDescriptor.builtIn.first { $0.id == id }
    }

    private static func allocateInstanceID(for kindID: String, existing: MacProviderSettingsData) -> String {
        if kindID == "custom" { return "custom-\(UUID().uuidString.prefix(6).lowercased())" }
        if existing.providers[kindID] == nil { return kindID }
        var n = 2
        while existing.providers["\(kindID)-\(n)"] != nil { n += 1 }
        return "\(kindID)-\(n)"
    }

    private static func displayTitle(for kindID: String, fallback: String) -> String {
        titleOverrides[kindID] ?? fallback
    }

    private static func defaultArguments(for kindID: String, descriptor: HarnessProviderDescriptor) -> [String] {
        kindID == "antigravity" ? ["acp"] : descriptor.defaultArguments
    }

    private static func withConfigFileLock<T>(
        for storageURL: URL, createDirectory: Bool = true, _ body: () throws -> T
    ) throws -> T {
        guard storageURL.isFileURL else { return try body() }
        let lockURL = storageURL.deletingLastPathComponent().appendingPathComponent(".providers.lock")
        return try withFileLock(at: lockURL, createDirectory: createDirectory, label: "provider config", body)
    }

    private func recordPersistenceError(_ error: Error, context: String) {
        _lastPersistenceError = error.localizedDescription
        Self.logger.error("Failed to \(context, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }

    private func restoreSecret(_ previous: String?, for providerID: String) {
        do {
            if let previous, !previous.isEmpty {
                try secretStore.write(previous, for: providerID)
            } else {
                try secretStore.delete(for: providerID)
            }
        } catch {
            Self.logger.error(
                "Failed to roll back Keychain secret for \(providerID, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    private func readConfigUnlocked(failOnCorrupt: Bool, allowMigration: Bool = true) throws -> MacProviderSettingsData
    {
        var decoded: MacProviderSettingsData
        do {
            decoded = try Self.configDecoder.decode(MacProviderSettingsData.self, from: Data(contentsOf: storageURL))
        } catch  where isMissingFileError(error) {
            return MacProviderSettingsData()
        } catch {
            recordPersistenceError(error, context: "read provider settings")
            if failOnCorrupt { throw error }
            return MacProviderSettingsData()
        }

        // Single pass: migrate/scrub legacy plaintext API keys into `secretStore`, then hydrate stored secrets.
        var needsRewrite = false
        var allMigrated = true
        for id in Array(decoded.providers.keys) {
            if allowMigration {
                if let legacyKey = decoded.providers[id]?.apiKey {
                    let result = migrateLegacyKey(id: id, rawKey: legacyKey)
                    decoded.providers[id]?.apiKey = result.scrubbedKey
                    if result.migrated { needsRewrite = true } else { allMigrated = false }
                } else {
                    unmigratedPlaintextProviderIDs.remove(id)
                }
            }
            guard !unmigratedPlaintextProviderIDs.contains(id) else { continue }
            if !allowMigration, trimmedNonEmpty(decoded.providers[id]?.apiKey) != nil { continue }
            if let stored = secretStore.read(for: id), !stored.isEmpty { decoded.providers[id]?.apiKey = stored }
        }
        if allowMigration, needsRewrite, allMigrated {
            do { try writeConfigUnlocked(decoded) } catch {
                recordPersistenceError(error, context: "rewrite scrubbed provider settings")
            }
        }
        return decoded
    }

    private func migrateLegacyKey(id: String, rawKey: String) -> (scrubbedKey: String?, migrated: Bool) {
        guard let trimmed = trimmedNonEmpty(rawKey) else {
            unmigratedPlaintextProviderIDs.remove(id)
            return (nil, true)
        }
        do {
            try secretStore.write(trimmed, for: id)
            unmigratedPlaintextProviderIDs.remove(id)
            return (nil, true)
        } catch {
            unmigratedPlaintextProviderIDs.insert(id)
            recordPersistenceError(error, context: "migrate API key for \(id)")
            return (trimmed, false)
        }
    }

    private func writeConfigUnlocked(_ config: MacProviderSettingsData) throws {
        try FileManager.default.createDirectory(
            at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var scrubbed = config
        for (id, entry) in config.providers {
            if unmigratedPlaintextProviderIDs.contains(id) {
                scrubbed.providers[id]?.apiKey = migrateLegacyKey(id: id, rawKey: entry.apiKey ?? "").scrubbedKey
            } else {
                scrubbed.providers[id]?.apiKey = nil
            }
        }
        try PrivateFile.replace(storageURL, with: Self.configEncoder.encode(scrubbed))
    }
}
