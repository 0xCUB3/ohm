import CryptoKit
import Darwin
import Foundation
import OSLog
import OhmCore
import Security
import Synchronization

private func isMissingFileError(_ error: Error) -> Bool {
    let nsError = error as NSError
    if nsError.domain == NSCocoaErrorDomain {
        if nsError.code == NSFileReadNoSuchFileError || nsError.code == NSFileNoSuchFileError {
            return true
        }
    } else if nsError.domain == NSPOSIXErrorDomain, nsError.code == Int(ENOENT) {
        return true
    }
    if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
        return isMissingFileError(underlying)
    }
    return false
}

@discardableResult
private func withFileLock<T>(
    at lockURL: URL,
    createDirectory: Bool = true,
    label: String = "file",
    directoryAttributes: [FileAttributeKey: Any]? = nil,
    _ body: () throws -> T
) throws -> T {
    guard lockURL.isFileURL else {
        return try body()
    }
    let dir = lockURL.deletingLastPathComponent()
    if createDirectory {
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: directoryAttributes
        )
    } else if !FileManager.default.fileExists(atPath: dir.path) {
        return try body()
    }
    let fd = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard fd >= 0 else {
        let code = errno
        throw NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(code),
            userInfo: [
                NSFilePathErrorKey: lockURL.path,
                NSLocalizedDescriptionKey:
                    "Failed to open \(label) lock file: \(String(cString: strerror(code)))",
            ]
        )
    }
    defer {
        flock(fd, LOCK_UN)
        close(fd)
    }
    while flock(fd, LOCK_EX) != 0 {
        if errno == EINTR { continue }
        let code = errno
        throw NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(code),
            userInfo: [
                NSFilePathErrorKey: lockURL.path,
                NSLocalizedDescriptionKey:
                    "Failed to acquire \(label) lock: \(String(cString: strerror(code)))",
            ]
        )
    }
    return try body()
}

public enum AntigravityProfileSupport {
    private static let logger = Logger(subsystem: "app.ohm.browser", category: "AntigravityProfile")
    private static let profileLock = NSLock()

    public static let strippedEnvironmentKeys: Set<String> = [
        "GEMINI_API_KEY",
        "GOOGLE_API_KEY",
        "GOOGLE_APPLICATION_CREDENTIALS",
        "GOOGLE_CLOUD_PROJECT",
        "GOOGLE_CLOUD_LOCATION",
        "GOOGLE_CLOUD_QUOTA_PROJECT",
        "GOOGLE_GENAI_USE_VERTEXAI",
        "GCLOUD_PROJECT",
        "CLOUDSDK_CORE_PROJECT",
        "AGY_ACP_CCPA_PROJECT",
        "AGY_ACP_ENABLE_OAUTH",
        "GEMINI_HOME",
        "AGY_ACP_FORCE_FILE_STORAGE",
        "AGY_CLI_FORCE_FILE_TOKEN_STORAGE",
        "AGY_CLI_DISABLE_AUTO_UPDATE",
        "PYTHONUNBUFFERED",
    ]

    public static var defaultBaseDirectory: URL {
        let appSupport =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                "Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("Ohm/Ask", isDirectory: true)
    }

