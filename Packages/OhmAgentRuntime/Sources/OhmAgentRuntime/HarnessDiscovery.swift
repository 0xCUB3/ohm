import Darwin
import Foundation
import OhmCore
import Synchronization

public enum HarnessAuthStatus: String, Sendable, Codable, Equatable {
    case authenticated
    case unauthenticated
    case unavailable
    case unknown
}

public struct DiscoveredHarness: Sendable, Codable, Equatable, Identifiable {
    public var id: String { providerID }
    public let name: String
    public let providerID: String
    public let executablePath: String
    public let authStatus: HarnessAuthStatus
    public let version: String?
    public let authDetail: String?
    public let customArguments: [String]?
    public let displayNameOverride: String?

    public init(
        name: String,
        executablePath: String,
        authStatus: HarnessAuthStatus,
        providerID: String? = nil,
        version: String? = nil,
        authDetail: String? = nil,
        customArguments: [String]? = nil,
        displayNameOverride: String? = nil
    ) {
        self.name = name
        self.providerID = providerID ?? HarnessProviderDescriptor.canonicalID(for: name)
        self.executablePath = executablePath
        self.authStatus = authStatus
        self.version = version
        self.authDetail = authDetail
        self.customArguments = customArguments
        self.displayNameOverride = displayNameOverride
    }

    public var harnessKind: HarnessKind {
        if let descriptor = HarnessProviderDescriptor.descriptor(forIDOrBinary: providerID)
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
        if let descriptor = HarnessProviderDescriptor.descriptor(forIDOrBinary: providerID)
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
        if providerID == "antigravity" && (baseName == "antigravity" || baseName == "agy") {
            return ["acp"]
        }
        if let descriptor = HarnessProviderDescriptor.descriptor(forIDOrBinary: providerID)
            ?? HarnessProviderDescriptor.descriptor(forIDOrBinary: name)
        {
            return descriptor.defaultArguments
        }
        return []
    }

