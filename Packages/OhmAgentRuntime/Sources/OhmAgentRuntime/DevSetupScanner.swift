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

public enum HarnessDiscoverySource: String, Sendable, Codable, Equatable {
    case customPath
    case loginPath
    case wellKnown
    case managedByT3Code

    public var caption: String? {
        switch self {
        case .managedByT3Code: return "From T3 Code"
        case .customPath: return "Custom path"
        case .loginPath, .wellKnown: return nil
        }
    }
}

public struct DiscoveredHarness: Sendable, Codable, Equatable, Identifiable {
    public var id: String { providerID }
    public let name: String
    public let providerID: String
    public let executablePath: String
    public let authStatus: HarnessAuthStatus
    public let customArguments: [String]?
    public let displayNameOverride: String?
    public let discoverySource: HarnessDiscoverySource

    public init(
        name: String,
        executablePath: String,
        authStatus: HarnessAuthStatus,
        providerID: String? = nil,
        customArguments: [String]? = nil,
        displayNameOverride: String? = nil,
        discoverySource: HarnessDiscoverySource = .loginPath
    ) {
        self.name = name
        self.providerID = providerID ?? HarnessProviderDescriptor.canonicalID(for: name)
        self.executablePath = executablePath
        self.authStatus = authStatus
        self.customArguments = customArguments
        self.displayNameOverride = displayNameOverride
        self.discoverySource = discoverySource
    }

    public var harnessKind: HarnessKind {
        if let descriptor = HarnessProviderDescriptor.descriptor(forIDOrBinary: providerID)
            ?? HarnessProviderDescriptor.descriptor(forIDOrBinary: name) {
            return descriptor.harnessKind
        }
        return .acp
    }

    public var displayName: String {
        if let override = displayNameOverride?.trimmingCharacters(in: .whitespacesAndNewlines), !override.isEmpty {
            return override
        }
        if let descriptor = HarnessProviderDescriptor.descriptor(forIDOrBinary: providerID)
            ?? HarnessProviderDescriptor.descriptor(forIDOrBinary: name) {
            return descriptor.displayName
        }
        return name
    }

    public var acpArguments: [String] {
        if let customArguments {
            return customArguments
        }
        let baseName = URL(fileURLWithPath: executablePath).lastPathComponent.lowercased()
        if providerID == "antigravity" && baseName == "antigravity" {
            if discoverySource == .managedByT3Code {
                let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                    ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
                let ohmDir = appSupport.appendingPathComponent("Ohm/antigravity", isDirectory: true).path
                return ["acp", "--gemini-dir", ohmDir, "--app-data-dir", "ohm"]
            }
            return ["acp"]
        }
        if let descriptor = HarnessProviderDescriptor.descriptor(forIDOrBinary: providerID)
            ?? HarnessProviderDescriptor.descriptor(forIDOrBinary: name) {
            return descriptor.defaultArguments
        }
        switch name {
        case "goose": return ["acp"]
        default: return []
        }
    }
}

public struct DiscoveredMCPServer: Sendable, Codable, Equatable {
    public let name: String
    public let sourcePath: String
    public let transport: String

    public init(name: String, sourcePath: String, transport: String) {
        self.name = name
        self.sourcePath = sourcePath
        self.transport = transport
    }
}

public struct DevSetupReport: Sendable, Codable, Equatable {
    public let loginShell: String
    public let discoveryPATH: [String]
    public let harnesses: [DiscoveredHarness]
    public let mcpServers: [DiscoveredMCPServer]

    public init(
        loginShell: String,
        discoveryPATH: [String],
        harnesses: [DiscoveredHarness],
        mcpServers: [DiscoveredMCPServer]
    ) {
        self.loginShell = loginShell
        self.discoveryPATH = discoveryPATH
        self.harnesses = harnesses
        self.mcpServers = mcpServers
    }

    public func executablePath(for name: String) -> String? {
        let canonical = HarnessProviderDescriptor.canonicalID(for: name)
        return harnesses.first(where: { $0.name == name || $0.providerID == canonical })?.executablePath
    }
}

