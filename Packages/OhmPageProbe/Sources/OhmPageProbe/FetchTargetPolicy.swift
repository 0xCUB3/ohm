import Darwin
import Foundation

/// Which addresses a fetch may reach, so that neither a page's link, a redirect nor a name that resolves inward
/// reads this Mac, its network or a cloud metadata service. A fetch that began on loopback may stay there.
public enum FetchTargetPolicy {
    /// Judges the address as written, before any name is looked up.
    static func isTargetURLAllowed(initialURL: URL, candidateURL: URL?) -> Bool {
        guard let candidateURL,
            let scheme = candidateURL.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            let rawHost = candidateURL.host,
            let normalizedHost = normalizeHostForScope(rawHost)
        else {
            return false
        }
        guard let initScheme = initialURL.scheme?.lowercased(),
            initScheme == "http" || initScheme == "https",
            let initRawHost = initialURL.host,
            let initHost = normalizeHostForScope(initRawHost)
        else {
            return false
        }

        if isLoopbackHost(initHost) {
            // Allow loopback-to-loopback (or public) when the fetch began on loopback; always block link-local / RFC1918.
            if isLinkLocalOrPrivateHost(normalizedHost) && !isLoopbackHost(normalizedHost) {
                return false
            }
            return true
        }

        // A fetch that began elsewhere: block loopback, link-local, and private RFC1918 targets.
        if isLoopbackHost(normalizedHost) || isLinkLocalOrPrivateHost(normalizedHost) {
            return false
        }
        return true
    }

    /// Judges the address a connection actually reached.
    public static func isAllowedResolvedIPAddress(_ rawIP: String, initialURL: URL) -> Bool {
        guard let initScheme = initialURL.scheme?.lowercased(),
            initScheme == "http" || initScheme == "https",
            let initRawHost = initialURL.host,
            let initHost = normalizeHostForScope(initRawHost),
            let ip = normalizeHostForScope(rawIP)
        else {
            return false
        }
        let initIsLoopback = isLoopbackHost(initHost)
        let ipv4Candidates = parseIPv4Candidates(ip)
        if !ipv4Candidates.isEmpty {
            return ipv4Candidates.allSatisfy { isAllowedIPv4($0, initIsLoopback: initIsLoopback) }
        }
        if let bytes = parseIPv6(ip) {
            return isAllowedIPv6(bytes, initIsLoopback: initIsLoopback)
        }
        return false
    }