    /// Constructs the on-demand CLI transport for this harness so `OhmMacAskBackend`, `ohm`, and `ohmd` share one factory.
    public func makeTransport(ohmBinaryPath: String = OhmCLIArgParser.currentExecutablePath()) -> any HarnessTransport {
        switch harnessKind {
        case .claudeCode:
            return ClaudeCodeHarness(executablePath: executablePath, ohmBinaryPath: ohmBinaryPath)
        case .codex:
            return CodexHarness(executablePath: executablePath, mode: .appServer, ohmBinaryPath: ohmBinaryPath)
        case .acp, .foundationModels, .swiftLite:
            return ACPHarness(
                executablePath: executablePath,
                arguments: acpArguments,
                displayName: displayName,
                ohmExecutablePath: ohmBinaryPath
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

/// Discovers installed on-demand CLI harnesses (`claude`, `codex`, and ACP agents such as Antigravity)
/// using the user's real login shell PATH. Runs only on demand; spawns no background processes.
public enum HarnessDiscovery {
    // MARK: - Static Variables

    private static let supportedKinds: Set<HarnessKind> = [.claudeCode, .codex, .acp]
    private static let cacheTTL: TimeInterval = 30.0
    private static let pathCache = Mutex<[String: (entries: [String], expiresAt: Date)]>([:])
    private static let scanCache = Mutex<[String: (report: HarnessDiscoveryReport, expiresAt: Date)]>([:])

    // MARK: - Actions

    public static func invalidateCache() {
        pathCache.withLock { $0.removeAll() }
        scanCache.withLock { $0.removeAll() }
    }

    public static func scan(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        pathEntriesOverride: [String]? = nil,
        customBinaryPaths: [String: String] = [:],
        checkAuth: Bool = true,
        useCache: Bool = true
    ) -> HarnessDiscoveryReport {
        let home = homeDirectory.standardizedFileURL
        let customKey = customBinaryPaths.keys.sorted().map { "\($0)=\(customBinaryPaths[$0] ?? "")" }.joined(
            separator: ";")
        let cacheKey = "\(home.path)|\(checkAuth)|\(customKey)"
        if useCache, pathEntriesOverride == nil,
            let hit = scanCache.withLock({ $0[cacheKey] }), hit.expiresAt > Date()
        {
            return hit.report
        }

        let shell = resolveLoginShell()
        let pathEntries = pathEntriesOverride ?? captureLoginPATH(shell: shell, homeDirectory: home, useCache: useCache)
        let harnesses = discoverHarnesses(
            in: pathEntries, homeDirectory: home, customBinaryPaths: customBinaryPaths, checkAuth: checkAuth)
        let report = HarnessDiscoveryReport(loginShell: shell, discoveryPATH: pathEntries, harnesses: harnesses)

        if useCache, pathEntriesOverride == nil {
            scanCache.withLock { $0[cacheKey] = (report, Date().addingTimeInterval(cacheTTL)) }
        }
        return report
    }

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

    public static func captureLoginPATH(
        shell: String = resolveLoginShell(),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        useCache: Bool = true
    ) -> [String] {
        let key = "\(shell)|\(homeDirectory.standardizedFileURL.path)"
        if useCache, let hit = pathCache.withLock({ $0[key] }), hit.expiresAt > Date() {
            return hit.entries
        }
        var entries: [String] = []
        if let raw = runProbe(
            executable: shell,
            arguments: ["-lc", "printf '%s' \"$PATH\""],
            timeoutSeconds: 2.0
        ) {
            entries.append(contentsOf: raw.split(separator: ":").map(String.init))
        }
        if let envPath = ProcessInfo.processInfo.environment["PATH"] {
            entries.append(contentsOf: envPath.split(separator: ":").map(String.init))
        }
        let home = homeDirectory.path
        entries.append(contentsOf: [
            "\(home)/.local/bin",
            "\(home)/.bun/bin",
            "\(home)/.cargo/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
        ])
        var seen: Set<String> = []
        let deduped = entries.filter { !$0.isEmpty && seen.insert($0).inserted }
        if useCache {
            pathCache.withLock { $0[key] = (deduped, Date().addingTimeInterval(60.0)) }
        }
        return deduped
    }

    // MARK: - Helpers

    private static func discoverHarnesses(
        in pathEntries: [String],
        homeDirectory: URL,
        customBinaryPaths: [String: String],
        checkAuth: Bool
    ) -> [DiscoveredHarness] {
        var found: [(index: Int, descriptor: HarnessProviderDescriptor, binary: String, path: String)] = []
        let descriptors = HarnessProviderDescriptor.builtIn.filter { supportedKinds.contains($0.harnessKind) }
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
                let auth = probeAuth(
                    providerID: item.descriptor.id, executablePath: item.path, pathEntries: pathEntries)
                let version = probeVersion(executablePath: item.path, pathEntries: pathEntries)
                let harness = DiscoveredHarness(
                    name: item.binary,
                    executablePath: item.path,
                    authStatus: auth.status,
                    providerID: item.descriptor.id,
                    version: version,
                    authDetail: auth.detail
                )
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

    private static func probeVersion(executablePath: String, pathEntries: [String]) -> String? {
        var env = ProcessInfo.processInfo.environment
        if !pathEntries.isEmpty { env["PATH"] = pathEntries.joined(separator: ":") }
        guard
            let output = runProbe(
                executable: executablePath, arguments: ["--version"], environment: env, timeoutSeconds: 2.0)
        else { return nil }
        return extractVersionString(from: output)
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

    private static func probeAuth(providerID: String, executablePath: String, pathEntries: [String])
        -> (status: HarnessAuthStatus, detail: String?)
    {
        let args: [String]
        switch providerID {
        case "claude": args = ["auth", "status"]
        case "codex": args = ["login", "status"]
        default: return (.unknown, nil)
        }
        var env = ProcessInfo.processInfo.environment
        if !pathEntries.isEmpty { env["PATH"] = pathEntries.joined(separator: ":") }
        guard
            let result = runProbeWithStatus(
                executable: executablePath, arguments: args, environment: env, timeoutSeconds: 2.5)
        else {
            return (.unknown, nil)
        }
        let status: HarnessAuthStatus = result.exitCode == 0 ? .authenticated : .unauthenticated
        guard status == .authenticated else { return (status, nil) }
        return (status, parseAuthDetail(providerID: providerID, output: result.output))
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

    private static func runProbe(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil,
        timeoutSeconds: TimeInterval
    ) -> String? {
        runProbeWithStatus(
            executable: executable, arguments: arguments, environment: environment, timeoutSeconds: timeoutSeconds)?
            .output
    }

    private static func runProbeWithStatus(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil,
        timeoutSeconds: TimeInterval
    ) -> (exitCode: Int32, output: String)? {
        guard FileManager.default.isExecutableFile(atPath: executable) else { return nil }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        if let environment { proc.environment = environment }
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = out
        proc.standardInput = FileHandle.nullDevice
        do { try proc.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while proc.isRunning && Date() < deadline {
            usleep(10_000)
        }
        if proc.isRunning {
            proc.terminate()
            return nil
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        return (proc.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

// MARK: - Local Provider Settings Service (Shared by Ohm.app and ohmd)

/// Persists provider enablement, custom instances, display names, default model/effort, and
/// optional custom CLI path/args under `~/Library/Application Support/Ohm/Ask/providers.json`,
/// driving only the 3 shared transports (`CodexHarness`, `ClaudeCodeHarness`, `ACPHarness`).
public final class LocalProviderSettingsService: @unchecked Sendable {
    /// T3 Code-aligned built-in catalog order.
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
    private let catalog = HarnessModelCatalog()
    private let scanOverride: (@Sendable ([String: String], Bool) -> HarnessDiscoveryReport)?
    private let lock = Mutex<Void>(())

    public init(
        storageURL: URL = LocalProviderSettingsService.defaultStorageURL,
        scanOverride: (@Sendable ([String: String], Bool) -> HarnessDiscoveryReport)? = nil
    ) {
        self.storageURL = storageURL
        self.scanOverride = scanOverride
    }

    public func loadConfig() -> MacProviderSettingsData {
        lock.withLock { _ in readConfigUnlocked() }
    }

    public func saveConfig(_ config: MacProviderSettingsData) {
        lock.withLock { _ in writeConfigUnlocked(config) }
    }

    /// Scans local CLI harnesses and returns ONLY installed or user-added providers plus the full
    /// `+ Add provider` catalog.
    public func snapshot(forceRefresh: Bool = false) -> RemoteProviderSettingsSnapshot {
        let config = loadConfig()
        let report = runScan(config: config, forceRefresh: forceRefresh)
        return buildSnapshot(config: config, report: report)
    }

    /// Applies `patch` atomically to disk and returns the updated snapshot.
    public func apply(_ patch: RemoteProviderSettingsPatch, forceRefresh: Bool = false)
        -> RemoteProviderSettingsSnapshot
    {
        let updated = lock.withLock { _ -> MacProviderSettingsData in
            var config = readConfigUnlocked()

            if let defaultProviderID = patch.defaultProviderID {
                config.defaultProviderID = defaultProviderID.isEmpty ? nil : defaultProviderID
            }

            if let addKind = patch.addProviderKindID?.trimmingCharacters(in: .whitespacesAndNewlines),
                !addKind.isEmpty
            {
                let newID = Self.allocateInstanceID(for: addKind, existing: config)
                let cleanName = patch.displayNameOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanPath = patch.customBinaryPath?.trimmingCharacters(in: .whitespacesAndNewlines)
                var entry = ProviderUserConfig(
                    isEnabled: patch.isEnabled ?? true,
                    baseKindID: addKind,
                    displayNameOverride: (cleanName?.isEmpty == false) ? cleanName : nil,
                    defaultModelID: patch.defaultModelID,
                    defaultEffortID: patch.defaultEffortID,
                    customBinaryPath: (cleanPath?.isEmpty == false) ? cleanPath : nil,
                    customArguments: patch.customArguments,
                    isAdded: true
                )
                if addKind != "custom", newID != addKind, entry.displayNameOverride == nil {
                    let base = Self.displayTitle(
                        for: addKind,
                        fallback: HarnessProviderDescriptor.descriptor(forIDOrBinary: addKind)?.displayName ?? addKind)
                    let suffix = newID.split(separator: "-").last.map(String.init) ?? "2"
                    entry.displayNameOverride = "\(base) \(suffix)"
                }
                config.providers[newID] = entry
                if !config.addedOrder.contains(newID) {
                    config.addedOrder.append(newID)
                }
            } else if let providerID = patch.providerID {
                if patch.removeProvider == true {
                    config.providers.removeValue(forKey: providerID)
                    config.addedOrder.removeAll { $0 == providerID }
                    if config.defaultProviderID == providerID {
                        config.defaultProviderID = nil
                    }
                } else {
                    var entry = config.providers[providerID] ?? ProviderUserConfig()
                    if patch.resetProvider == true {
                        entry.displayNameOverride = nil
                        entry.defaultModelID = nil
                        entry.defaultEffortID = nil
                        entry.customBinaryPath = nil
                        entry.customArguments = nil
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
                    config.providers[providerID] = entry
                }
            }

            writeConfigUnlocked(config)
            return config
        }

        let shouldRescan =
            forceRefresh || patch.customBinaryPath != nil || patch.resetProvider == true
            || patch.addProviderKindID != nil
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
            guard let harness = resolvedHarness(id: id, userConfig: userConfig, discoveredByID: byID) else {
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
        if forceRefresh { HarnessDiscovery.invalidateCache() }
        var customPaths: [String: String] = [:]
        for (id, cfg) in config.providers {
            let trimmed = cfg.customBinaryPath?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let trimmed, !trimmed.isEmpty, Self.catalogProviderIDs.contains(id) {
                customPaths[id] = trimmed
            }
        }
        if let scanOverride {
            return scanOverride(customPaths, forceRefresh)
        }
        return HarnessDiscovery.scan(
            customBinaryPaths: customPaths, checkAuth: true, useCache: !forceRefresh)
    }

    private func orderedVisibleIDs(
        config: MacProviderSettingsData,
        discoveredByID: [String: DiscoveredHarness]
    ) -> [String] {
        var ids: [String] = []
        var seen: Set<String> = []

        // Installed or user-configured built-in catalog providers in T3 Code's canonical order.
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
        discoveredByID: [String: DiscoveredHarness]
    ) -> DiscoveredHarness? {
        let baseKindID = userConfig.baseKindID ?? id
        let customPath = userConfig.customBinaryPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        let expandedCustomPath: String? = {
            guard let customPath, !customPath.isEmpty else { return nil }
            if customPath.hasPrefix("~/") {
                return FileManager.default.homeDirectoryForCurrentUser.path + String(customPath.dropFirst(1))
            }
            return customPath
        }()

        if let base = discoveredByID[id] ?? (baseKindID != "custom" ? discoveredByID[baseKindID] : nil) {
            let executablePath: String
            if let expandedCustomPath, FileManager.default.isExecutableFile(atPath: expandedCustomPath) {
                executablePath = expandedCustomPath
            } else {
                executablePath = base.executablePath
            }
            return DiscoveredHarness(
                name: baseKindID == "custom" ? URL(fileURLWithPath: executablePath).lastPathComponent : base.name,
                executablePath: executablePath,
                authStatus: base.authStatus,
                providerID: id,
                version: base.version,
                authDetail: base.authDetail,
                customArguments: userConfig.customArguments ?? base.customArguments,
                displayNameOverride: userConfig.displayNameOverride ?? base.displayNameOverride
            )
        }

        if let expandedCustomPath, FileManager.default.isExecutableFile(atPath: expandedCustomPath) {
            let binaryName = URL(fileURLWithPath: expandedCustomPath).lastPathComponent
            let descriptor = HarnessProviderDescriptor.descriptor(forIDOrBinary: baseKindID)
            let args =
                userConfig.customArguments
                ?? descriptor.map { Self.defaultArguments(for: baseKindID, descriptor: $0) }
                ?? []
            return DiscoveredHarness(
                name: baseKindID == "custom" ? binaryName : baseKindID,
                executablePath: expandedCustomPath,
                authStatus: .unknown,
                providerID: id,
                version: nil,
                authDetail: nil,
                customArguments: args,
                displayNameOverride: userConfig.displayNameOverride
            )
        }

        return nil
    }

    private func buildSnapshot(
        config: MacProviderSettingsData,
        report: HarnessDiscoveryReport
    ) -> RemoteProviderSettingsSnapshot {
        let byID = Dictionary(
            report.harnesses.map { ($0.providerID, $0) }, uniquingKeysWith: { first, _ in first })
        let visibleIDs = orderedVisibleIDs(config: config, discoveredByID: byID)

        let statuses: [RemoteProviderStatus] = visibleIDs.map { id in
            let userConfig = config.providers[id] ?? ProviderUserConfig()
            let baseKindID = userConfig.baseKindID ?? id
            let descriptor = HarnessProviderDescriptor.builtIn.first(where: { $0.id == baseKindID })
            let resolved = resolvedHarness(id: id, userConfig: userConfig, discoveredByID: byID)

            let models: [RemoteProviderModel]
            if let descriptor {
                models = catalog.models(for: descriptor.harnessKind, agentName: descriptor.id).map { model in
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

            return RemoteProviderStatus(
                id: id,
                baseKindID: baseKindID,
                title: title,
                displayNameOverride: userConfig.displayNameOverride,
                symbol: descriptor?.symbolName ?? "terminal",
                isInstalled: resolved != nil,
                isEnabled: userConfig.isEnabled,
                version: resolved?.version,
                authStatus: resolved?.authStatus.rawValue ?? "unavailable",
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
                models: models
            )
        }

        return RemoteProviderSettingsSnapshot(
            checkedAt: Date(),
            defaultProviderID: config.defaultProviderID,
            providers: statuses,
            catalog: Self.catalogEntries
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

    private func readConfigUnlocked() -> MacProviderSettingsData {
        guard let data = try? Data(contentsOf: storageURL),
            let decoded = try? JSONDecoder().decode(MacProviderSettingsData.self, from: data)
        else {
            return MacProviderSettingsData()
        }
        return decoded
    }

    private func writeConfigUnlocked(_ config: MacProviderSettingsData) {
        let dir = storageURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(config) {
            try? data.write(to: storageURL, options: .atomic)
        }
    }
}
