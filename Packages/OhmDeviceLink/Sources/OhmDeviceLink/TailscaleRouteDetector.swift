import Darwin
import Foundation
import OhmCore

// MARK: - Zero-Config Tailscale ("tailcat") Route Auto-Detection

/// Detected Tailscale node metadata on this device.
public struct TailscaleNodeInfo: Codable, Sendable, Equatable {
    /// Tailscale IPv4 address in the CGNAT 100.64.0.0/10 range (from local `utun` interfaces).
    public let ipv4: String?
    /// Tailscale MagicDNS host name (e.g. `mini.tail8b9c7.ts.net`), when available.
    public let magicDNSName: String?

    public init(ipv4: String? = nil, magicDNSName: String? = nil) {
        self.ipv4 = ipv4
        self.magicDNSName = magicDNSName
    }

    public var isAvailable: Bool {
        ipv4 != nil || magicDNSName != nil
    }
}

/// Discovers local Tailscale addresses with zero configuration so `ohm://pair` invites
/// automatically carry both Bonjour LAN and Tailscale TCP routes.
public enum TailscaleRouteDetector {
    /// Sub-millisecond POSIX `getifaddrs()` scan for active `utun*` IPv4 addresses inside
    /// Tailscale's CGNAT block `100.64.0.0/10` (`100.64.0.0` .. `100.127.255.255`).
    /// Works identically on macOS and iOS without spawning any subprocess.
    public static func detectLocalTailscaleIPv4() -> String? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        var candidates: [(name: String, ip: String)] = []
        while let current = cursor {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && isRunning && !isLoopback,
                let namePtr = current.pointee.ifa_name,
                let addrPtr = current.pointee.ifa_addr,
                addrPtr.pointee.sa_family == UInt8(AF_INET)
            {
                let ifName = String(cString: namePtr)
                if ifName.hasPrefix("utun") {
                    let sin = addrPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                    let hostOrder = UInt32(bigEndian: sin.sin_addr.s_addr)
                    // Tailscale CGNAT range: 100.64.0.0/10 -> top 10 bits == 01100100_01 (0x6440_0000)
                    if (hostOrder & 0xFFC0_0000) == 0x6440_0000 {
                        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                        var addr = sin.sin_addr
                        if inet_ntop(AF_INET, &addr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
                            let ip = String(
                                decoding: buf.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
                            candidates.append((ifName, ip))
                        }
                    }
                }
            }
            cursor = current.pointee.ifa_next
        }
        return candidates.sorted { $0.name < $1.name }.first?.ip
    }

    /// Detects both the local Tailscale IPv4 and (on macOS, when the `tailscale` CLI is
    /// installed and responsive) the node's MagicDNS hostname. Never blocks for long.
    public static func detectNodeInfo(includeMagicDNS: Bool = true) async -> TailscaleNodeInfo {
        let localIP = detectLocalTailscaleIPv4()
        #if os(macOS)
            guard includeMagicDNS else {
                return TailscaleNodeInfo(ipv4: localIP, magicDNSName: nil)
            }
            let cliInfo = await Task.detached(priority: .utility) {
                Self.queryTailscaleCLIStatus(timeoutSeconds: 1.2)
            }.value
            return TailscaleNodeInfo(
                ipv4: localIP ?? cliInfo.ipv4,
                magicDNSName: cliInfo.magicDNSName
            )
        #else
            return TailscaleNodeInfo(ipv4: localIP, magicDNSName: nil)
        #endif
    }

    /// Builds the ordered route list embedded in every `ohm://pair` invite:
    /// 1. Bonjour LAN (instant zero-latency on same Wi-Fi),
    /// 2. Tailscale MagicDNS TCP (seamless across corporate/remote networks, survives IP rotation),
    /// 3. Tailscale CGNAT IPv4 TCP (works even when corporate DNS overrides MagicDNS).
    public static func buildHostRoutes(
        serviceName: String,
        port: UInt16?,
        nodeInfo: TailscaleNodeInfo? = nil
    ) async -> [LinkRoute] {
        let resolvedInfo: TailscaleNodeInfo
        if let nodeInfo {
            resolvedInfo = nodeInfo
        } else {
            resolvedInfo = await detectNodeInfo()
        }
        return buildHostRoutesSync(serviceName: serviceName, port: port, nodeInfo: resolvedInfo)
    }