/// Discovers the user's real login shell, allowlisted PATH, installed CLI harnesses,
/// exit-code auth status, and MCP server metadata without capturing or persisting secrets.
public enum DevSetupScanner {
    /// Every built-in CLI binary Ohm discovers (full T3 Code provider lineup plus Gemini CLI).
    public static let knownHarnesses: [String] = HarnessProviderDescriptor.builtIn.flatMap(\.binaryCandidates)

    private static let defaultPathCacheTTL: TimeInterval = 60.0
    private static let defaultScanCacheTTL: TimeInterval = 30.0
    private static let pathCache = Mutex<[String: (entries: [String], expiresAt: Date)]>([:])
    private static let scanCache = Mutex<[String: (report: DevSetupReport, expiresAt: Date)]>([:])

    /// Clears cached login-shell PATH and setup scan results.
    public static func invalidateCache() {
        pathCache.withLock { $0.removeAll() }
        scanCache.withLock { $0.removeAll() }
    }

    public static func scan(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        providerConfigs: [String: HarnessProviderConfig] = [:],
        checkAuth: Bool = true,
        useCache: Bool = true,
        includeDisabled: Bool = false
    ) -> DevSetupReport {
        scan(
            homeDirectory: homeDirectory,
            pathEntriesOverride: nil,
            providerConfigs: providerConfigs,
            checkAuth: checkAuth,
            useCache: useCache,
            includeDisabled: includeDisabled
        )
    }

    static func scan(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        pathEntriesOverride: [String]?,
        providerConfigs: [String: HarnessProviderConfig] = [:],
        checkAuth: Bool = true,
        useCache: Bool = true,
        includeDisabled: Bool = false
    ) -> DevSetupReport {
        let normalizedHome = homeDirectory.standardizedFileURL
        let now = Date()
        let useDefaultCache = useCache && providerConfigs.isEmpty && !includeDisabled && pathEntriesOverride == nil
        if useDefaultCache {
            let cached: DevSetupReport? = scanCache.withLock { cache in
                if let hit = cache["\(normalizedHome.path)|\(checkAuth)"], hit.expiresAt > now {
                    return hit.report
                }
                if !checkAuth, let fullHit = cache["\(normalizedHome.path)|true"], fullHit.expiresAt > now {
                    return fullHit.report
                }
                return nil
            }
            if let cached { return cached }
        }

        let shell = resolveLoginShell()
        let group = DispatchGroup()
        nonisolated(unsafe) var pathEntries: [String] = pathEntriesOverride ?? []
        nonisolated(unsafe) var mcpServers: [DiscoveredMCPServer] = []

        if pathEntriesOverride == nil {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                pathEntries = captureLoginPATH(shell: shell, homeDirectory: normalizedHome, useCache: useCache)
                group.leave()
            }
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            mcpServers = discoverMCPServers(homeDirectory: normalizedHome)
            group.leave()
        }

