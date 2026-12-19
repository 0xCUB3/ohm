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
    public let customArguments: [String]?
    public let displayNameOverride: String?

    public init(
        name: String,
        executablePath: String,
        authStatus: HarnessAuthStatus,
        providerID: String? = nil,
        customArguments: [String]? = nil,
        displayNameOverride: String? = nil
    ) {
        self.name = name
        self.providerID = providerID ?? HarnessProviderDescriptor.canonicalID(for: name)
        self.executablePath = executablePath
        self.authStatus = authStatus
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
        if providerID == "antigravity" && baseName == "antigravity" {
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
            return CodexHarness(executablePath: executablePath, ohmBinaryPath: ohmBinaryPath)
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
        checkAuth: Bool = true,
        useCache: Bool = true
    ) -> HarnessDiscoveryReport {
        let home = homeDirectory.standardizedFileURL
        let cacheKey = "\(home.path)|\(checkAuth)"
        if useCache, pathEntriesOverride == nil,
            let hit = scanCache.withLock({ $0[cacheKey] }), hit.expiresAt > Date()
        {
            return hit.report
        }

        let shell = resolveLoginShell()
        let pathEntries = pathEntriesOverride ?? captureLoginPATH(shell: shell, homeDirectory: home, useCache: useCache)
        let harnesses = discoverHarnesses(in: pathEntries, homeDirectory: home, checkAuth: checkAuth)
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
        checkAuth: Bool
    ) -> [DiscoveredHarness] {
        var found: [(index: Int, descriptor: HarnessProviderDescriptor, binary: String, path: String)] = []
        let descriptors = HarnessProviderDescriptor.builtIn.filter { supportedKinds.contains($0.harnessKind) }
        for (index, descriptor) in descriptors.enumerated() {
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
                let status = probeAuth(
                    providerID: item.descriptor.id, executablePath: item.path, pathEntries: pathEntries)
                let harness = DiscoveredHarness(
                    name: item.binary,
                    executablePath: item.path,
                    authStatus: status,
                    providerID: item.descriptor.id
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

    private static func probeAuth(providerID: String, executablePath: String, pathEntries: [String])
        -> HarnessAuthStatus
    {
        let args: [String]
        switch providerID {
        case "claude": args = ["auth", "status"]
        case "codex": args = ["login", "status"]
        default: return .unknown
        }
        var env = ProcessInfo.processInfo.environment
        if !pathEntries.isEmpty { env["PATH"] = pathEntries.joined(separator: ":") }
        guard let code = runExitCode(executable: executablePath, arguments: args, environment: env, timeoutSeconds: 2.5)
        else {
            return .unknown
        }
        return code == 0 ? .authenticated : .unauthenticated
    }

    private static func runProbe(executable: String, arguments: [String], timeoutSeconds: TimeInterval) -> String? {
        guard FileManager.default.isExecutableFile(atPath: executable) else { return nil }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = FileHandle.nullDevice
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
        return String(decoding: data, as: UTF8.self)
    }

    private static func runExitCode(
        executable: String,
        arguments: [String],
        environment: [String: String],
        timeoutSeconds: TimeInterval
    ) -> Int32? {
        guard FileManager.default.isExecutableFile(atPath: executable) else { return nil }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.environment = environment
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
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
        return proc.terminationStatus
    }
}
