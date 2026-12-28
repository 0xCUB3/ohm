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

    public var appControlSocketURL: URL {
        homeDirectory.appendingPathComponent("Library/Application Support/Ohm/run/ohm-app.sock")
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

    public enum ServiceError: LocalizedError {
        case launchctlFailed(command: String, exitCode: Int32, detail: String)

        public var errorDescription: String? {
            switch self {
            case .launchctlFailed(let command, let code, let detail):
                let suffix = detail.isEmpty ? "" : ": \(detail)"
                return "launchctl \(command) failed (exit \(code))\(suffix)"
            }
        }
    }

    /// Generates the LaunchAgent property list dictionary for `ohmd`, embedding the user's login PATH so
    /// launchd-spawned CLI harnesses can locate `node`, `claude`, `codex`, and `agy`.
    public func plistDictionary(
        binaryPath: String,
        loginPATH: String = HarnessDiscovery.captureLoginPATH().joined(separator: ":")
    ) -> [String: Any] {
        var dict: [String: Any] = [
            "Label": Self.label,
            "ProgramArguments": [binaryPath],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "LowPriorityIO": true,
            "ProcessType": "Background",
            "StandardOutPath": logURL.path,
            "StandardErrorPath": logURL.path,
        ]
        if !loginPATH.isEmpty {
            dict["EnvironmentVariables"] = ["PATH": loginPATH]
        }
        return dict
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
            let target = "\(domain)/\(Self.label)"
            _ = runLaunchctlResult(["bootout", target])
            // Wait up to 3 seconds for the prior instance to finish exiting before bootstrapping.
            let deadline = Date().addingTimeInterval(3.0)
            while Date() < deadline {
                let probe = runLaunchctlResult(["print", target])
                if probe.exitCode != 0 { break }
                Thread.sleep(forTimeInterval: 0.1)
            }
            let boot = runLaunchctlResult(["bootstrap", domain, plistURL.path])
            if boot.exitCode != 0 {
                throw ServiceError.launchctlFailed(command: "bootstrap", exitCode: boot.exitCode, detail: boot.stderr)
            }
        }
        return status(checkLaunchctl: load)
    }

    /// Unloads the LaunchAgent and removes its plist file.
    @discardableResult
    public func uninstall(unload: Bool = true) throws -> Bool {
        if unload {
            let domain = "gui/\(getuid())"
            _ = runLaunchctlResult(["bootout", "\(domain)/\(Self.label)"])
        }
        guard FileManager.default.fileExists(atPath: plistURL.path) else { return false }
        try FileManager.default.removeItem(at: plistURL)
        return true
    }

    /// Returns whether `ohmd` is installed and actively responding.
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
        if checkLaunchctl {
            let out = runLaunchctlResult(["print", "gui/\(getuid())/\(Self.label)"])
            if out.exitCode == 0 {
                for line in out.stdout.split(separator: "\n") {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if trimmed.hasPrefix("pid = "), let parsed = Int32(trimmed.dropFirst("pid = ".count)) {
                        pid = parsed
                        break
                    }
                }
            }
        }
        var rpcAlive = false
        if let reply = try? callControl(["action": "status"], timeoutSeconds: 1), reply["ok"] as? Bool == true {
            rpcAlive = true
            if pid == nil, let rpcPID = reply["pid"] as? Int {
                pid = Int32(rpcPID)
            }
        }
        return Status(
            label: Self.label,
            plistPath: plistURL.path,
            binaryPath: configuredBinary,
            isInstalled: installed,
            isRunning: pid != nil || rpcAlive,
            pid: pid
        )
    }

    /// Sends one JSON command to the running `ohmd` local control socket (`0600`).
    public func callControl(_ payload: [String: Any], timeoutSeconds: Int = 30) throws -> [String: Any] {
        try callSocket(
            at: controlSocketURL.path,
            payload: payload,
            timeoutSeconds: timeoutSeconds,
            notRunningMessage: "ohmd isn't running. Start it with `ohm service install` or `ohmd`."
        )
    }

    /// Sends one JSON command to the running `Ohm.app` local Device Link & Sync control socket (`0600`),
    /// attaching the user's `0600` Ohm session key automatically.
    public func callAppControl(
        _ payload: [String: Any],
        nonce: String? = nil,
        timeoutSeconds: Int = 60
    ) throws -> [String: Any] {
        try callSocket(
            at: appControlSocketURL.path,
            payload: signed(payload, nonce: nonce),
            timeoutSeconds: timeoutSeconds,
            notRunningMessage:
                "Ohm isn't running with Command Line enabled. Open Ohm (Settings → Advanced → Command Line) and try again."
        )
    }

    /// Prefers the running `Ohm.app` control socket and falls back to `ohmd` ONLY when
    /// connecting to `Ohm.app`'s socket fails (never after the app already received the request).
    public func callAppOrDaemonControl(
        _ payload: [String: Any],
        nonce: String? = nil,
        timeoutSeconds: Int = 60
    ) throws -> [String: Any] {
        if let fd = OhmMCPStdioBridge.connectUnixSocket(path: appControlSocketURL.path) {
            return try exchange(fd: fd, payload: signed(payload, nonce: nonce), timeoutSeconds: timeoutSeconds)
        }
        return try callSocket(
            at: controlSocketURL.path,
            payload: payload,
            timeoutSeconds: timeoutSeconds,
            notRunningMessage:
                "Neither Ohm nor ohmd is running. Open Ohm or start `ohmd` (`ohm service install`)."
        )
    }

    private func signed(_ payload: [String: Any], nonce: String?) -> [String: Any] {
        var copy = payload
        if let resolvedNonce = resolveSessionNonce(override: nonce) {
            copy["nonce"] = resolvedNonce
        }
        return copy
    }

    private func resolveSessionNonce(override: String?) -> String? {
        if let override, !override.isEmpty { return override }
        // `ohm-app.sock` always validates against the persistent `mcp.key`; an inner Ask harness may export
        // an ephemeral per-thread `OHM_MCP_NONCE` for its own socket, which must not shadow `mcp.key`.
        let keyURL = appControlSocketURL.deletingLastPathComponent().appendingPathComponent("mcp.key")
        if let raw = try? String(contentsOf: keyURL, encoding: .utf8) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        if let env = ProcessInfo.processInfo.environment["OHM_MCP_NONCE"], !env.isEmpty { return env }
        return nil
    }

    private func callSocket(
        at socketPath: String,
        payload: [String: Any],
        timeoutSeconds: Int,
        notRunningMessage: String
    ) throws -> [String: Any] {
        guard let fd = OhmMCPStdioBridge.connectUnixSocket(path: socketPath) else {
            throw OhmSocketClientError.toolFailed(notRunningMessage)
        }
        return try exchange(fd: fd, payload: payload, timeoutSeconds: timeoutSeconds)
    }

    private func exchange(fd: Int32, payload: [String: Any], timeoutSeconds: Int) throws -> [String: Any] {
        defer { close(fd) }
        var timeout = timeval(tv_sec: max(1, timeoutSeconds), tv_usec: 0)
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

    private func runLaunchctlResult(_ arguments: [String]) -> (exitCode: Int32, stdout: String, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        proc.arguments = arguments
        let out = Pipe()
        let err = Pipe()
        proc.standardOutput = out
        proc.standardError = err
        proc.standardInput = FileHandle.nullDevice
        do {
            try proc.run()
            let outData = out.fileHandleForReading.readDataToEndOfFile()
            let errData = err.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return (
                proc.terminationStatus,
                String(decoding: outData, as: UTF8.self),
                String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            )
        } catch {
            return (-1, "", error.localizedDescription)
        }
    }
}