        group.wait()
        let harnesses = discoverHarnesses(
            in: pathEntries,
            homeDirectory: normalizedHome,
            providerConfigs: providerConfigs,
            checkAuth: checkAuth,
            includeDisabled: includeDisabled
        )
        let report = DevSetupReport(
            loginShell: shell,
            discoveryPATH: pathEntries,
            harnesses: harnesses,
            mcpServers: mcpServers
        )
        let hasUnreadyAuth = checkAuth && harnesses.contains(where: {
            $0.authStatus == .unauthenticated || $0.authStatus == .unavailable
        })
        if useDefaultCache {
            scanCache.withLock { cache in
                if hasUnreadyAuth {
                    cache.removeValue(forKey: "\(normalizedHome.path)|true")
                    cache.removeValue(forKey: "\(normalizedHome.path)|false")
                } else {
                    cache["\(normalizedHome.path)|\(checkAuth)"] = (report, Date().addingTimeInterval(defaultScanCacheTTL))
                }
            }
        }
        return report
    }

    /// Resolves the real login shell via `getpwuid_r(getuid(), ...)`, supporting fish/zsh/bash.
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
            if !shell.isEmpty {
                return shell
            }
        }
        return "/bin/zsh"
    }

    /// Captures allowlisted discovery `PATH` cleanly via `posix_spawn` (`-l`, `-i`, `-c`, constant command
    /// printing NUL-delimited `PATH`), with a 3-second deadline and process-group kill on timeout.
    /// NEVER captures or persists exported environment variables, tokens, or secrets.
    public static func captureLoginPATH(
        shell: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        timeoutSeconds: TimeInterval = 3.0,
        useCache: Bool = true
    ) -> [String] {
        let normalizedHome = homeDirectory.standardizedFileURL
        let cacheKey = "\(shell)|\(normalizedHome.path)"
        if useCache {
            let now = Date()
            if let hit = pathCache.withLock({ $0[cacheKey] }), hit.expiresAt > now {
                return hit.entries
            }
        }

        let isFish = URL(fileURLWithPath: shell).lastPathComponent == "fish"
        // Constant command: no interpolation, prints NUL-delimited PATH only.
        let command = isFish ? "printf '%s\\0' $PATH" : "printf '%s\\0' \"$PATH\""
        let args = [shell, "-l", "-i", "-c", command]

        var captured: [String] = []
        if let output = runCapturedCommand(
            executable: shell,
            arguments: args,
            environment: [
                "HOME=\(normalizedHome.path)",
                "USER=\(NSUserName())",
                "TERM=xterm-256color"
            ],
            timeoutSeconds: timeoutSeconds
        ) {
            let rawString = String(decoding: output.stdout, as: UTF8.self)
            for chunk in rawString.split(separator: "\0") {
                for entry in chunk.split(separator: ":") {
                    let s = String(entry).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !s.isEmpty && !captured.contains(s) {
                        captured.append(s)
                    }
                }
            }
        }

        // Merge baseline PATH & common developer binary directories while preserving discovered order.
        let fallbackEntries = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init) + [
                normalizedHome.appendingPathComponent(".local/bin").path,
                "/opt/homebrew/bin",
                "/usr/local/bin",
                "/usr/bin",
                "/bin"
            ]
        for entry in fallbackEntries where !entry.isEmpty && !captured.contains(entry) {
            captured.append(entry)
        }
        pathCache.withLock { $0[cacheKey] = (captured, Date().addingTimeInterval(defaultPathCacheTTL)) }
        return captured
    }

    public static func discoverHarnesses(
        in pathEntries: [String],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        providerConfigs: [String: HarnessProviderConfig] = [:],
        checkAuth: Bool = true,
        includeDisabled: Bool = false
    ) -> [DiscoveredHarness] {
        var searchDirs = pathEntries
        let extra = extraToolBinDirectories(homeDirectory: homeDirectory)
        for dir in extra where !searchDirs.contains(dir) {
            searchDirs.append(dir)
        }

        struct Candidate {
            let name: String
            let providerID: String
            let execPath: String
            let customArgs: [String]?
            let displayNameOverride: String?
            let discoverySource: HarnessDiscoverySource
        }

        var matches: [Candidate] = []
        var seenProviderIDs: Set<String> = []

        for descriptor in HarnessProviderDescriptor.builtIn {
            let config = providerConfigs[descriptor.id]
            if !includeDisabled, let config, !config.isEnabled {
                continue
            }
            let resolved: (binaryName: String, path: String, source: HarnessDiscoverySource)? = {
                if let rawCustom = config?.customBinaryPath?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !rawCustom.isEmpty,
                   let customResolved = resolveConfiguredExecutable(rawCustom, in: searchDirs, homeDirectory: homeDirectory) {
                    return (descriptor.binaryCandidates.first ?? descriptor.id, customResolved, .customPath)
                }
                for candidate in descriptor.binaryCandidates {
                    if let path = findExecutable(named: candidate, in: searchDirs) {
                        return (candidate, path, .loginPath)
                    }
                }
                if let wellKnown = discoverWellKnownExecutable(for: descriptor.id, homeDirectory: homeDirectory) {
                    return wellKnown
                }
                return nil
            }()
            guard let resolved else { continue }
            guard seenProviderIDs.insert(descriptor.id).inserted else { continue }
            let customArgs: [String]? = {
                guard let args = config?.customArguments, !args.isEmpty else { return nil }
                return args
            }()
            matches.append(Candidate(
                name: resolved.binaryName,
                providerID: descriptor.id,
                execPath: resolved.path,
                customArgs: customArgs,
                displayNameOverride: config?.displayNameOverride,
                discoverySource: resolved.source
            ))
        }

        // User-added Custom Local ACP providers.
        let customConfigs = providerConfigs.values
            .filter(\.isCustom)
            .sorted { ($0.displayNameOverride ?? $0.id).localizedCaseInsensitiveCompare($1.displayNameOverride ?? $1.id) == .orderedAscending }
        for config in customConfigs {
            if !includeDisabled, !config.isEnabled { continue }
            guard let rawCustom = config.customBinaryPath?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawCustom.isEmpty,
                  let resolvedPath = resolveConfiguredExecutable(rawCustom, in: searchDirs, homeDirectory: homeDirectory),
                  seenProviderIDs.insert(config.id).inserted else {
                continue
            }
            matches.append(Candidate(
                name: config.id,
                providerID: config.id,
                execPath: resolvedPath,
                customArgs: config.customArguments ?? [],
                displayNameOverride: config.displayNameOverride,
                discoverySource: .customPath
            ))
        }

        guard !matches.isEmpty else { return [] }
        guard checkAuth else {
            return matches.map {
                DiscoveredHarness(
                    name: $0.name,
                    executablePath: $0.execPath,
                    authStatus: .unknown,
                    providerID: $0.providerID,
                    customArguments: $0.customArgs,
                    displayNameOverride: $0.displayNameOverride,
                    discoverySource: $0.discoverySource
                )
            }
        }

        let finalSearchDirs = searchDirs
        let results = Mutex<[Int: DiscoveredHarness]>([:])
        let group = DispatchGroup()
        for (index, item) in matches.enumerated() {
            if item.providerID != "claude" && item.providerID != "codex" {
                results.withLock {
                    $0[index] = DiscoveredHarness(
                        name: item.name,
                        executablePath: item.execPath,
                        authStatus: .unknown,
                        providerID: item.providerID,
                        customArguments: item.customArgs,
                        displayNameOverride: item.displayNameOverride,
                        discoverySource: item.discoverySource
                    )
                }
                continue
            }
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let auth = checkHarnessAuth(
                    name: item.providerID,
                    executablePath: item.execPath,
                    pathEntries: finalSearchDirs,
                    homeDirectory: homeDirectory
                )
                results.withLock {
                    $0[index] = DiscoveredHarness(
                        name: item.name,
                        executablePath: item.execPath,
                        authStatus: auth,
                        providerID: item.providerID,
                        customArguments: item.customArgs,
                        displayNameOverride: item.displayNameOverride,
                        discoverySource: item.discoverySource
                    )
                }
                group.leave()
            }
        }
        group.wait()
        return results.withLock { map in
            matches.indices.compactMap { map[$0] }
        }
    }

    private static func extraToolBinDirectories(homeDirectory: URL) -> [String] {
        let fm = FileManager.default
        var dirs: [String] = [
            homeDirectory.appendingPathComponent(".local/bin").path,
            "/opt/homebrew/bin",
            "/usr/local/bin",
            homeDirectory.appendingPathComponent(".bun/bin").path,
            homeDirectory.appendingPathComponent(".npm-global/bin").path,
            homeDirectory.appendingPathComponent("Library/pnpm").path,
            homeDirectory.appendingPathComponent(".volta/bin").path,
            homeDirectory.appendingPathComponent(".deno/bin").path,
            homeDirectory.appendingPathComponent(".cargo/bin").path,
            homeDirectory.appendingPathComponent("go/bin").path,
            homeDirectory.appendingPathComponent(".local/share/mise/shims").path,
            homeDirectory.appendingPathComponent(".asdf/shims").path
        ]
        // Include newest nvm / fnm node bin directories when present.
        let nvmRoot = homeDirectory.appendingPathComponent(".nvm/versions/node", isDirectory: true)
        if let versions = try? fm.contentsOfDirectory(atPath: nvmRoot.path) {
            for v in versions.sorted(by: { $0.compare($1, options: .numeric) == .orderedDescending }).prefix(3) {
                dirs.append(nvmRoot.appendingPathComponent("\(v)/bin").path)
            }
        }
        let fnmRoot = homeDirectory.appendingPathComponent(".local/share/fnm/node-versions", isDirectory: true)
        if let versions = try? fm.contentsOfDirectory(atPath: fnmRoot.path) {
            for v in versions.sorted(by: { $0.compare($1, options: .numeric) == .orderedDescending }).prefix(3) {
                dirs.append(fnmRoot.appendingPathComponent("\(v)/installation/bin").path)
            }
        }
        return dirs.filter { fm.fileExists(atPath: $0) }
    }

    private static func isExecutableFile(_ path: String) -> Bool {
        var st = stat()
        return stat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG && access(path, X_OK) == 0
    }

    /// Searches provider-specific managed and well-known locations (including T3 Code's managed tool installs).
    private static func discoverWellKnownExecutable(
        for providerID: String,
        homeDirectory: URL
    ) -> (binaryName: String, path: String, source: HarnessDiscoverySource)? {
        let fm = FileManager.default
        switch providerID {
        case "antigravity":
            // 1. T3 Code managed Antigravity ACP binary (~/.t3/tools/antigravity-acp/<arch>/active.json -> versions/<releaseId>/antigravity)
            #if arch(arm64)
            let archDirs = ["darwin-arm64", "darwin-x64"]
            #else
            let archDirs = ["darwin-x64", "darwin-arm64"]
            #endif
            for arch in archDirs {
                let base = homeDirectory.appendingPathComponent(".t3/tools/antigravity-acp/\(arch)", isDirectory: true)
                let activeJSON = base.appendingPathComponent("active.json")
                if let data = try? Data(contentsOf: activeJSON),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let releaseID = obj["releaseId"] as? String, !releaseID.isEmpty {
                    let candidate = base.appendingPathComponent("versions/\(releaseID)/antigravity").path
                    if isExecutableFile(candidate) {
                        return ("antigravity", candidate, .managedByT3Code)
                    }
                }
                let versionsDir = base.appendingPathComponent("versions", isDirectory: true)
                if let entries = try? fm.contentsOfDirectory(
                    at: versionsDir,
                    includingPropertiesForKeys: [.contentModificationDateKey],
                    options: [.skipsHiddenFiles]
                ) {
                    let sorted = entries.sorted { lhs, rhs in
                        let ld = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                        let rd = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                        return ld > rd
                    }
                    for dir in sorted {
                        let completeMarker = dir.appendingPathComponent(".install-complete.json").path
                        let bin = dir.appendingPathComponent("antigravity").path
                        if fm.fileExists(atPath: completeMarker), isExecutableFile(bin) {
                            return ("antigravity", bin, .managedByT3Code)
                        }
                    }
                }
            }
            // 2. Conventional Antigravity app/CLI paths
            let conventional: [(String, String)] = [
                ("antigravity", "/Applications/Antigravity.app/Contents/Resources/app/bin/antigravity"),
                ("agy", homeDirectory.appendingPathComponent(".antigravity/antigravity/bin/agy").path),
                ("antigravity", homeDirectory.appendingPathComponent(".antigravity/bin/antigravity").path)
            ]
            for (name, path) in conventional where isExecutableFile(path) {
                return (name, path, .wellKnown)
            }
            return nil

        case "claude":
            let localClaude = homeDirectory.appendingPathComponent(".claude/local/claude").path
            if isExecutableFile(localClaude) {
                return ("claude", localClaude, .wellKnown)
            }
            let versionsDir = homeDirectory.appendingPathComponent(".local/share/claude/versions", isDirectory: true)
            if let entries = try? fm.contentsOfDirectory(atPath: versionsDir.path) {
                for entry in entries.sorted(by: { $0.compare($1, options: .numeric) == .orderedDescending }) {
                    let candidate = versionsDir.appendingPathComponent(entry).path
                    if isExecutableFile(candidate) {
                        return ("claude", candidate, .wellKnown)
                    }
                }
            }
            return nil

        case "opencode":
            let p = homeDirectory.appendingPathComponent(".opencode/bin/opencode").path
            return isExecutableFile(p) ? ("opencode", p, .wellKnown) : nil

        case "cursor":
            let p = homeDirectory.appendingPathComponent(".cursor/bin/cursor-agent").path
            return isExecutableFile(p) ? ("cursor-agent", p, .wellKnown) : nil

        case "kiro":
            let p = homeDirectory.appendingPathComponent(".kiro/bin/kiro-cli").path
            return isExecutableFile(p) ? ("kiro-cli", p, .wellKnown) : nil

        case "grok":
            let p = homeDirectory.appendingPathComponent(".grok/bin/grok").path
            return isExecutableFile(p) ? ("grok", p, .wellKnown) : nil

        default:
            return nil
        }
    }

    /// Resolves a user-configured binary path (absolute, `~/...`, or bare executable name in PATH).
    public static func resolveConfiguredExecutable(
        _ rawPath: String,
        in directories: [String],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("/") {
            let expanded: String
            if trimmed == "~" {
                expanded = homeDirectory.path
            } else if trimmed.hasPrefix("~/") {
                expanded = homeDirectory.appendingPathComponent(String(trimmed.dropFirst(2))).path
            } else {
                expanded = trimmed
            }
            var st = stat()
            if stat(expanded, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, access(expanded, X_OK) == 0 {
                return expanded
            }
            return nil
        }
        return findExecutable(named: trimmed, in: directories)
    }

    public static func checkHarnessAuth(
        name: String,
        executablePath: String,
        pathEntries: [String],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        timeoutSeconds: TimeInterval = 4.0
    ) -> HarnessAuthStatus {
        var resolvedExecutable = executablePath
        var extraEnv: [String] = []
        let args: [String]
        switch name {
        case "claude":
            if let configDir = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !configDir.isEmpty {
                extraEnv.append("CLAUDE_CONFIG_DIR=\(configDir)")
            }
            args = [executablePath, "auth", "status"]
        case "codex":
            if let native = CodexHarness.resolveNativeExecutable(executablePath) {
                resolvedExecutable = native.binary
                extraEnv.append("CODEX_MANAGED_PACKAGE_ROOT=\(native.packageRoot)")
                extraEnv.append("CODEX_MANAGED_BY_NPM=1")
            }
            args = [resolvedExecutable, "login", "status"]
        default:
            return .unknown
        }

        let pathEnv = "PATH=\(pathEntries.joined(separator: ":"))"
        let homeEnv = "HOME=\(homeDirectory.path)"
        let userName = NSUserName()
        let exitCode = runExitCodeOnly(
            executable: resolvedExecutable,
            arguments: args,
            environment: [homeEnv, "USER=\(userName)", "LOGNAME=\(userName)", pathEnv] + extraEnv,
            timeoutSeconds: timeoutSeconds
        )
        guard let exitCode else { return .unavailable }
        return exitCode == 0 ? .authenticated : .unauthenticated
    }

    /// Reads ONLY server names, config paths, and transport kinds from `~/.claude.json` and `~/.codex/config.toml`.
    /// Never copies or retains env vars, headers, or credentials.
    public static func discoverMCPServers(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [DiscoveredMCPServer] {
        var servers: [DiscoveredMCPServer] = []

        let claudeConfig = homeDirectory.appendingPathComponent(".claude.json")
        if let data = try? Data(contentsOf: claudeConfig),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let topServers = root["mcpServers"] as? [String: Any] {
                for (name, val) in topServers.sorted(by: { $0.key < $1.key }) {
                    let transport = ((val as? [String: Any])?["type"] as? String) ?? "stdio"
                    servers.append(DiscoveredMCPServer(name: name, sourcePath: claudeConfig.path, transport: transport))
                }
            }
            if let projects = root["projects"] as? [String: Any] {
                for (_, projVal) in projects {
                    if let projDict = projVal as? [String: Any],
                       let projServers = projDict["mcpServers"] as? [String: Any] {
                        for (name, val) in projServers.sorted(by: { $0.key < $1.key }) {
                            let transport = ((val as? [String: Any])?["type"] as? String) ?? "stdio"
                            if !servers.contains(where: { $0.name == name && $0.sourcePath == claudeConfig.path }) {
                                servers.append(DiscoveredMCPServer(name: name, sourcePath: claudeConfig.path, transport: transport))
                            }
                        }
                    }
                }
            }
        }

        let codexConfig = homeDirectory.appendingPathComponent(".codex/config.toml")
        if let rawToml = try? String(contentsOf: codexConfig, encoding: .utf8) {
            for line in rawToml.split(separator: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("[mcp_servers.") && trimmed.hasSuffix("]") {
                    let inner = String(trimmed.dropFirst("[mcp_servers.".count).dropLast())
                    let name = inner.split(separator: ".").first.map(String.init) ?? inner
                    let cleaned = name.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                    if !cleaned.isEmpty && !servers.contains(where: { $0.name == cleaned && $0.sourcePath == codexConfig.path }) {
                        servers.append(DiscoveredMCPServer(name: cleaned, sourcePath: codexConfig.path, transport: "stdio"))
                    }
                }
            }
        }

        return servers
    }

    // MARK: - POSIX Spawn Helpers

    private static func findExecutable(named name: String, in directories: [String]) -> String? {
        for dir in directories {
            let candidate = (dir as NSString).appendingPathComponent(name)
            var st = stat()
            if stat(candidate, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, access(candidate, X_OK) == 0 {
                return candidate
            }
        }
        return nil
    }

    public static func piModels(in report: DevSetupReport) -> [HarnessModel] {
        guard report.harnesses.contains(where: { $0.providerID == "pi" }),
              let pi = findExecutable(named: "pi", in: report.discoveryPATH) else { return [] }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = report.discoveryPATH.joined(separator: ":")
        guard let output = runCapturedCommand(executable: pi, arguments: [pi, "--list-models"],
            environment: env.map { "\($0.key)=\($0.value)" }, timeoutSeconds: 4), output.exitCode == 0 else { return [] }
        return parsePiModels(String(decoding: output.stdout, as: UTF8.self))
    }

    static func parsePiModels(_ table: String) -> [HarnessModel] {
        var seen = Set<String>()
        return table.split(whereSeparator: \.isNewline).compactMap { row in
            let fields = row.split(whereSeparator: \.isWhitespace)
            guard fields.count == 6, ["yes", "no"].contains(fields[4]) else { return nil }
            let id = "\(fields[0])/\(fields[1])"
            guard seen.insert(id).inserted else { return nil }
            let thinking = fields[4] == "yes"
            let name = fields[1].split(separator: "-").map { $0 == "gpt" ? "GPT" : $0.capitalized }
                .joined(separator: " ").replacingOccurrences(of: #"(?<=\d) (?=\d)"#, with: ".", options: .regularExpression)
            return HarnessModel(id: id, name: name, efforts: thinking ? [.low, .medium, .high] : [],
                defaultEffort: thinking ? .medium : .off)
        }
    }

    private struct SpawnOutput {
        let exitCode: Int32
        let stdout: Data
    }

    private static func runCapturedCommand(
        executable: String,
        arguments: [String],
        environment: [String],
        timeoutSeconds: TimeInterval
    ) -> SpawnOutput? {
        var pipeFDs: [Int32] = [0, 0]
        guard pipe(&pipeFDs) == 0 else { return nil }
        let readFD = pipeFDs[0]
        let writeFD = pipeFDs[1]

        let devNull = open("/dev/null", O_RDWR)
        defer {
            if devNull >= 0 { close(devNull) }
        }

        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }
        if devNull >= 0 {
            posix_spawn_file_actions_adddup2(&fileActions, devNull, STDIN_FILENO)
            posix_spawn_file_actions_adddup2(&fileActions, devNull, STDERR_FILENO)
        }
        posix_spawn_file_actions_adddup2(&fileActions, writeFD, STDOUT_FILENO)
        posix_spawn_file_actions_addclose(&fileActions, readFD)
        posix_spawn_file_actions_addclose(&fileActions, writeFD)

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&attr, 0)

        var pid: pid_t = 0
        let spawnStatus = withCStringArray(arguments) { argv in
            withCStringArray(environment) { envp in
                posix_spawn(&pid, executable, &fileActions, &attr, argv, envp)
            }
        }
        close(writeFD)

        guard spawnStatus == 0, pid > 0 else {
            close(readFD)
            return nil
        }

        let handle = FileHandle(fileDescriptor: readFD, closeOnDealloc: true)
        nonisolated(unsafe) var stdoutData = Data()
        let readGroup = DispatchGroup()
        readGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stdoutData = handle.readDataToEndOfFile()
            readGroup.leave()
        }

        guard let exitCode = waitWithTimeout(pid: pid, timeoutSeconds: timeoutSeconds) else {
            kill(-pid, SIGKILL)
            _ = reap(pid: pid)
            _ = readGroup.wait(timeout: .now() + .milliseconds(200))
            return nil
        }
        _ = readGroup.wait(timeout: .now() + .milliseconds(500))
        return SpawnOutput(exitCode: exitCode, stdout: stdoutData)
    }

    private static func runExitCodeOnly(
        executable: String,
        arguments: [String],
        environment: [String],
        timeoutSeconds: TimeInterval
    ) -> Int32? {
        let devNull = open("/dev/null", O_RDWR)
        defer {
            if devNull >= 0 { close(devNull) }
        }

        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }
        if devNull >= 0 {
            posix_spawn_file_actions_adddup2(&fileActions, devNull, STDIN_FILENO)
            posix_spawn_file_actions_adddup2(&fileActions, devNull, STDOUT_FILENO)
            posix_spawn_file_actions_adddup2(&fileActions, devNull, STDERR_FILENO)
        }

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&attr, 0)

        var pid: pid_t = 0
        let spawnStatus = withCStringArray(arguments) { argv in
            withCStringArray(environment) { envp in
                posix_spawn(&pid, executable, &fileActions, &attr, argv, envp)
            }
        }
        guard spawnStatus == 0, pid > 0 else { return nil }

        guard let exitCode = waitWithTimeout(pid: pid, timeoutSeconds: timeoutSeconds) else {
            kill(-pid, SIGKILL)
            _ = reap(pid: pid)
            return nil
        }
        return exitCode
    }

    private static func waitWithTimeout(pid: pid_t, timeoutSeconds: TimeInterval) -> Int32? {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        var status: Int32 = 0
        var sleepUs: useconds_t = 500
        while Date() < deadline {
            let res = waitpid(pid, &status, WNOHANG)
            if res == pid {
                return extractExitCode(status)
            }
            if res < 0 {
                return nil
            }
            usleep(sleepUs)
            sleepUs = min(15_000, sleepUs * 2)
        }
        return nil
    }

    private static func reap(pid: pid_t) -> Int32? {
        var status: Int32 = 0
        let res = waitpid(pid, &status, 0)
        return res == pid ? extractExitCode(status) : nil
    }

    private static func extractExitCode(_ status: Int32) -> Int32 {
        if (status & 0x7f) == 0 {
            return (status >> 8) & 0xff
        }
        return 128 + (status & 0x7f)
    }

    static func withCStringArray<R>(
        _ strings: [String],
        body: (UnsafePointer<UnsafeMutablePointer<CChar>?>) -> R
    ) -> R {
        var cStrings: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) }
        cStrings.append(nil)
        defer {
            for ptr in cStrings where ptr != nil {
                free(ptr)
            }
        }
        return cStrings.withUnsafeBufferPointer { buf in
            body(buf.baseAddress!)
        }
    }
}