    public static func sanitizedInstanceSegment(_ instanceID: String) -> String {
        let trimmed = instanceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "antigravity" }
        let safe = trimmed.unicodeScalars.map { scalar -> Character in
            let ch = Character(scalar)
            if ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_" || ch == ".") {
                return ch
            }
            return "-"
        }
        let result = String(safe).trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return result.isEmpty ? "antigravity" : result
    }

    public static func profileDirectory(
        for instanceID: String,
        baseDirectory: URL? = nil
    ) -> URL {
        let base = baseDirectory ?? defaultBaseDirectory
        return
            base
            .appendingPathComponent("providers", isDirectory: true)
            .appendingPathComponent("antigravity", isDirectory: true)
            .appendingPathComponent(sanitizedInstanceSegment(instanceID), isDirectory: true)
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

    public static func lockFileURL(for profileDir: URL) -> URL {
        profileDir.appendingPathComponent(".profile.lock")
    }

    public static func globalTokenFileURL(
        userHomeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        userHomeDirectory
            .appendingPathComponent(".gemini", isDirectory: true)
            .appendingPathComponent("antigravity-acp", isDirectory: true)
            .appendingPathComponent("antigravity-oauth-token")
    }

    public static func settingsJSONData(
        authMethod: String,
        gcpProject: String? = nil,
        gcpLocation: String? = nil
    ) -> Data? {
        // Ohm answers what the agent asks, in Full Access too. Asking outranks any rule that would allow without it.
        let asked = ["command", "unsandboxed", "write_file", "read_url", "execute_url", "mcp"].map { "\($0)(*)" }
        var root: [String: Any] = [
            "auth": ["type": authMethod], "permissions": ["ask": asked], "toolPermission": "request-review",
        ]
        var gcp: [String: String] = [:]
        if let project = gcpProject?.trimmingCharacters(in: .whitespacesAndNewlines), !project.isEmpty {
            gcp["project"] = project
        }
        if let location = gcpLocation?.trimmingCharacters(in: .whitespacesAndNewlines), !location.isEmpty {
            gcp["location"] = location
        }
        if !gcp.isEmpty {
            root["gcp"] = gcp
        }
        return try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }

    /// Creates the per-instance Antigravity profile directory, writes `settings.json` (without API keys),
    /// and copies `~/.gemini/antigravity-acp/antigravity-oauth-token` once with `0600` permissions if present
    /// and the user has not explicitly signed out of this Ohm profile.
    @discardableResult
    public static func prepareProfile(
        instanceID: String,
        authMethod: String? = nil,
        gcpProject: String? = nil,
        gcpLocation: String? = nil,
        baseDirectory: URL? = nil,
        userHomeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        let profileDir = profileDirectory(for: instanceID, baseDirectory: baseDirectory)
        return prepareProfileDirectory(
            profileDir,
            authMethod: authMethod,
            gcpProject: gcpProject,
            gcpLocation: gcpLocation,
            userHomeDirectory: userHomeDirectory
        )
    }

    @discardableResult
    public static func prepareProfileDirectory(
        _ profileDir: URL,
        authMethod: String? = nil,
        gcpProject: String? = nil,
        gcpLocation: String? = nil,
        userHomeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        profileLock.withLock {
            let dirAttrs: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
            do {
                try withFileLock(
                    at: lockFileURL(for: profileDir),
                    createDirectory: true,
                    label: "Antigravity profile",
                    directoryAttributes: dirAttrs
                ) {
                    let fm = FileManager.default
                    let acpDir = acpDirectory(for: profileDir)
                    for dir in [profileDir, acpDir] {
                        do {
                            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: dirAttrs)
                            try fm.setAttributes(dirAttrs, ofItemAtPath: dir.path)
                        } catch {
                            logger.error(
                                "Failed to prepare Antigravity directory \(dir.path, privacy: .public): \(error.localizedDescription, privacy: .public)"
                            )
                        }
                    }

                    let effectiveMethod = normalizedAuthMethod(authMethod)
                    let settingsURL = settingsFileURL(for: profileDir)
                    if let data = settingsJSONData(
                        authMethod: effectiveMethod,
                        gcpProject: gcpProject,
                        gcpLocation: gcpLocation
                    ) {
                        do {
                            try data.write(to: settingsURL, options: .atomic)
                            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: settingsURL.path)
                        } catch {
                            logger.error(
                                "Failed to write Antigravity settings: \(error.localizedDescription, privacy: .public)")
                        }
                    }

                    let tokenURL = tokenFileURL(for: profileDir)
                    let markerURL = signedOutMarkerURL(for: profileDir)
                    let globalTokenURL = globalTokenFileURL(userHomeDirectory: userHomeDirectory)
                    if !fm.fileExists(atPath: tokenURL.path),
                        !fm.fileExists(atPath: markerURL.path),
                        fm.fileExists(atPath: globalTokenURL.path)
                    {
                        do {
                            let data = try Data(contentsOf: globalTokenURL)
                            try data.write(to: tokenURL, options: .atomic)
                            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenURL.path)
                        } catch {
                            logger.error(
                                "Failed to copy global Antigravity token: \(error.localizedDescription, privacy: .public)"
                            )
                        }
                    }
                }
            } catch {
                logger.error(
                    "Failed to lock Antigravity profile \(profileDir.path, privacy: .public): \(error.localizedDescription, privacy: .public)"
                )
            }

            return profileDir
        }
    }

    public static func markSignedOut(profileDir: URL) throws {
        try profileLock.withLock {
            let dirAttrs: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
            try withFileLock(
                at: lockFileURL(for: profileDir),
                createDirectory: true,
                label: "Antigravity profile",
                directoryAttributes: dirAttrs
            ) {
                let fm = FileManager.default
                let acpDir = acpDirectory(for: profileDir)
                try fm.createDirectory(
                    at: acpDir,
                    withIntermediateDirectories: true,
                    attributes: dirAttrs
                )
                // Write the signed-out marker before removing the token so readers always treat
                // the profile as signed out even if token removal fails.
                let markerURL = signedOutMarkerURL(for: profileDir)
                try Data().write(to: markerURL, options: .atomic)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: markerURL.path)

                let tokenURL = tokenFileURL(for: profileDir)
                do {
                    try fm.removeItem(at: tokenURL)
                } catch  where isMissingFileError(error) {
                    // Token already absent.
                }
            }
        }
    }

    public static func clearSignedOutMarkerOrThrow(profileDir: URL) throws {
        try profileLock.withLock {
            try withFileLock(
                at: lockFileURL(for: profileDir),
                createDirectory: false,
                label: "Antigravity profile"
            ) {
                do {
                    try FileManager.default.removeItem(at: signedOutMarkerURL(for: profileDir))
                } catch  where isMissingFileError(error) {
                    // Marker already absent.
                }
            }
        }
    }

    public static func normalizedAuthMethod(_ raw: String?) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let valid = AntigravityAuthMethod(rawValue: trimmed) {
            return valid.rawValue
        }
        return AntigravityAuthMethod.oauthPersonal.rawValue
    }

    public static func arguments(profileDir: URL, baseArguments: [String] = ["acp"]) -> [String] {
        if baseArguments.contains("--gemini-dir") {
            return baseArguments
        }
        var args = ["acp", "--gemini-dir", profileDir.path, "--app-data-dir", "antigravity-acp"]
        let extra: ArraySlice<String>
        if baseArguments.first == "acp" {
            extra = baseArguments.dropFirst()
        } else {
            extra = baseArguments[...]
        }
        args.append(contentsOf: extra)
        return args
    }

    public static func environment(
        profileDir: URL,
        authMethod: String? = nil,
        apiKey: String? = nil,
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        let effectiveMethod = normalizedAuthMethod(authMethod)
        var env: [String: String] = [
            "GEMINI_HOME": profileDir.path,
            "AGY_ACP_FORCE_FILE_STORAGE": "1",
            "AGY_CLI_DISABLE_AUTO_UPDATE": "true",
            "PYTHONUNBUFFERED": "1",
        ]
        if effectiveMethod == AntigravityAuthMethod.oauthPersonal.rawValue {
            let existingSSH = baseEnvironment["SSH_CONNECTION"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            env["SSH_CONNECTION"] = (existingSSH?.isEmpty == false) ? existingSSH! : "127.0.0.1 0 127.0.0.1 0"
            env["AGY_CLI_FORCE_FILE_TOKEN_STORAGE"] = "1"
        }
        let cleanKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !cleanKey.isEmpty {
            if effectiveMethod == AntigravityAuthMethod.geminiAPIKey.rawValue {
                env["GEMINI_API_KEY"] = cleanKey
            } else if effectiveMethod == AntigravityAuthMethod.agentPlatform.rawValue {
                env["GOOGLE_API_KEY"] = cleanKey
            }
        }
        return env
    }

    public static func probeAuth(
        profileDir: URL,
        authMethod: String? = nil,
        gcpProject: String? = nil,
        gcpLocation: String? = nil,
        hasAPIKey: Bool = false,
        userHomeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> (status: HarnessAuthStatus, detail: String?) {
        let fm = FileManager.default
        let effectiveMethod = AntigravityAuthMethod(rawValue: normalizedAuthMethod(authMethod)) ?? .oauthPersonal
        let hasProject = !(gcpProject?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasLocation = !(gcpLocation?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasToken = profileLock.withLock {
            let check = {
                // Signed-out marker is authoritative even if a stale profile token file remains.
                if fm.fileExists(atPath: signedOutMarkerURL(for: profileDir).path) {
                    return false
                }
                return fm.fileExists(atPath: tokenFileURL(for: profileDir).path)
                    || fm.fileExists(atPath: globalTokenFileURL(userHomeDirectory: userHomeDirectory).path)
            }
            // Skip creating the profile directory or lock file during read-only probes.
            guard fm.fileExists(atPath: profileDir.path) else {
                return check()
            }
            do {
                return try withFileLock(
                    at: lockFileURL(for: profileDir),
                    createDirectory: false,
                    label: "Antigravity profile",
                    check
                )
            } catch {
                logger.error(
                    "Failed to lock Antigravity profile for auth probe: \(error.localizedDescription, privacy: .public)"
                )
                return check()
            }
        }

        switch effectiveMethod {
        case .geminiAPIKey:
            return hasAPIKey ? (.configured, "API key") : (.unauthenticated, nil)
        case .agentPlatform:
            if hasAPIKey {
                return (.configured, "API key")
            }
            if hasProject && hasLocation, let project = gcpProject?.trimmingCharacters(in: .whitespacesAndNewlines) {
                return (.configured, "Vertex AI · \(project)")
            }
            return (.unauthenticated, nil)
        case .oauthBusiness:
            if hasToken {
                return (.authenticated, "Gemini Enterprise")
            }
            return (.unauthenticated, nil)
        case .oauthPersonal:
            if hasToken {
                return (.authenticated, "Google account")
            }
            return (.unauthenticated, nil)
        }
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
        case .keychainFailure(let operation, let status):
            return "Keychain \(operation) failed (OSStatus \(status))."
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

    public init(service: String = KeychainProviderSecretStore.defaultService) {
        self.service = service
    }

    public func read(for providerID: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: providerID,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
            let data = result as? Data
        else { return nil }
        let value = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (value?.isEmpty == false) ? value : nil
    }

    public func write(_ secret: String?, for providerID: String) throws {
        let trimmed = secret?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else {
            try delete(for: providerID)
            return
        }
        let data = Data(trimmed.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: providerID,
        ]
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

        let addStatus = SecItemAdd(attributes as CFDictionary, nil)
        if addStatus == errSecSuccess { return }
        if addStatus == errSecDuplicateItem {
            let updateStatus = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            guard updateStatus == errSecSuccess else {
                throw ProviderSecretStoreError.keychainFailure(operation: "update", status: updateStatus)
            }
            return
        }
        throw ProviderSecretStoreError.keychainFailure(operation: "add", status: addStatus)
    }

    public func delete(for providerID: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: providerID,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ProviderSecretStoreError.keychainFailure(operation: "delete", status: status)
        }
    }
}

/// Thread-safe in-memory secret store used by unit tests so SwiftPM tests never
/// prompt macOS Keychain.
public final class InMemoryProviderSecretStore: ProviderSecretStore {
    private let secrets: Mutex<[String: String]>

    public init(initial: [String: String] = [:]) {
        self.secrets = Mutex(initial)
    }

    public func read(for providerID: String) -> String? {
        secrets.withLock { $0[providerID] }
    }

    public func write(_ secret: String?, for providerID: String) throws {
        let trimmed = secret?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        secrets.withLock {
            if trimmed.isEmpty {
                $0.removeValue(forKey: providerID)
            } else {
                $0[providerID] = trimmed
            }
        }
    }

    public func delete(for providerID: String) throws {
        secrets.withLock { _ = $0.removeValue(forKey: providerID) }
    }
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
        name: String,
        executablePath: String,
        authStatus: HarnessAuthStatus,
        providerID: String? = nil,
        baseKindID: String? = nil,
        version: String? = nil,
        authDetail: String? = nil,
        customArguments: [String]? = nil,
        displayNameOverride: String? = nil,
        authMethod: String? = nil,
        homePath: String? = nil,
        gcpProject: String? = nil,
        gcpLocation: String? = nil,
        hasAPIKey: Bool = false,
        extraEnvironment: [String: String] = [:],
        strippedEnvironmentKeys: Set<String> = [],
        profileDirectoryPath: String? = nil,
        listedModels: [HarnessListedModel] = []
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

    public var effectiveBaseKindID: String {
        baseKindID ?? providerID
    }

    public var isAntigravity: Bool {
        effectiveBaseKindID == "antigravity" || providerID == "antigravity"
    }

    public var harnessKind: HarnessKind {
        if let descriptor = HarnessProviderDescriptor.descriptor(forIDOrBinary: effectiveBaseKindID)
            ?? HarnessProviderDescriptor.descriptor(forIDOrBinary: providerID)
            ?? HarnessProviderDescriptor.descriptor(forIDOrBinary: name)
        {
            return descriptor.harnessKind
        }
        return .acp
    }

    public var displayName: String {
        if let override = displayNameOverride?.trimmingCharacters(in: .whitespacesAndNewlines), !override.isEmpty {
            return override
        }
        if let descriptor = HarnessProviderDescriptor.descriptor(forIDOrBinary: effectiveBaseKindID)
            ?? HarnessProviderDescriptor.descriptor(forIDOrBinary: providerID)
            ?? HarnessProviderDescriptor.descriptor(forIDOrBinary: name)
        {
            return descriptor.displayName
        }
        return name
    }

    public var acpArguments: [String] {
        if let customArguments {
            return customArguments
        }
        let baseName = URL(fileURLWithPath: executablePath).lastPathComponent.lowercased()
        if isAntigravity && (baseName == "antigravity" || baseName == "agy" || baseName == "antigravity-acp") {
            return ["acp"]
        }
        if let descriptor = HarnessProviderDescriptor.descriptor(forIDOrBinary: effectiveBaseKindID)
            ?? HarnessProviderDescriptor.descriptor(forIDOrBinary: providerID)
            ?? HarnessProviderDescriptor.descriptor(forIDOrBinary: name)
        {
            return descriptor.defaultArguments
        }
        return []
    }

    /// Captures the runtime, configuration, and credential inputs that determine
    /// whether a cached transport can safely be reused across turns.
    public func runtimeFingerprint(credentialEpoch: Int = 0) -> HarnessRuntimeFingerprint {
        var hasher = SHA256()
        for key in extraEnvironment.keys.sorted() {
            hasher.update(data: Data(key.utf8))
            hasher.update(data: Data([0]))
            hasher.update(data: Data((extraEnvironment[key] ?? "").utf8))
            hasher.update(data: Data([0xFF]))
        }
        for key in strippedEnvironmentKeys.sorted() {
            hasher.update(data: Data(key.utf8))
            hasher.update(data: Data([0xFE]))
        }
        return HarnessRuntimeFingerprint(
            providerID: providerID,
            credentialEpoch: credentialEpoch,
            executablePath: executablePath,
            authMethod: authMethod,
            homePath: homePath,
            customArguments: customArguments,
            gcpProject: gcpProject,
            gcpLocation: gcpLocation,
            hasAPIKey: hasAPIKey,
            environmentDigest: Data(hasher.finalize())
        )
    }

    /// Constructs the on-demand CLI transport for this harness so `OhmMacAskBackend`, `ohm`, and `ohmd` share one factory.
    /// `ohmMCPBaseArgs` starts the agent's own `ohm`, such as for one chat of `ohmd`.
    public func makeTransport(
        ohmBinaryPath: String = OhmCLIArgParser.currentExecutablePath(), ohmMCPBaseArgs: [String] = ["mcp"]
    ) -> any HarnessTransport {
        switch harnessKind {
        case .claudeCode:
            var resolvedExtraEnv = extraEnvironment
            if resolvedExtraEnv["CLAUDE_CONFIG_DIR"] == nil,
                let expandedHome = HarnessDiscovery.expandTildePath(homePath)
            {
                resolvedExtraEnv["CLAUDE_CONFIG_DIR"] = expandedHome
            }
            return ClaudeCodeHarness(
                executablePath: executablePath,
                ohmBinaryPath: ohmBinaryPath,
                ohmMCPBaseArgs: ohmMCPBaseArgs,
                extraEnvironment: resolvedExtraEnv
            )
        case .codex:
            var resolvedExtraEnv = extraEnvironment
            if resolvedExtraEnv["CODEX_HOME"] == nil,
                let expandedHome = HarnessDiscovery.expandTildePath(homePath)
            {
                resolvedExtraEnv["CODEX_HOME"] = expandedHome
            }
            return CodexHarness(
                executablePath: executablePath,
                mode: .appServer,
                ohmBinaryPath: ohmBinaryPath,
                ohmMCPBaseArgs: ohmMCPBaseArgs,
                extraEnvironment: resolvedExtraEnv
            )
        case .pi:
            return PiHarness(
                executablePath: executablePath, ohmBinaryPath: ohmBinaryPath, ohmMCPBaseArgs: ohmMCPBaseArgs,
                extraEnvironment: extraEnvironment)
        case .acp, .foundationModels, .swiftLite:
            var args = acpArguments
            var resolvedAuthMethod = authMethod
            var resolvedExtraEnv = extraEnvironment
            var resolvedStrippedEnv = strippedEnvironmentKeys

            if isAntigravity {
                let profileDir: URL
                if let profileDirectoryPath, !profileDirectoryPath.isEmpty {
                    profileDir = AntigravityProfileSupport.prepareProfileDirectory(
                        URL(fileURLWithPath: profileDirectoryPath, isDirectory: true),
                        authMethod: authMethod,
                        gcpProject: gcpProject,
                        gcpLocation: gcpLocation
                    )
                } else {
                    profileDir = AntigravityProfileSupport.prepareProfile(
                        instanceID: providerID,
                        authMethod: authMethod,
                        gcpProject: gcpProject,
                        gcpLocation: gcpLocation
                    )
                }
                let method = AntigravityProfileSupport.normalizedAuthMethod(authMethod)
                resolvedAuthMethod = method
                args = AntigravityProfileSupport.arguments(profileDir: profileDir, baseArguments: args)
                if resolvedExtraEnv.isEmpty {
                    resolvedExtraEnv = AntigravityProfileSupport.environment(
                        profileDir: profileDir,
                        authMethod: method
                    )
                }
                if resolvedStrippedEnv.isEmpty {
                    resolvedStrippedEnv = AntigravityProfileSupport.strippedEnvironmentKeys
                }
            }

            // fx only runs in Full Access. Set in the session instead, the mode would be saved as the person's own.
            if effectiveBaseKindID == "fx" { resolvedExtraEnv["FX_PERMISSION_MODE"] = "full-access" }

            return ACPHarness(
                executablePath: executablePath,
                arguments: args,
                displayName: displayName,
                ohmExecutablePath: ohmBinaryPath,
                ohmMCPBaseArgs: ohmMCPBaseArgs,
                authMethodID: resolvedAuthMethod,
                extraEnvironment: resolvedExtraEnv,
                strippedEnvironmentKeys: resolvedStrippedEnv,
                guardSetup: ACPGuard.byAgent[effectiveBaseKindID]
            )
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
        return harnesses.first(where: { $0.name == name || $0.providerID == canonical })?.executablePath
    }
}

/// Discovers installed on-demand CLI harnesses (`claude`, `codex`, `pi`, and ACP agents such as Antigravity)
/// using the user's real login shell PATH. Runs only on demand; spawns no background processes.
public enum HarnessDiscovery {
    // MARK: - Static Variables

    /// How running a found program went.
    private enum Launch: Sendable {
        case runs(version: String?)
        case broken(reason: String)
        case timedOut
    }

    enum ProbeFailure: Error {
        case timedOut
        case notStarted(reason: String)
    }

    private typealias Answer = (status: HarnessAuthStatus, detail: String?)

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

    private typealias Located = (index: Int, descriptor: HarnessProviderDescriptor, binary: String, path: String)

    private static let cacheTTL: TimeInterval = 30.0
    private static let versionCacheTTL: TimeInterval = 300.0
    /// How long an agent may take to answer. A first start after an update can take seconds.
    private static let answerTimeout: TimeInterval = 10.0
    private static let shellRCFiles = [
        ".zshrc",
        ".zprofile",
        ".zshenv",
        ".bashrc",
        ".bash_profile",
        ".profile",
        ".config/fish/config.fish",
    ]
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
    }

    public static func scan(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        pathEntriesOverride: [String]? = nil,
        customBinaryPaths: [String: String] = [:],
        checkAuth: Bool = true,
        useCache: Bool = true
    ) -> HarnessDiscoveryReport {
        let home = homeDirectory.standardizedFileURL
        let shell = resolveLoginShell()
        func discover(in pathEntries: [String]) -> HarnessDiscoveryReport {
            HarnessDiscoveryReport(
                loginShell: shell, discoveryPATH: pathEntries,
                harnesses: discoverHarnesses(
                    in: pathEntries, homeDirectory: home, customBinaryPaths: customBinaryPaths, checkAuth: checkAuth))
        }
        if let pathEntriesOverride { return discover(in: pathEntriesOverride) }

        let cacheKey = scanKey(home: home, customBinaryPaths: customBinaryPaths, checkAuth: checkAuth)
        if useCache, let hit = scanCache.withLock({ $0[cacheKey] }), hit.expiresAt > Date() {
            return hit.report
        }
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
        let pathEntries =
            pathCache.withLock { $0["\(shell)|\(home.path)"]?.entries } ?? assumedPATH(homeDirectory: home)
        let harnesses = locate(in: pathEntries, homeDirectory: home, customBinaryPaths: customBinaryPaths).map {
            item in
            lastKnown.withLock { $0[knownKey(item)] }
                ?? DiscoveredHarness(
                    name: item.binary, executablePath: item.path, authStatus: .unknown, providerID: item.descriptor.id)
        }
        return (HarnessDiscoveryReport(loginShell: shell, discoveryPATH: pathEntries, harnesses: harnesses), false)
    }

    private static func scanKey(home: URL, customBinaryPaths: [String: String], checkAuth: Bool) -> String {
        let custom = customBinaryPaths.keys.sorted().map { "\($0)=\(customBinaryPaths[$0] ?? "")" }
        return "\(home.path)|\(checkAuth)|\(custom.joined(separator: ";"))"
    }

    private static func knownKey(_ item: Located) -> String { "\(item.descriptor.id)|\(item.path)" }

    /// Resolves the user's login shell via `getpwuid_r(getuid(), ...)`.
    public static func resolveLoginShell() -> String {
        var pwd = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var bufSize = sysconf(_SC_GETPW_R_SIZE_MAX)
        if bufSize <= 0 { bufSize = 4096 }
        var buffer = [CChar](repeating: 0, count: Int(bufSize))
        let status = buffer.withUnsafeMutableBufferPointer { ptr in
            getpwuid_r(getuid(), &pwd, ptr.baseAddress, ptr.count, &result)
        }
        if status == 0, let pw = result, let cShell = pw.pointee.pw_shell {
            let shell = String(cString: cShell)
            if !shell.isEmpty { return shell }
        }
        return "/bin/zsh"
    }

    public static func shellRCStamp(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        let home = homeDirectory.standardizedFileURL.path
        return shellRCFiles.map { relative in
            let path = "\(home)/\(relative)"
            return SubprocessLifecycle.fileStatStamp(path) ?? "\(relative):missing"
        }.joined(separator: ";")
    }

    public static func captureLoginPATH(
        shell: String = resolveLoginShell(),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        useCache: Bool = true
    ) -> [String] {
        let key = "\(shell)|\(homeDirectory.standardizedFileURL.path)"
        let stamp = shellRCStamp(homeDirectory: homeDirectory)
        if useCache, let hit = pathCache.withLock({ $0[key] }), hit.rcStamp == stamp {
            return hit.entries
        }
        let raw = shellPATH(shell)
        let entries = deduplicated(
            (raw ?? "").split(separator: ":").map(String.init) + assumedPATH(homeDirectory: homeDirectory))
        // A shell too busy to answer says nothing about PATH, so the next scan asks it again.
        if raw != nil { pathCache.withLock { $0[key] = (stamp, entries) } }
        return entries
    }

    /// The PATH Terminal has. fnm, nvm and mise are set up in files only an interactive shell reads, so it is asked as
    /// one first. Startup files can print too, so the answer is what stands between two marks.
    private static func shellPATH(_ shell: String) -> String? {
        let mark = "__OHM_PATH__"
        for candidate in deduplicated([shell, "/bin/zsh"]) {
            for (flags, timeout) in [("-ilc", 5.0), ("-lc", 2.0)] {
                let answer = try? probe(
                    executable: candidate, arguments: [flags, "echo \(mark); /usr/bin/printenv PATH; echo \(mark)"],
                    environment: ProcessInfo.processInfo.environment.merging(["TERM": "dumb"]) { $1 },
                    timeoutSeconds: timeout)
                let parts = answer?.output.components(separatedBy: mark) ?? []
                let path = parts.count > 2 ? parts[parts.count - 2].trimmingCharacters(in: .whitespacesAndNewlines) : ""
                if !path.isEmpty { return path }
            }
        }
        return nil
    }

    /// Where agents are usually installed, for when the login shell hasn't said.
    private static func assumedPATH(homeDirectory: URL) -> [String] {
        var entries: [String] = []
        if let envPath = ProcessInfo.processInfo.environment["PATH"] {
            entries.append(contentsOf: envPath.split(separator: ":").map(String.init))
        }
        let home = homeDirectory.path
        entries.append(contentsOf: [
            "\(home)/.local/bin",
            "\(home)/.bun/bin",
            "\(home)/.cargo/bin",
            "\(home)/.volta/bin",
            "\(home)/.asdf/shims",
            "\(home)/.local/share/mise/shims",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
        ])
        return deduplicated(entries)
    }

    private static func deduplicated(_ entries: [String]) -> [String] {
        var seen: Set<String> = []
        return entries.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    // MARK: - Helpers

    private static func locate(
        in pathEntries: [String], homeDirectory: URL, customBinaryPaths: [String: String]
    ) -> [Located] {
        var found: [Located] = []
        let descriptors = HarnessProviderDescriptor.builtIn.filter { HarnessKind.agents.contains($0.harnessKind) }
        for (index, descriptor) in descriptors.enumerated() {
            if let rawCustom = customBinaryPaths[descriptor.id]?.trimmingCharacters(in: .whitespacesAndNewlines),
                !rawCustom.isEmpty
            {
                let expanded =
                    rawCustom.hasPrefix("~/")
                    ? homeDirectory.path + String(rawCustom.dropFirst(1))
                    : rawCustom
                if FileManager.default.isExecutableFile(atPath: expanded) {
                    let binary = URL(fileURLWithPath: expanded).lastPathComponent
                    found.append((index, descriptor, binary, expanded))
                    continue
                }
            }
            for candidate in descriptor.binaryCandidates {
                if let resolved = locateExecutable(candidate, in: pathEntries, homeDirectory: homeDirectory) {
                    found.append((index, descriptor, candidate, resolved))
                    break
                }
            }
        }
        return found
    }

    private static func discoverHarnesses(
        in pathEntries: [String],
        homeDirectory: URL,
        customBinaryPaths: [String: String],
        checkAuth: Bool
    ) -> [DiscoveredHarness] {
        let found = locate(in: pathEntries, homeDirectory: homeDirectory, customBinaryPaths: customBinaryPaths)
        guard checkAuth, !found.isEmpty else {
            return found.map {
                DiscoveredHarness(
                    name: $0.binary,
                    executablePath: $0.path,
                    authStatus: .unknown,
                    providerID: $0.descriptor.id
                )
            }
        }
        let group = DispatchGroup()
        let results = Mutex<[Int: DiscoveredHarness]>([:])
        for item in found {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let known = lastKnown.withLock { $0[knownKey(item)] }
                var version = known?.version
                var auth: Answer = (.unknown, nil)
                var models: [HarnessListedModel]?
                switch probeLaunch(item, pathEntries: pathEntries) {
                case .broken(let reason): auth = (.broken, reason)
                case .timedOut: auth = (.timedOut, nil)
                case .runs(let found):
                    version = found ?? version
                    (auth, models) = ask(item, pathEntries: pathEntries)
                    if item.descriptor.harnessKind == .codex {
                        _ = CodexHarness.supportedFeatures(forExecutable: item.path)
                    }
                }
                // An agent too busy to answer isn't news.
                if !auth.status.isAnswer, let known, known.authStatus.isAnswer, known.authStatus != .broken {
                    auth = (known.authStatus, known.authDetail)
                }
                let harness = DiscoveredHarness(
                    name: item.binary,
                    executablePath: item.path,
                    authStatus: auth.status,
                    providerID: item.descriptor.id,
                    version: version,
                    authDetail: auth.detail,
                    listedModels: models ?? known?.listedModels ?? []
                )
                lastKnown.withLock { $0[knownKey(item)] = harness }
                results.withLock { $0[item.index] = harness }
                group.leave()
            }
        }
        group.wait()
        return results.withLock { map in
            map.keys.sorted().compactMap { map[$0] }
        }
    }

    private static func locateExecutable(_ name: String, in pathEntries: [String], homeDirectory: URL) -> String? {
        let fm = FileManager.default
        for dir in pathEntries {
            let expanded = dir.hasPrefix("~/") ? homeDirectory.path + String(dir.dropFirst(1)) : dir
            let candidate = URL(fileURLWithPath: expanded).appendingPathComponent(name).path
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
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
        } catch {
            return (answer(for: error), nil)
        }
    }

    private static func ask(
        _ item: Located, _ commands: AgentCommands, pathEntries: [String]
    ) -> (auth: Answer, models: [HarnessListedModel]?) {
        func answer<Value>(to question: AgentCommands.Question<Value>) throws(ProbeFailure) -> Value {
            let result = try probe(
                executable: item.path, arguments: question.arguments,
                environment: environment(pathEntries: pathEntries), timeoutSeconds: answerTimeout)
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
        } catch {
            return (self.answer(for: error), nil)
        }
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
        case .acp, .pi, .foundationModels, .swiftLite: models = []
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
            let environment = environment(pathEntries: pathEntries)
            let result = try probe(
                executable: item.path, arguments: ["--version"], environment: environment,
                timeoutSeconds: answerTimeout)
            let version = extractVersionString(from: result.output)
            if result.exitCode != 0, version == nil {
                return .broken(reason: reason(exitCode: result.exitCode, output: result.output))
            }
            if let question = AgentCommands.byAgent[item.descriptor.id]?.runsAgent {
                let answer = try probe(
                    executable: item.path, arguments: question.arguments, environment: environment,
                    timeoutSeconds: answerTimeout)
                guard question.read(answer.exitCode, answer.output) else {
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
        var environment = ProcessInfo.processInfo.environment
        if !pathEntries.isEmpty { environment["PATH"] = pathEntries.joined(separator: ":") }
        // A mise shim would first download what it stands for.
        environment["MISE_OFFLINE"] = "1"
        return environment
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

    /// The program a script needed and the shell couldn't find, such as `node`.
    static func missingProgram(in output: String) -> String? {
        output.firstMatch(of: /env: ([\w.\-]+): No such file|([\w.\-]+): (?:command )?not found/)
            .flatMap { $0.output.1 ?? $0.output.2 }.map(String.init)
    }

    public static func extractVersionString(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let pattern = #"v?(\d+\.\d+\.\d+(?:-[0-9A-Za-z.\-]+)?)"#
        if let range = trimmed.range(of: pattern, options: .regularExpression) {
            let match = String(trimmed[range])
            return match.hasPrefix("v") ? match : "v\(match)"
        }
        return nil
    }

    public static func probeAuth(
        providerID: String,
        executablePath: String,
        pathEntries: [String],
        homePath: String? = nil
    ) -> (status: HarnessAuthStatus, detail: String?) {
        let args: [String]
        var env = environment(pathEntries: pathEntries)
        let expandedHome = expandTildePath(homePath)
        switch providerID {
        case "claude":
            args = ["auth", "status"]
            if let expandedHome { env["CLAUDE_CONFIG_DIR"] = expandedHome }
        case "codex":
            args = ["login", "status"]
            if let expandedHome { env["CODEX_HOME"] = expandedHome }
        case "antigravity":
            let profileDir = AntigravityProfileSupport.profileDirectory(for: providerID)
            return AntigravityProfileSupport.probeAuth(profileDir: profileDir)
        default:
            return (.unknown, nil)
        }
        let result: (exitCode: Int32, output: String)
        do throws(ProbeFailure) {
            result = try probe(
                executable: executablePath, arguments: args, environment: env, timeoutSeconds: answerTimeout)
        } catch {
            return answer(for: error)
        }
        let status: HarnessAuthStatus = result.exitCode == 0 ? .authenticated : .unauthenticated
        guard status == .authenticated else { return (status, nil) }
        return (status, parseAuthDetail(providerID: providerID, output: result.output))
    }

    public static func expandTildePath(
        _ raw: String?,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        if trimmed == "~" { return homeDirectory.path }
        if trimmed.hasPrefix("~/") {
            return homeDirectory.path + String(trimmed.dropFirst(1))
        }
        return trimmed
    }

    public static func parseAuthDetail(providerID: String, output: String) -> String? {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        switch providerID {
        case "claude":
            if let data = trimmed.data(using: .utf8),
                let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            {
                if let sub = (json["subscriptionType"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !sub.isEmpty
                {
                    let label = sub.prefix(1).uppercased() + sub.dropFirst()
                    return "Claude \(label)"
                }
                if let method = (json["authMethod"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !method.isEmpty
                {
                    return method
                }
            }
            return nil
        case "codex":
            let line = trimmed.split(whereSeparator: \.isNewline).first.map(String.init) ?? trimmed
            if let range = line.range(of: "Logged in using ", options: .caseInsensitive) {
                let detail = line[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                return detail.isEmpty ? nil : detail
            }
            return nil
        default:
            return nil
        }
    }

    private static func setNonBlocking(fd: Int32) -> Bool {
        var flags: Int32
        repeat {
            flags = fcntl(fd, F_GETFL)
        } while flags == -1 && errno == EINTR
        guard flags != -1 else { return false }
        if (flags & O_NONBLOCK) != 0 { return true }
        var result: Int32
        repeat {
            result = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        } while result == -1 && errno == EINTR
        return result != -1
    }

    static func probe(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil,
        input: Data? = nil,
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

        guard Self.setNonBlocking(fd: outFD) else {
            SubprocessLifecycle.terminateProcessGroup(pid: pid)
            SubprocessLifecycle.reap(pid: pid, blocking: true)
            throw .timedOut
        }

        let maxOutputBytes = 2 * 1024 * 1024
        var output = Data()
        var readBuf = [UInt8](repeating: 0, count: 8192)
        var stdoutOpen = true

        let clock = ContinuousClock()
        let clampedTimeout = max(0, timeoutSeconds)
        let wholeSeconds = Int64(clampedTimeout)
        let fractionalNanos = Int64((clampedTimeout - Double(wholeSeconds)) * 1_000_000_000)
        let deadline = clock.now.advanced(by: .seconds(wholeSeconds) + .nanoseconds(fractionalNanos))

        func remainingMilliseconds(until target: ContinuousClock.Instant, cap: Int64) -> Int32 {
            let remaining = clock.now.duration(to: target)
            let ms =
                Int64(remaining.components.seconds) * 1000
                + remaining.components.attoseconds / 1_000_000_000_000_000
            return Int32(min(cap, max(1, ms)))
        }

        func drainAvailable(until limit: ContinuousClock.Instant) {
            while stdoutOpen {
                let n = readBuf.withUnsafeMutableBytes { Darwin.read(outFD, $0.baseAddress, $0.count) }
                if n > 0 {
                    let remaining = maxOutputBytes - output.count
                    if remaining > 0 {
                        output.append(contentsOf: readBuf[..<min(n, remaining)])
                    }
                    if clock.now >= limit { break }
                } else if n == 0 {
                    stdoutOpen = false
                } else if errno == EINTR {
                    continue
                } else if errno == EAGAIN || errno == EWOULDBLOCK {
                    break
                } else {
                    stdoutOpen = false
                }
            }
        }

        var reapedStatus: Int32?
        while reapedStatus == nil {
            if clock.now >= deadline {
                SubprocessLifecycle.terminateProcessGroup(pid: pid)
                SubprocessLifecycle.reap(pid: pid, blocking: true)
                throw .timedOut
            }
            let pollMs = remainingMilliseconds(until: deadline, cap: 50)
            if stdoutOpen {
                var pfd = pollfd(fd: outFD, events: Int16(POLLIN), revents: 0)
                let ready = Darwin.poll(&pfd, 1, pollMs)
                if ready > 0 {
                    drainAvailable(until: deadline)
                } else if ready < 0 && errno != EINTR {
                    stdoutOpen = false
                }
            } else {
                usleep(useconds_t(min(10, pollMs)) * 1000)
            }
            var status: Int32 = 0
            let waited = waitpid(pid, &status, WNOHANG)
            if waited == pid {
                reapedStatus = status
            } else if waited < 0 && errno != EINTR {
                break
            }
        }

        guard let status = reapedStatus else {
            SubprocessLifecycle.terminateProcessGroup(pid: pid)
            SubprocessLifecycle.reap(pid: pid, blocking: true)
            throw .timedOut
        }

        // Child exited before EOF (or with buffered output remaining): drain briefly without hanging on descendants.
        let drainDeadline = clock.now.advanced(by: .milliseconds(20))
        while stdoutOpen && clock.now < drainDeadline {
            drainAvailable(until: drainDeadline)
            if !stdoutOpen || clock.now >= drainDeadline { break }
            let pollMs = remainingMilliseconds(until: drainDeadline, cap: 20)
            var pfd = pollfd(fd: outFD, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&pfd, 1, pollMs)
            if ready > 0 {
                drainAvailable(until: drainDeadline)
            } else if ready == 0 {
                break
            } else if errno != EINTR {
                stdoutOpen = false
            }
        }

        // Terminate before marking reaped so any descendant holding stdout open is cleaned up.
        SubprocessLifecycle.terminateProcessGroup(pid: pid)
        SubprocessLifecycle.reap(pid: pid)
        let signal = status & 0x7F
        let exitCode = signal == 0 ? ((status >> 8) & 0xFF) : (128 + signal)
        return (exitCode, String(decoding: output, as: UTF8.self))
    }
}

// MARK: - Local Provider Settings Service (Shared by Ohm.app and ohmd)

/// Persists provider enablement, custom instances, display names, default model/effort, and
/// optional custom CLI path/args under `~/Library/Application Support/Ohm/Ask/providers.json`,
/// storing API key secrets in Keychain and driving only the shared transports
/// (`CodexHarness`, `ClaudeCodeHarness`, `PiHarness`, `ACPHarness`).
public final class LocalProviderSettingsService: @unchecked Sendable {
    private static let logger = Logger(subsystem: "app.ohm.browser", category: "ProviderSettings")

    /// Built-in catalog order.
    public static let catalogProviderIDs: [String] = [
        "codex", "claude", "antigravity", "pi", "opencode", "cursor", "grok", "kiro", "muse", "fx",
    ]

    public static var catalogEntries: [RemoteProviderCatalogEntry] {
        catalogProviderIDs.compactMap { id in
            guard let descriptor = HarnessProviderDescriptor.builtIn.first(where: { $0.id == id }) else {
                return nil
            }
            return RemoteProviderCatalogEntry(
                id: id,
                title: displayTitle(for: id, fallback: descriptor.displayName),
                symbol: descriptor.symbolName,
                defaultBinary: descriptor.binaryCandidates.first ?? id,
                defaultArguments: defaultArguments(for: id, descriptor: descriptor),
                supportsCustomArguments: descriptor.supportsCustomArguments
            )
        }
    }

    public static var defaultStorageURL: URL {
        let appSupport =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                "Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("Ohm/Ask/providers.json")
    }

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

    public var lastPersistenceError: String? {
        lock.withLock { _ in _lastPersistenceError }
    }

    public init(
        storageURL: URL = LocalProviderSettingsService.defaultStorageURL,
        antigravityBaseDirectory: URL? = nil,
        userHomeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        secretStore: (any ProviderSecretStore)? = nil,
        scanOverride: (@Sendable ([String: String], Bool) -> HarnessDiscoveryReport)? = nil
    ) {
        self.storageURL = storageURL
        self.antigravityBaseDirectory = antigravityBaseDirectory
        self.userHomeDirectory = userHomeDirectory
        if let secretStore {
            self.secretStore = secretStore
        } else if storageURL.standardizedFileURL == Self.defaultStorageURL.standardizedFileURL {
            self.secretStore = KeychainProviderSecretStore()
        } else {
            self.secretStore = InMemoryProviderSecretStore()
        }
        self.scanOverride = scanOverride
    }

    public func loadConfig() -> MacProviderSettingsData {
        lock.withLock { _ in
            do {
                return try Self.withConfigFileLock(for: storageURL, createDirectory: false) {
                    try readConfigUnlocked(failOnCorrupt: false)
                }
            } catch {
                _lastPersistenceError = error.localizedDescription
                Self.logger.error(
                    "Failed to lock provider settings for read: \(error.localizedDescription, privacy: .public)")
                return (try? readConfigUnlocked(failOnCorrupt: false, allowMigration: false))
                    ?? MacProviderSettingsData()
            }
        }
    }

    /// Scans local CLI harnesses and returns ONLY installed or user-added providers plus the full
    /// `+ Add provider` catalog.
    public func snapshot(forceRefresh: Bool = false) -> RemoteProviderSettingsSnapshot {
        let config = loadConfig()
        let report = runScan(config: config, forceRefresh: forceRefresh)
        return buildSnapshot(config: config, report: report)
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

    /// Applies `patch` atomically to disk and Keychain, logging and recording any persistence error.
    public func apply(_ patch: RemoteProviderSettingsPatch, forceRefresh: Bool = false)
        -> RemoteProviderSettingsSnapshot
    {
        do {
            return try applyOrThrow(patch, forceRefresh: forceRefresh)
        } catch {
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
                    var prepareID: String?
                    var secretWrite: (providerID: String, value: String)?
                    var secretDeleteID: String?

                    if let defaultProviderID = patch.defaultProviderID {
                        config.defaultProviderID = defaultProviderID.isEmpty ? nil : defaultProviderID
                    }
                    if let titleChoice = patch.titleChoice { config.titleChoice = titleChoice }

                    if let addKind = patch.addProviderKindID?.trimmingCharacters(in: .whitespacesAndNewlines),
                        !addKind.isEmpty
                    {
                        let newID = Self.allocateInstanceID(for: addKind, existing: config)
                        let cleanName = patch.displayNameOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
                        let cleanPath = patch.customBinaryPath?.trimmingCharacters(in: .whitespacesAndNewlines)
                        let cleanAuthMethod = patch.authMethod?.trimmingCharacters(in: .whitespacesAndNewlines)
                        let cleanHome = patch.homePath?.trimmingCharacters(in: .whitespacesAndNewlines)
                        let cleanProject = patch.gcpProject?.trimmingCharacters(in: .whitespacesAndNewlines)
                        let cleanLocation = patch.gcpLocation?.trimmingCharacters(in: .whitespacesAndNewlines)
                        let cleanKey = patch.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
                        let normalizedKey = (cleanKey?.isEmpty == false) ? cleanKey : nil
                        var entry = ProviderUserConfig(
                            isEnabled: patch.isEnabled ?? true,
                            baseKindID: addKind,
                            displayNameOverride: (cleanName?.isEmpty == false) ? cleanName : nil,
                            defaultModelID: patch.defaultModelID,
                            defaultEffortID: patch.defaultEffortID,
                            customBinaryPath: (cleanPath?.isEmpty == false) ? cleanPath : nil,
                            customArguments: patch.customArguments,
                            authMethod: (cleanAuthMethod?.isEmpty == false) ? cleanAuthMethod : nil,
                            homePath: (cleanHome?.isEmpty == false) ? cleanHome : nil,
                            gcpProject: (cleanProject?.isEmpty == false) ? cleanProject : nil,
                            gcpLocation: (cleanLocation?.isEmpty == false) ? cleanLocation : nil,
                            apiKey: normalizedKey,
                            isAdded: true
                        )
                        if addKind != "custom", newID != addKind, entry.displayNameOverride == nil {
                            let base = Self.displayTitle(
                                for: addKind,
                                fallback: HarnessProviderDescriptor.descriptor(forIDOrBinary: addKind)?.displayName
                                    ?? addKind)
                            let suffix = newID.split(separator: "-").last.map(String.init) ?? "2"
                            entry.displayNameOverride = "\(base) \(suffix)"
                        }
                        config.providers[newID] = entry
                        if !config.addedOrder.contains(newID) {
                            config.addedOrder.append(newID)
                        }
                        if let normalizedKey {
                            secretWrite = (newID, normalizedKey)
                        }
                        if addKind == "antigravity" {
                            prepareID = newID
                        }
                    } else if let providerID = patch.providerID {
                        if patch.removeProvider == true {
                            config.providers.removeValue(forKey: providerID)
                            config.addedOrder.removeAll { $0 == providerID }
                            if config.defaultProviderID == providerID {
                                config.defaultProviderID = nil
                            }
                            secretDeleteID = providerID
                        } else {
                            var entry = config.providers[providerID] ?? ProviderUserConfig()
                            if patch.resetProvider == true {
                                entry.displayNameOverride = nil
                                entry.defaultModelID = nil
                                entry.defaultEffortID = nil
                                entry.customBinaryPath = nil
                                entry.customArguments = nil
                                entry.authMethod = nil
                                entry.homePath = nil
                                entry.gcpProject = nil
                                entry.gcpLocation = nil
                                entry.apiKey = nil
                                secretDeleteID = providerID
                            }
                            if let isEnabled = patch.isEnabled {
                                entry.isEnabled = isEnabled
                            }
                            if let name = patch.displayNameOverride {
                                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                                entry.displayNameOverride = trimmed.isEmpty ? nil : trimmed
                            }
                            if let modelID = patch.defaultModelID {
                                entry.defaultModelID = modelID.isEmpty ? nil : modelID
                            }
                            if let effortID = patch.defaultEffortID {
                                entry.defaultEffortID = effortID.isEmpty ? nil : effortID
                            }
                            if let customBinaryPath = patch.customBinaryPath {
                                let trimmed = customBinaryPath.trimmingCharacters(in: .whitespacesAndNewlines)
                                entry.customBinaryPath = trimmed.isEmpty ? nil : trimmed
                            }
                            if let customArguments = patch.customArguments {
                                entry.customArguments = customArguments.isEmpty ? nil : customArguments
                            }
                            if let authMethod = patch.authMethod {
                                let trimmed = authMethod.trimmingCharacters(in: .whitespacesAndNewlines)
                                entry.authMethod = trimmed.isEmpty ? nil : trimmed
                            }
                            if let homePath = patch.homePath {
                                let trimmed = homePath.trimmingCharacters(in: .whitespacesAndNewlines)
                                entry.homePath = trimmed.isEmpty ? nil : trimmed
                            }
                            if let gcpProject = patch.gcpProject {
                                let trimmed = gcpProject.trimmingCharacters(in: .whitespacesAndNewlines)
                                entry.gcpProject = trimmed.isEmpty ? nil : trimmed
                            }
                            if let gcpLocation = patch.gcpLocation {
                                let trimmed = gcpLocation.trimmingCharacters(in: .whitespacesAndNewlines)
                                entry.gcpLocation = trimmed.isEmpty ? nil : trimmed
                            }
                            if let apiKey = patch.apiKey {
                                let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                                let normalized = trimmed.isEmpty ? nil : trimmed
                                entry.apiKey = normalized
                                if let normalized {
                                    secretDeleteID = nil
                                    secretWrite = (providerID, normalized)
                                } else {
                                    secretWrite = nil
                                    secretDeleteID = providerID
                                }
                            }
                            config.providers[providerID] = entry
                            let effectiveKind = entry.baseKindID ?? providerID
                            if effectiveKind == "antigravity",
                                patch.authMethod != nil || patch.gcpProject != nil || patch.gcpLocation != nil
                                    || patch.resetProvider == true
                            {
                                prepareID = providerID
                            }
                        }
                    }

                    // Snapshot and write new secrets before committing JSON so failures roll back;
                    // delete cleared/removed secrets only after providers.json succeeds.
                    var writtenSecret: (providerID: String, previous: String?, wasUnmigrated: Bool)?
                    if let secretWrite {
                        let previous = secretStore.read(for: secretWrite.providerID)
                        try secretStore.write(secretWrite.value, for: secretWrite.providerID)
                        let wasUnmigrated = unmigratedPlaintextProviderIDs.remove(secretWrite.providerID) != nil
                        writtenSecret = (secretWrite.providerID, previous, wasUnmigrated)
                    }
                    do {
                        try writeConfigUnlocked(config)
                    } catch {
                        if let writtenSecret {
                            restoreSecret(writtenSecret.previous, for: writtenSecret.providerID)
                            if writtenSecret.wasUnmigrated {
                                unmigratedPlaintextProviderIDs.insert(writtenSecret.providerID)
                            }
                        }
                        throw error
                    }
                    if let secretDeleteID {
                        do {
                            try secretStore.delete(for: secretDeleteID)
                            unmigratedPlaintextProviderIDs.remove(secretDeleteID)
                        } catch {
                            try? writeConfigUnlocked(previousConfig)
                            throw error
                        }
                    }
                    _lastPersistenceError = nil
                    return (config, prepareID)
                }
            } catch {
                _lastPersistenceError = error.localizedDescription
                Self.logger.error(
                    "Failed to persist provider settings: \(error.localizedDescription, privacy: .public)")
                throw error
            }
        }

        if let prepareID = antigravityToPrepare, let entry = updated.providers[prepareID] {
            _ = AntigravityProfileSupport.prepareProfile(
                instanceID: prepareID,
                authMethod: entry.authMethod,
                gcpProject: entry.gcpProject,
                gcpLocation: entry.gcpLocation,
                baseDirectory: antigravityBaseDirectory,
                userHomeDirectory: userHomeDirectory
            )
        }

        let shouldRescan =
            forceRefresh || patch.customBinaryPath != nil || patch.resetProvider == true
            || patch.addProviderKindID != nil || patch.authMethod != nil || patch.homePath != nil
            || patch.gcpProject != nil || patch.gcpLocation != nil || patch.apiKey != nil
        if shouldRescan { HarnessDiscovery.invalidateCache() }
        let report = runScan(config: updated, forceRefresh: shouldRescan)
        return buildSnapshot(config: updated, report: report)
    }

    /// Returns enabled harnesses (built-in, user-added, and custom ACP instances) ready to construct
    /// transports via `DiscoveredHarness.makeTransport(...)`.
    public func enabledHarnesses(forceRefresh: Bool = false) -> [DiscoveredHarness] {
        let config = loadConfig()
        let report = runScan(config: config, forceRefresh: forceRefresh)
        let byID = Dictionary(
            report.harnesses.map { ($0.providerID, $0) }, uniquingKeysWith: { first, _ in first })

        var result: [DiscoveredHarness] = []
        var seen: Set<String> = []

        for id in orderedVisibleIDs(config: config, discoveredByID: byID) {
            let userConfig = config.providers[id] ?? ProviderUserConfig()
            guard userConfig.isEnabled else { continue }
            guard
                let harness = resolvedHarness(
                    id: id,
                    userConfig: userConfig,
                    discoveredByID: byID,
                    discoveryPATH: report.discoveryPATH
                )
            else {
                continue
            }
            if seen.insert(harness.providerID).inserted {
                result.append(harness)
            }
        }
        return result
    }

    // MARK: - Helpers

    private func runScan(config: MacProviderSettingsData, forceRefresh: Bool) -> HarnessDiscoveryReport {
        let customPaths = Self.customPaths(in: config)
        if let scanOverride {
            return scanOverride(customPaths, forceRefresh)
        }
        return HarnessDiscovery.scan(
            customBinaryPaths: customPaths, checkAuth: true, useCache: !forceRefresh)
    }

    private static func customPaths(in config: MacProviderSettingsData) -> [String: String] {
        var customPaths: [String: String] = [:]
        for (id, cfg) in config.providers {
            let trimmed = cfg.customBinaryPath?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let trimmed, !trimmed.isEmpty, catalogProviderIDs.contains(id) {
                customPaths[id] = trimmed
            }
        }
        return customPaths
    }

    /// How the agent at `executablePath` is signed in with its own config folder `home`, asking it only when
    /// `asksAgent`, and otherwise as it last said.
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
        config: MacProviderSettingsData,
        discoveredByID: [String: DiscoveredHarness]
    ) -> [String] {
        var ids: [String] = []
        var seen: Set<String> = []

        // Installed or user-configured built-in catalog providers in canonical order.
        for id in Self.catalogProviderIDs {
            let isInstalled = discoveredByID[id] != nil
            let userConfig = config.providers[id]
            let isExplicitlyShown =
                isInstalled || userConfig?.isAdded == true || userConfig?.isEnabled == false
                || (userConfig?.customBinaryPath?.isEmpty == false)
            if isExplicitlyShown, seen.insert(id).inserted {
                ids.append(id)
            }
        }

        // User-added extra instances and custom ACP providers in insertion order.
        for id in config.addedOrder where config.providers[id] != nil {
            if seen.insert(id).inserted {
                ids.append(id)
            }
        }
        for id in config.providers.keys.sorted() where config.providers[id]?.isAdded == true {
            if seen.insert(id).inserted {
                ids.append(id)
            }
        }
        return ids
    }

    private func resolvedHarness(
        id: String,
        userConfig: ProviderUserConfig,
        discoveredByID: [String: DiscoveredHarness],
        discoveryPATH: [String] = [],
        asksAgents: Bool = true
    ) -> DiscoveredHarness? {
        let baseKindID = userConfig.baseKindID ?? id
        let customPath = userConfig.customBinaryPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        let expandedCustomPath: String? = {
            guard let customPath, !customPath.isEmpty else { return nil }
            if customPath.hasPrefix("~/") {
                return userHomeDirectory.path + String(customPath.dropFirst(1))
            }
            return customPath
        }()

        let hasAPIKey = !(userConfig.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let isAntigravity = baseKindID == "antigravity"
        let profileDir: URL? =
            isAntigravity
            ? AntigravityProfileSupport.profileDirectory(
                for: id,
                baseDirectory: antigravityBaseDirectory
            )
            : nil
        let effectiveAuthMethod: String? =
            isAntigravity
            ? AntigravityProfileSupport.normalizedAuthMethod(userConfig.authMethod)
            : userConfig.authMethod
        let extraEnv: [String: String]
        let strippedKeys: Set<String>
        if let profileDir {
            extraEnv = AntigravityProfileSupport.environment(
                profileDir: profileDir,
                authMethod: effectiveAuthMethod,
                apiKey: userConfig.apiKey
            )
            strippedKeys = AntigravityProfileSupport.strippedEnvironmentKeys
        } else if let expandedHome = HarnessDiscovery.expandTildePath(
            userConfig.homePath, homeDirectory: userHomeDirectory)
        {
            if baseKindID == "codex" {
                extraEnv = ["CODEX_HOME": expandedHome]
            } else if baseKindID == "claude" {
                extraEnv = ["CLAUDE_CONFIG_DIR": expandedHome]
            } else {
                extraEnv = [:]
            }
            strippedKeys = []
        } else {
            extraEnv = [:]
            strippedKeys = []
        }

        if let base = discoveredByID[id] ?? (baseKindID != "custom" ? discoveredByID[baseKindID] : nil) {
            let executablePath: String
            if let expandedCustomPath, FileManager.default.isExecutableFile(atPath: expandedCustomPath) {
                executablePath = expandedCustomPath
            } else {
                executablePath = base.executablePath
            }

            let resolvedAuth: (status: HarnessAuthStatus, detail: String?)
            if let profileDir {
                resolvedAuth = AntigravityProfileSupport.probeAuth(
                    profileDir: profileDir,
                    authMethod: effectiveAuthMethod,
                    gcpProject: userConfig.gcpProject,
                    gcpLocation: userConfig.gcpLocation,
                    hasAPIKey: hasAPIKey,
                    userHomeDirectory: userHomeDirectory
                )
            } else if scanOverride == nil,
                baseKindID == "codex" || baseKindID == "claude",
                let expandedHome = HarnessDiscovery.expandTildePath(
                    userConfig.homePath, homeDirectory: userHomeDirectory)
            {
                resolvedAuth = homeSignIn(
                    baseKindID, executablePath: executablePath, home: expandedHome, discoveryPATH: discoveryPATH,
                    asksAgent: asksAgents)
            } else {
                resolvedAuth = (base.authStatus, base.authDetail)
            }

            let resolvedArgs: [String]?
            if let profileDir {
                let rawBase = userConfig.customArguments ?? base.customArguments ?? ["acp"]
                resolvedArgs = AntigravityProfileSupport.arguments(profileDir: profileDir, baseArguments: rawBase)
            } else {
                resolvedArgs = userConfig.customArguments ?? base.customArguments
            }

            return DiscoveredHarness(
                name: baseKindID == "custom" ? URL(fileURLWithPath: executablePath).lastPathComponent : base.name,
                executablePath: executablePath,
                authStatus: resolvedAuth.status,
                providerID: id,
                baseKindID: baseKindID,
                version: base.version,
                authDetail: resolvedAuth.detail,
                customArguments: resolvedArgs,
                displayNameOverride: userConfig.displayNameOverride ?? base.displayNameOverride,
                authMethod: effectiveAuthMethod,
                homePath: userConfig.homePath,
                gcpProject: userConfig.gcpProject,
                gcpLocation: userConfig.gcpLocation,
                hasAPIKey: hasAPIKey,
                extraEnvironment: extraEnv,
                strippedEnvironmentKeys: strippedKeys,
                profileDirectoryPath: profileDir?.path,
                listedModels: base.listedModels
            )
        }

        if let expandedCustomPath, FileManager.default.isExecutableFile(atPath: expandedCustomPath) {
            let binaryName = URL(fileURLWithPath: expandedCustomPath).lastPathComponent
            let descriptor = HarnessProviderDescriptor.descriptor(forIDOrBinary: baseKindID)
            let baseArgs =
                userConfig.customArguments
                ?? descriptor.map { Self.defaultArguments(for: baseKindID, descriptor: $0) }
                ?? []
            let resolvedArgs: [String]
            let resolvedAuth: (status: HarnessAuthStatus, detail: String?)
            if let profileDir {
                resolvedArgs = AntigravityProfileSupport.arguments(
                    profileDir: profileDir,
                    baseArguments: baseArgs.isEmpty ? ["acp"] : baseArgs
                )
                resolvedAuth = AntigravityProfileSupport.probeAuth(
                    profileDir: profileDir,
                    authMethod: effectiveAuthMethod,
                    gcpProject: userConfig.gcpProject,
                    gcpLocation: userConfig.gcpLocation,
                    hasAPIKey: hasAPIKey,
                    userHomeDirectory: userHomeDirectory
                )
            } else {
                resolvedArgs = baseArgs
                resolvedAuth = (.unknown, nil)
            }
            return DiscoveredHarness(
                name: baseKindID == "custom" ? binaryName : baseKindID,
                executablePath: expandedCustomPath,
                authStatus: resolvedAuth.status,
                providerID: id,
                baseKindID: baseKindID,
                version: nil,
                authDetail: resolvedAuth.detail,
                customArguments: resolvedArgs,
                displayNameOverride: userConfig.displayNameOverride,
                authMethod: effectiveAuthMethod,
                homePath: userConfig.homePath,
                gcpProject: userConfig.gcpProject,
                gcpLocation: userConfig.gcpLocation,
                hasAPIKey: hasAPIKey,
                extraEnvironment: extraEnv,
                strippedEnvironmentKeys: strippedKeys,
                profileDirectoryPath: profileDir?.path
            )
        }

        return nil
    }

    private func buildSnapshot(
        config: MacProviderSettingsData,
        report: HarnessDiscoveryReport,
        asksAgents: Bool = true,
        isRefreshing: Bool = false
    ) -> RemoteProviderSettingsSnapshot {
        let byID = Dictionary(
            report.harnesses.map { ($0.providerID, $0) }, uniquingKeysWith: { first, _ in first })
        let visibleIDs = orderedVisibleIDs(config: config, discoveredByID: byID)

        var titleModels: [(model: ChatTitleModel, cost: Double)] = []
        let statuses: [RemoteProviderStatus] = visibleIDs.map { id in
            let userConfig = config.providers[id] ?? ProviderUserConfig()
            let baseKindID = userConfig.baseKindID ?? id
            let descriptor = HarnessProviderDescriptor.builtIn.first(where: { $0.id == baseKindID })
            let resolved = resolvedHarness(
                id: id,
                userConfig: userConfig,
                discoveredByID: byID,
                discoveryPATH: report.discoveryPATH,
                asksAgents: asksAgents
            )

            let models: [RemoteProviderModel]
            if let descriptor {
                models = catalog.models(
                    for: descriptor.harnessKind, agentName: descriptor.id,
                    listed: (byID[id] ?? byID[baseKindID])?.listedModels ?? []
                ).map { model in
                    RemoteProviderModel(
                        id: model.id,
                        title: model.name,
                        efforts: model.efforts.map { RemoteProviderEffort(id: $0.rawValue, title: $0.title) },
                        defaultEffortID: model.defaultEffort.rawValue,
                        isDefault: model.isDefault
                    )
                }
            } else {
                models = []
            }

            let baseTitle = Self.displayTitle(
                for: baseKindID,
                fallback: descriptor?.displayName ?? "Custom ACP")
            let title =
                userConfig.displayNameOverride?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? (userConfig.displayNameOverride ?? baseTitle)
                : baseTitle
            let defaultArgs = descriptor.map { Self.defaultArguments(for: baseKindID, descriptor: $0) } ?? []
            let supportsCustomArgs = descriptor?.supportsCustomArguments ?? true
            let isBuiltInInstalled = Self.catalogProviderIDs.contains(id) && byID[id] != nil
            let isRemovable = userConfig.isAdded || !isBuiltInInstalled
            let hasAPIKey = !(userConfig.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            let effectiveAuthMethod =
                baseKindID == "antigravity"
                ? AntigravityProfileSupport.normalizedAuthMethod(userConfig.authMethod)
                : userConfig.authMethod

            let status = RemoteProviderStatus(
                id: id,
                baseKindID: baseKindID,
                title: title,
                displayNameOverride: userConfig.displayNameOverride,
                symbol: descriptor?.symbolName ?? "terminal",
                isInstalled: resolved != nil,
                isEnabled: userConfig.isEnabled,
                version: resolved?.version,
                authStatus: (resolved?.authStatus ?? .unavailable).rawValue,
                authDetail: resolved?.authDetail,
                signInHint: descriptor?.signInHint,
                detectedBinaryPath: resolved?.executablePath,
                customBinaryPath: userConfig.customBinaryPath,
                defaultArguments: defaultArgs,
                customArguments: userConfig.customArguments,
                supportsCustomArguments: supportsCustomArgs,
                isRemovable: isRemovable,
                defaultModelID: userConfig.defaultModelID,
                defaultEffortID: userConfig.defaultEffortID,
                authMethod: effectiveAuthMethod,
                homePath: userConfig.homePath,
                gcpProject: userConfig.gcpProject,
                gcpLocation: userConfig.gcpLocation,
                hasAPIKey: hasAPIKey,
                models: models
            )
            titleModels += catalog.titleModels(
                of: status, listed: (byID[id] ?? byID[baseKindID])?.listedModels ?? [])
            return status
        }

        return RemoteProviderSettingsSnapshot(
            checkedAt: Date(),
            defaultProviderID: config.defaultProviderID,
            providers: statuses,
            catalog: Self.catalogEntries,
            isRefreshing: isRefreshing,
            // The cheapest first where catalogs have prices, else as each provider ranks its own.
            titleModels: titleModels.enumerated().sorted { ($0.element.cost, $0.offset) < ($1.element.cost, $1.offset) }
                .map(\.element.model),
            titleChoice: config.titleChoice ?? .automatic
        )
    }

    private static func allocateInstanceID(for kindID: String, existing: MacProviderSettingsData) -> String {
        if kindID == "custom" {
            let short = UUID().uuidString.prefix(6).lowercased()
            return "custom-\(short)"
        }
        if existing.providers[kindID] == nil {
            return kindID
        }
        var n = 2
        while existing.providers["\(kindID)-\(n)"] != nil {
            n += 1
        }
        return "\(kindID)-\(n)"
    }

    private static func displayTitle(for kindID: String, fallback: String) -> String {
        switch kindID {
        case "claude": return "Claude"
        case "grok": return "Grok Build"
        case "custom": return "Custom ACP"
        default: return fallback
        }
    }

    private static func defaultArguments(for kindID: String, descriptor: HarnessProviderDescriptor) -> [String] {
        if kindID == "antigravity" { return ["acp"] }
        return descriptor.defaultArguments
    }

    private static func withConfigFileLock<T>(
        for storageURL: URL,
        createDirectory: Bool = true,
        _ body: () throws -> T
    ) throws -> T {
        guard storageURL.isFileURL else {
            return try body()
        }
        let lockURL = storageURL.deletingLastPathComponent().appendingPathComponent(".providers.lock")
        return try withFileLock(
            at: lockURL,
            createDirectory: createDirectory,
            label: "provider config",
            body
        )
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

    private func readConfigUnlocked(failOnCorrupt: Bool, allowMigration: Bool = true) throws
        -> MacProviderSettingsData
    {
        let data: Data
        do {
            data = try Data(contentsOf: storageURL)
        } catch  where isMissingFileError(error) {
            return MacProviderSettingsData()
        } catch {
            _lastPersistenceError = error.localizedDescription
            Self.logger.error("Failed to read provider settings: \(error.localizedDescription, privacy: .public)")
            if failOnCorrupt {
                throw error
            }
            return MacProviderSettingsData()
        }

        var decoded: MacProviderSettingsData
        do {
            decoded = try JSONDecoder().decode(MacProviderSettingsData.self, from: data)
        } catch {
            _lastPersistenceError = error.localizedDescription
            Self.logger.error("Failed to decode provider settings: \(error.localizedDescription, privacy: .public)")
            if failOnCorrupt {
                throw error
            }
            return MacProviderSettingsData()
        }

        // Migrate and scrub any legacy plaintext API keys from providers.json into `secretStore`.
        if allowMigration {
            var needsScrubRewrite = false
            var allMigrated = true
            for id in Array(decoded.providers.keys) {
                if let legacyKey = decoded.providers[id]?.apiKey {
                    let trimmed = legacyKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        do {
                            try secretStore.write(trimmed, for: id)
                            unmigratedPlaintextProviderIDs.remove(id)
                            decoded.providers[id]?.apiKey = nil
                            needsScrubRewrite = true
                        } catch {
                            unmigratedPlaintextProviderIDs.insert(id)
                            allMigrated = false
                            _lastPersistenceError = error.localizedDescription
                            Self.logger.error(
                                "Failed to migrate API key for \(id, privacy: .public): \(error.localizedDescription, privacy: .public)"
                            )
                        }
                    } else {
                        unmigratedPlaintextProviderIDs.remove(id)
                        decoded.providers[id]?.apiKey = nil
                        needsScrubRewrite = true
                    }
                } else {
                    unmigratedPlaintextProviderIDs.remove(id)
                }
            }
            if needsScrubRewrite, allMigrated {
                do {
                    try writeConfigUnlocked(decoded)
                } catch {
                    _lastPersistenceError = error.localizedDescription
                    Self.logger.error(
                        "Failed to rewrite scrubbed provider settings: \(error.localizedDescription, privacy: .public)")
                }
            }
        }

        for id in Array(decoded.providers.keys) where !unmigratedPlaintextProviderIDs.contains(id) {
            if !allowMigration,
                let pending = decoded.providers[id]?.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines),
                !pending.isEmpty
            {
                continue
            }
            if let stored = secretStore.read(for: id), !stored.isEmpty {
                decoded.providers[id]?.apiKey = stored
            }
        }
        return decoded
    }

    private func writeConfigUnlocked(_ config: MacProviderSettingsData) throws {
        let dir = storageURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var scrubbed = config
        for id in Array(scrubbed.providers.keys) {
            if unmigratedPlaintextProviderIDs.contains(id) {
                let pending = scrubbed.providers[id]?.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !pending.isEmpty {
                    do {
                        try secretStore.write(pending, for: id)
                        unmigratedPlaintextProviderIDs.remove(id)
                        scrubbed.providers[id]?.apiKey = nil
                    } catch {
                        scrubbed.providers[id]?.apiKey = pending
                        _lastPersistenceError = error.localizedDescription
                        Self.logger.error(
                            "Preserving unmigrated plaintext API key for \(id, privacy: .public): \(error.localizedDescription, privacy: .public)"
                        )
                    }
                } else {
                    unmigratedPlaintextProviderIDs.remove(id)
                    scrubbed.providers[id]?.apiKey = nil
                }
            } else {
                scrubbed.providers[id]?.apiKey = nil
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(scrubbed)
        try PrivateFile.replace(storageURL, with: data)
    }
}