    /// `isResolvedTargetAllowed`, with the lookup off the caller's thread.
    public static func isResolvedTargetAllowedAsync(initialURL: URL, candidateURL: URL?) async -> Bool {
        if let immediate = preflightResolvedTarget(initialURL: initialURL, candidateURL: candidateURL) {
            return immediate
        }
        guard let candidateURL else { return false }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(
                    returning: isResolvedTargetAllowed(initialURL: initialURL, candidateURL: candidateURL))
            }
        }
    }

    /// Judges the address as written and every address its name resolves to.
    public static func isResolvedTargetAllowed(initialURL: URL, candidateURL: URL?) -> Bool {
        if let immediate = preflightResolvedTarget(initialURL: initialURL, candidateURL: candidateURL) {
            return immediate
        }
        guard let candidateURL,
            let candidateRawHost = candidateURL.host,
            let candidateHost = normalizeHostForScope(candidateRawHost),
            let initRawHost = initialURL.host,
            let initHost = normalizeHostForScope(initRawHost)
        else { return false }
        let initIsLoopback = isLoopbackHost(initHost)

        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var resultList: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(candidateHost, nil, &hints, &resultList) == 0, let first = resultList else { return false }
        defer { freeaddrinfo(first) }

        var resolvedCount = 0
        var current: UnsafeMutablePointer<addrinfo>? = first
        while let info = current {
            if info.pointee.ai_family == AF_INET, let addrPtr = info.pointee.ai_addr {
                let ip = UInt32(
                    bigEndian: addrPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                        $0.pointee.sin_addr.s_addr
                    })
                resolvedCount += 1
                if !isAllowedIPv4(ip, initIsLoopback: initIsLoopback) { return false }
            } else if info.pointee.ai_family == AF_INET6, let addrPtr = info.pointee.ai_addr {
                var sin6 = addrPtr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
                let bytes = withUnsafeBytes(of: &sin6.sin6_addr) { Array($0) }
                resolvedCount += 1
                if !isAllowedIPv6(bytes, initIsLoopback: initIsLoopback) { return false }
            }
            current = info.pointee.ai_next
        }
        return resolvedCount > 0
    }

    private static func preflightResolvedTarget(initialURL: URL, candidateURL: URL?) -> Bool? {
        guard isTargetURLAllowed(initialURL: initialURL, candidateURL: candidateURL),
            let candidateURL,
            let candidateRawHost = candidateURL.host,
            let candidateHost = normalizeHostForScope(candidateRawHost),
            let initRawHost = initialURL.host,
            let initHost = normalizeHostForScope(initRawHost)
        else { return false }
        if !parseIPv4Candidates(candidateHost).isEmpty || parseIPv6(candidateHost) != nil { return true }
        if isLoopbackHost(initHost)
            && (candidateHost == "localhost" || candidateHost.hasSuffix(".localhost")
                || candidateHost == "localhost.localdomain")
        {
            return true
        }
        return nil
    }

    private static func isAllowedAddress(isLoopback: Bool, isPrivate: Bool, initIsLoopback: Bool) -> Bool {
        initIsLoopback ? !(isPrivate && !isLoopback) : !(isLoopback || isPrivate)
    }

    private static func isAllowedIPv4(_ ip: UInt32, initIsLoopback: Bool) -> Bool {
        isAllowedAddress(
            isLoopback: isLoopbackIPv4(ip), isPrivate: isLinkLocalOrPrivateIPv4(ip), initIsLoopback: initIsLoopback)
    }

    private static func isAllowedIPv6(_ bytes: [UInt8], initIsLoopback: Bool) -> Bool {
        isAllowedAddress(
            isLoopback: isLoopbackIPv6(bytes), isPrivate: isLinkLocalOrPrivateIPv6(bytes),
            initIsLoopback: initIsLoopback)
    }

    private static func isLoopbackHost(_ rawHost: String) -> Bool {
        guard let host = normalizeHostForScope(rawHost) else { return false }
        if host == "localhost" || host.hasSuffix(".localhost") || host == "localhost.localdomain" {
            return true
        }
        if parseIPv4Candidates(host).contains(where: isLoopbackIPv4) {
            return true
        }
        if let bytes = parseIPv6(host) {
            return isLoopbackIPv6(bytes)
        }
        return false
    }

    private static func isLinkLocalOrPrivateHost(_ rawHost: String) -> Bool {
        guard let host = normalizeHostForScope(rawHost) else { return true }
        if host.hasSuffix(".local") {
            return true
        }
        if parseIPv4Candidates(host).contains(where: isLinkLocalOrPrivateIPv4) {
            return true
        }
        if let bytes = parseIPv6(host) {
            return isLinkLocalOrPrivateIPv6(bytes)
        }
        return false
    }

    private static func normalizeHostForScope(_ raw: String) -> String? {
        var h = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if h.hasPrefix("[") && h.hasSuffix("]") && h.count >= 2 {
            h = String(h.dropFirst().dropLast())
        }
        if let pct = h.firstIndex(of: "%") {
            h = String(h[..<pct])
        }
        while h.hasSuffix(".") {
            h.removeLast()
        }
        return h.isEmpty ? nil : h
    }

    private static func parseIPv4Candidates(_ host: String) -> [UInt32] {
        var results: [UInt32] = []
        var addr = in_addr()
        if !host.isEmpty,
            host.utf8.allSatisfy({ b in
                (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x46) || (b >= 0x61 && b <= 0x66) || b == 0x58
                    || b == 0x78 || b == 0x2E
            }),
            inet_aton(host, &addr) == 1
        {
            results.append(UInt32(bigEndian: addr.s_addr))
        }
        if inet_pton(AF_INET, host, &addr) == 1 {
            let pton = UInt32(bigEndian: addr.s_addr)
            if !results.contains(pton) {
                results.append(pton)
            }
        }
        return results
    }

    private static func parseIPv6(_ host: String) -> [UInt8]? {
        var addr = in6_addr()
        guard inet_pton(AF_INET6, host, &addr) == 1 else { return nil }
        return withUnsafeBytes(of: &addr) { Array($0) }
    }

    private static func embeddedIPv4(from bytes: [UInt8]) -> UInt32? {
        guard bytes.count == 16 else { return nil }
        let isMapped = bytes[0..<10].allSatisfy { $0 == 0 } && bytes[10] == 0xFF && bytes[11] == 0xFF
        let isNAT64 =
            bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xFF && bytes[3] == 0x9B
            && bytes[4..<12].allSatisfy { $0 == 0 }
        guard isMapped || isNAT64 else { return nil }
        return (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
    }

    private static func isLoopbackIPv4(_ ip: UInt32) -> Bool {
        (ip & 0xFF00_0000) == 0x7F00_0000 || (ip & 0xFF00_0000) == 0x0000_0000
    }

    private static func isLoopbackIPv6(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 16 else { return false }
        if (bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1) || bytes.allSatisfy({ $0 == 0 }) { return true }
        return embeddedIPv4(from: bytes).map(isLoopbackIPv4) ?? false
    }

    private static func isLinkLocalOrPrivateIPv6(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 16 else { return true }
        if (bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80) || (bytes[0] & 0xFE) == 0xFC || bytes[0] == 0xFF {
            return true
        }
        return embeddedIPv4(from: bytes).map(isLinkLocalOrPrivateIPv4) ?? false
    }

    /// 0/8, 10/8, 100.64/10, 169.254/16, 172.16/12, 192.0.0/24, 192.168/16, 198.18/15, 224/4 + 240/4.
    private static let privateIPv4Ranges: [(mask: UInt32, network: UInt32)] = [
        (0xFF00_0000, 0x0000_0000), (0xFF00_0000, 0x0A00_0000), (0xFFC0_0000, 0x6440_0000),
        (0xFFFF_0000, 0xA9FE_0000), (0xFFF0_0000, 0xAC10_0000), (0xFFFF_FF00, 0xC000_0000),
        (0xFFFF_0000, 0xC0A8_0000), (0xFFFE_0000, 0xC612_0000), (0xE000_0000, 0xE000_0000),
    ]

    private static func isLinkLocalOrPrivateIPv4(_ ip: UInt32) -> Bool {
        privateIPv4Ranges.contains { (ip & $0.mask) == $0.network }
    }
}
