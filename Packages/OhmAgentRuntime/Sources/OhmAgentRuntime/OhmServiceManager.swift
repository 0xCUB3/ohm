import Darwin
import Foundation

/// Installs, uninstalls, and checks the status of the `ohmd` headless multi-Mac LaunchAgent
/// (`~/Library/LaunchAgents/app.ohm.ohmd.plist`). Never touches system-wide `/Library/LaunchDaemons`.
public struct OhmServiceManager: Sendable {
    // MARK: - Types

    public struct Status: Sendable, Equatable, Codable {
        public let label: String
        public let plistPath: String
        public let binaryPath: String?
        public let isInstalled: Bool
        public let isRunning: Bool
        public let pid: Int32?

        public init(
            label: String, plistPath: String, binaryPath: String?, isInstalled: Bool, isRunning: Bool, pid: Int32?
        ) {
            self.label = label
            self.plistPath = plistPath
            self.binaryPath = binaryPath
            self.isInstalled = isInstalled
            self.isRunning = isRunning
            self.pid = pid
        }
    }

    // MARK: - Static Variables

    public static let label = "app.ohm.ohmd"

    // MARK: - Variables

    public let homeDirectory: URL

    public var plistURL: URL {
        homeDirectory.appendingPathComponent("Library/LaunchAgents/\(Self.label).plist")
    }

    public var logURL: URL {
        homeDirectory.appendingPathComponent("Library/Logs/Ohm/ohmd.log")
    }

    public var controlSocketURL: URL {
        homeDirectory.appendingPathComponent("Library/Application Support/Ohm/run/ohmd.sock")
    }

    // MARK: - Initializers

    public init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.homeDirectory = homeDirectory.standardizedFileURL
    }

    // MARK: - Actions

    /// Resolves `ohmd` next to the running `ohm` binary, in `/Applications/Ohm.app/Contents/Helpers/ohmd`, or `~/.local/bin/ohmd`.
    public static func resolveDaemonBinary(
        explicit: String? = nil, alongside currentCLIPath: String = OhmCLIArgParser.currentExecutablePath()
    ) -> String? {
        let fm = FileManager.default
        if let explicit, !explicit.isEmpty, fm.isExecutableFile(atPath: explicit) {
            return URL(fileURLWithPath: explicit).standardizedFileURL.path
        }
        let sibling = URL(fileURLWithPath: currentCLIPath).deletingLastPathComponent().appendingPathComponent("ohmd")
            .path
        let candidates = [
            sibling,
            "/Applications/Ohm.app/Contents/Helpers/ohmd",
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/ohmd").path,
        ]
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    /// Generates the LaunchAgent property list dictionary for `ohmd`.
    public func plistDictionary(binaryPath: String) -> [String: Any] {
        [
            "Label": Self.label,
            "ProgramArguments": [binaryPath],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "LowPriorityIO": true,
            "ProcessType": "Background",
            "StandardOutPath": logURL.path,
            "StandardErrorPath": logURL.path,
        ]
    }

    /// Writes the LaunchAgent plist and loads it via `launchctl bootstrap` when `load` is true.
    @discardableResult
    public func install(binaryPath: String, load: Bool = true) throws -> Status {
        let fm = FileManager.default
        try fm.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(
            fromPropertyList: plistDictionary(binaryPath: binaryPath), format: .xml, options: 0)
        try data.write(to: plistURL, options: .atomic)
        chmod(plistURL.path, 0o644)

        if load {
            let domain = "gui/\(getuid())"
            _ = runLaunchctl(["bootout", "\(domain)/\(Self.label)"])
            _ = runLaunchctl(["bootstrap", domain, plistURL.path])
        }
        return status(checkLaunchctl: load)
    }

    /// Unloads the LaunchAgent and removes its plist file.
    @discardableResult
    public func uninstall(unload: Bool = true) throws -> Bool {
        if unload {
            let domain = "gui/\(getuid())"
            _ = runLaunchctl(["bootout", "\(domain)/\(Self.label)"])
        }
        guard FileManager.default.fileExists(atPath: plistURL.path) else { return false }
        try FileManager.default.removeItem(at: plistURL)
        return true
    }

    /// Returns whether `ohmd` is installed and running.
    public func status(checkLaunchctl: Bool = true) -> Status {
        let installed = FileManager.default.fileExists(atPath: plistURL.path)
        var configuredBinary: String?
        if installed,
            let data = try? Data(contentsOf: plistURL),
            let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            let args = plist["ProgramArguments"] as? [String]
        {
            configuredBinary = args.first
        }
        var pid: Int32?
        if checkLaunchctl, let out = runLaunchctl(["print", "gui/\(getuid())/\(Self.label)"]) {
            for line in out.split(separator: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("pid = "), let parsed = Int32(trimmed.dropFirst("pid = ".count)) {
                    pid = parsed
                    break
                }
            }
        }
        let socketLive = OhmSocketClient.isOwnedLiveSocket(at: controlSocketURL)
        return Status(
            label: Self.label,
            plistPath: plistURL.path,
            binaryPath: configuredBinary,
            isInstalled: installed,
            isRunning: pid != nil || socketLive,
            pid: pid
        )
    }

    /// Sends one JSON command to the running `ohmd` local control socket (`0600`).
    public func callControl(_ payload: [String: Any]) throws -> [String: Any] {
        guard let fd = OhmMCPStdioBridge.connectUnixSocket(path: controlSocketURL.path) else {
            throw OhmSocketClientError.toolFailed("ohmd isn't running. Start it with `ohm service install` or `ohmd`.")
        }
        defer { close(fd) }
        SubprocessLifecycle.disableSigpipe(fd: fd)
        var timeout = timeval(tv_sec: 30, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let data = Data((OhmJSON.string(payload) + "\n").utf8)
        guard OhmMCPStdioBridge.writeAll(fd: fd, data: data),
            let line = OhmMCPStdioBridge.readLineFromFD(fd),
            let response = OhmJSON.parseObject(line)
        else {
            throw OhmSocketClientError.noResponse
        }
        return response
    }

    private func runLaunchctl(_ arguments: [String]) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        proc.arguments = arguments
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = FileHandle.nullDevice
        proc.standardInput = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        } catch {
            return nil
        }
    }
}