    public static func buildHostRoutesSync(
        serviceName: String,
        port: UInt16?,
        nodeInfo: TailscaleNodeInfo
    ) -> [LinkRoute] {
        let routePort = Int(port ?? LANLinkTransport.defaultPort)
        var routes: [LinkRoute] = [
            LinkRoute(kind: .bonjourLAN, endpoint: serviceName, port: routePort, serviceName: serviceName)
        ]
        if let dns = normalizeMagicDNS(nodeInfo.magicDNSName) {
            routes.append(LinkRoute(kind: .tailscaleTCP, endpoint: dns, port: routePort))
        }
        if let ip = nodeInfo.ipv4?.trimmingCharacters(in: .whitespacesAndNewlines),
            !ip.isEmpty,
            !routes.contains(where: { $0.kind == .tailscaleTCP && $0.endpoint == ip })
        {
            routes.append(LinkRoute(kind: .tailscaleTCP, endpoint: ip, port: routePort))
        }
        return routes
    }

    /// Normalizes a Tailscale MagicDNS name by trimming whitespace and any trailing dot.
    static func normalizeMagicDNS(_ raw: String?) -> String? {
        guard var trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        while trimmed.hasSuffix(".") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty, trimmed.contains(".") else { return nil }
        return trimmed
    }

    #if os(macOS)
        private static let candidateCLIPaths = [
            "/opt/homebrew/bin/tailscale",
            "/usr/local/bin/tailscale",
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
        ]

        private static func queryTailscaleCLIStatus(timeoutSeconds: TimeInterval) -> TailscaleNodeInfo {
            guard let executable = candidateCLIPaths.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
            else {
                return TailscaleNodeInfo()
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = ["status", "--json", "--peers=false"]
            let stdout = Pipe()
            process.standardOutput = stdout
            process.standardError = FileHandle.nullDevice

            let finished = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in finished.signal() }
            do {
                try process.run()
            } catch {
                return TailscaleNodeInfo()
            }

            // Drain stdout concurrently so large responses can never fill the pipe buffer and deadlock.
            let outputLock = NSLock()
            var outputData = Data()
            let readDone = DispatchSemaphore(value: 0)
            DispatchQueue.global(qos: .utility).async {
                let data = stdout.fileHandleForReading.readDataToEndOfFile()
                outputLock.lock()
                outputData = data
                outputLock.unlock()
                readDone.signal()
            }

            if finished.wait(timeout: .now() + timeoutSeconds) == .timedOut {
                process.terminate()
                _ = finished.wait(timeout: .now() + 0.2)
                _ = readDone.wait(timeout: .now() + 0.2)
                return TailscaleNodeInfo()
            }
            _ = readDone.wait(timeout: .now() + 0.5)
            guard process.terminationStatus == 0 else {
                return TailscaleNodeInfo()
            }
            outputLock.lock()
            let data = outputData
            outputLock.unlock()
            return parseTailscaleStatusJSON(data)
        }
    #endif

    /// Parses `tailscale status --json` output for `Self.DNSName` and IPv4 address.
    static func parseTailscaleStatusJSON(_ data: Data) -> TailscaleNodeInfo {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let selfNode = root["Self"] as? [String: Any]
        else {
            return TailscaleNodeInfo()
        }
        let dns = normalizeMagicDNS(selfNode["DNSName"] as? String)
        let ips = selfNode["TailscaleIPs"] as? [String] ?? []
        let ipv4 = ips.first { ip in
            let parts = ip.split(separator: ".")
            guard parts.count == 4, let first = UInt8(parts[0]), let second = UInt8(parts[1]) else { return false }
            return first == 100 && second >= 64 && second <= 127
        }
        return TailscaleNodeInfo(ipv4: ipv4, magicDNSName: dns)
    }
}
