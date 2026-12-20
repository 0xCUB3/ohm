import Darwin
import Foundation
import Synchronization

/// Extraction strategy for a zero-token deterministic Watch probe.
public enum WatchExtractionKind: Sendable, Equatable, Codable {
    case httpJSON(keyPath: String)
    case httpHTML(pattern: String)
    case domExtract(selector: String?)
}

/// Typed value classification for normalized Watch observations.
public enum WatchValueKind: String, Sendable, Equatable, Codable {
    case number
    case `enum`
    case text
    case itemset
    case exists
}

/// Normalized deterministic observation extracted from a watched target.
public struct WatchObservation: Sendable, Equatable, Codable {
    public let kind: WatchValueKind
    public let rawValue: String
    public let normalized: String
    public let numericValue: Double?
    public let items: [String]

    public init(
        kind: WatchValueKind,
        rawValue: String,
        normalized: String,
        numericValue: Double? = nil,
        items: [String] = []
    ) {
        self.kind = kind
        self.rawValue = rawValue
        self.normalized = normalized
        self.numericValue = numericValue
        self.items = items
    }

    public static func from(rawValue: String, kind: WatchValueKind) -> WatchObservation? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .number:
            guard let numStr = WatchProbe.extractNumberString(from: trimmed),
                let num = Double(numStr)
            else { return nil }
            guard num.isFinite else {
                return WatchObservation(kind: .text, rawValue: trimmed, normalized: numStr, numericValue: nil)
            }
            if num.truncatingRemainder(dividingBy: 1) == 0 {
                if let intVal = Int64(exactly: num) {
                    return WatchObservation(
                        kind: .number, rawValue: trimmed, normalized: String(intVal), numericValue: num)
                }
                let decimalString = Decimal(string: numStr)?.description ?? numStr
                return WatchObservation(kind: .text, rawValue: trimmed, normalized: decimalString, numericValue: num)
            }
            if abs(num) > Double(Int64.max) {
                let decimalString = Decimal(string: numStr)?.description ?? numStr
                return WatchObservation(kind: .text, rawValue: trimmed, normalized: decimalString, numericValue: num)
            }
            let formatted = String(format: "%.4f", num).replacingOccurrences(
                of: #"0+$"#, with: "", options: .regularExpression
            )
            .replacingOccurrences(of: #"\.$"#, with: "", options: .regularExpression)
            return WatchObservation(kind: .number, rawValue: trimmed, normalized: formatted, numericValue: num)
        case .enum:
            guard !trimmed.isEmpty else { return nil }
            let norm = trimmed.lowercased()
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: "_")
            return WatchObservation(kind: .enum, rawValue: trimmed, normalized: norm)
        case .text:
            guard !trimmed.isEmpty else { return nil }
            let norm = trimmed.components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            return WatchObservation(kind: .text, rawValue: trimmed, normalized: norm)
        case .itemset:
            let parts = trimmed.split(whereSeparator: { $0 == "," || $0 == "\n" || $0 == "|" })
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let uniqueSorted = Array(Set(parts)).sorted()
            guard !uniqueSorted.isEmpty else { return nil }
            return WatchObservation(
                kind: .itemset,
                rawValue: trimmed,
                normalized: uniqueSorted.joined(separator: " | "),
                items: uniqueSorted
            )
        case .exists:
            let lower = trimmed.lowercased()
            let present = !(trimmed.isEmpty || lower == "false" || lower == "0" || lower == "no" || lower == "null")
            return WatchObservation(kind: .exists, rawValue: trimmed, normalized: present ? "true" : "false")
        }
    }
}

/// Optional deterministic alert threshold evaluated against a `WatchObservation`.
public enum WatchThreshold: Sendable, Equatable, Codable {
    case lessThan(Double)
    case lessThanOrEqual(Double)
    case greaterThan(Double)
    case greaterThanOrEqual(Double)
    case equals(String)
    case contains(String)
    case exists(Bool)

    public func matches(_ observation: WatchObservation) -> Bool {
        switch self {
        case .lessThan(let limit):
            guard let value = observation.numericValue else { return false }
            return value < limit
        case .lessThanOrEqual(let limit):
            guard let value = observation.numericValue else { return false }
            return value <= limit
        case .greaterThan(let limit):
            guard let value = observation.numericValue else { return false }
            return value > limit
        case .greaterThanOrEqual(let limit):
            guard let value = observation.numericValue else { return false }
            return value >= limit
        case .equals(let expected):
            return observation.normalized.caseInsensitiveCompare(
                expected.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
        case .contains(let needle):
            return observation.normalized.localizedCaseInsensitiveContains(needle)
        case .exists(let expected):
            return (observation.normalized == "true") == expected
        }
    }
}

/// Configuration for a zero-token deterministic Watch probe.
public struct WatchRule: Sendable, Equatable, Codable, Identifiable {
    public let id: UUID
    public let url: URL
    public let extraction: WatchExtractionKind
    public let valueKind: WatchValueKind
    public let threshold: WatchThreshold?

    public init(
        id: UUID = UUID(),
        url: URL,
        extraction: WatchExtractionKind,
        valueKind: WatchValueKind,
        threshold: WatchThreshold? = nil
    ) {
        self.id = id
        self.url = url
        self.extraction = extraction
        self.valueKind = valueKind
        self.threshold = threshold
    }
}

/// Result of a Watch probe evaluation.
public enum WatchOutcome: Sendable, Equatable, Codable {
    case unchanged(WatchObservation)
    case changed(previous: WatchObservation?, current: WatchObservation)
    case threshold(WatchObservation)
    case needsSignin(reason: String)
    case blocked(statusCode: Int?)
    case broken(reason: String)
    case offline(reason: String)
}

/// HTTP response payload passed to `WatchProbe` (from `URLSession` or a deterministic mock).
public struct WatchHTTPResponse: Sendable, Equatable {
    public let statusCode: Int
    public let finalURL: URL
    public let body: Data

    public init(statusCode: Int, finalURL: URL, body: Data) {
        self.statusCode = statusCode
        self.finalURL = finalURL
        self.body = body
    }
}

/// DOM extraction payload returned by a `PageProbe` closure without invoking an LLM.
public struct WatchDOMSnapshot: Sendable, Equatable {
    public let finalURL: URL
    public let extractedText: String?
    public let hasPasswordForm: Bool

    public init(finalURL: URL, extractedText: String?, hasPasswordForm: Bool = false) {
        self.finalURL = finalURL
        self.extractedText = extractedText
        self.hasPasswordForm = hasPasswordForm
    }
}

/// Tracks 3-sample creation stability and 2-probe change debounce for a `WatchRule`.
public struct WatchProbeState: Sendable, Equatable, Codable {
    public var baseline: WatchObservation?
    public var creationSamples: [WatchObservation] = []
    public var isStable: Bool = false
    public var pendingChange: WatchObservation?
    public var consecutiveChangeCount: Int = 0

    public init(
        baseline: WatchObservation? = nil,
        creationSamples: [WatchObservation] = [],
        isStable: Bool = false,
        pendingChange: WatchObservation? = nil,
        consecutiveChangeCount: Int = 0
    ) {
        self.baseline = baseline
        self.creationSamples = creationSamples
        self.isStable = isStable
        self.pendingChange = pendingChange
        self.consecutiveChangeCount = consecutiveChangeCount
    }

    /// Requires 3 consistent samples at creation before marking the watch rule stable.
    @discardableResult
    public mutating func recordCreationSample(_ observation: WatchObservation) -> Bool {
        creationSamples.append(observation)
        if creationSamples.count > 3 {
            creationSamples.removeFirst(creationSamples.count - 3)
        }
        guard creationSamples.count == 3 else {
            isStable = false
            return false
        }
        let first = creationSamples[0]
        let allEqual = creationSamples.allSatisfy { $0.normalized == first.normalized }
        isStable = allEqual
        if allEqual {
            baseline = first
            pendingChange = nil
            consecutiveChangeCount = 0
        }
        return allEqual
    }

    /// Applies 2-probe change debounce so single-probe glitches never trigger false alerts.
    public mutating func applyObservation(_ current: WatchObservation, threshold: WatchThreshold? = nil) -> WatchOutcome
    {
        guard let currentBaseline = baseline else {
            baseline = current
            pendingChange = nil
            consecutiveChangeCount = 0
            if let threshold, threshold.matches(current) {
                return .threshold(current)
            }
            return .unchanged(current)
        }

        if current.normalized == currentBaseline.normalized {
            pendingChange = nil
            consecutiveChangeCount = 0
            return .unchanged(current)
        }

        if pendingChange?.normalized == current.normalized {
            consecutiveChangeCount += 1
        } else {
            pendingChange = current
            consecutiveChangeCount = 1
        }

        guard consecutiveChangeCount >= 2 else {
            return .unchanged(currentBaseline)
        }

        let previous = currentBaseline
        baseline = current
        pendingChange = nil
        consecutiveChangeCount = 0

        if let threshold, threshold.matches(current) {
            return .threshold(current)
        }
        return .changed(previous: previous, current: current)
    }
}

/// Zero-token deterministic Watch probe engine supporting HTTP JSON, HTTP HTML, and DOM probes.
public final class WatchProbe: Sendable {
    public typealias HTTPFetcher = @Sendable (URL) async throws -> WatchHTTPResponse
    public typealias DOMExtractor = @Sendable (URL, String?) async throws -> WatchDOMSnapshot

    private let httpFetcher: HTTPFetcher
    private let domExtractor: DOMExtractor?

    public init(
        httpFetcher: @escaping HTTPFetcher = WatchProbe.defaultHTTPFetcher,
        domExtractor: DOMExtractor? = nil
    ) {
        self.httpFetcher = httpFetcher
        self.domExtractor = domExtractor
    }

    public static let maxResponseBodyBytes = 2 * 1024 * 1024

    public static func defaultHTTPFetcher(url: URL) async throws -> WatchHTTPResponse {
        guard await isResolvedTargetAllowedAsync(initialURL: url, candidateURL: url) else {
            throw URLError(.unsupportedURL)
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15

        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData

        let delegate = WatchHTTPDelegate(initialURL: url, maxBytes: maxResponseBodyBytes)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.setContinuation(continuation)
                let task = session.dataTask(with: request)
                delegate.setTask(task)
                task.resume()
            }
        } onCancel: {
            delegate.cancel()
        }
    }

    public static func isTargetURLAllowed(initialURL: URL, candidateURL: URL?) -> Bool {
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
            // Allow loopback-to-loopback (or public) when explicitly watching loopback; always block link-local / RFC1918.
            if isLinkLocalOrPrivateHost(normalizedHost) && !isLoopbackHost(normalizedHost) {
                return false
            }
            return true
        }

        // Non-loopback watch URL: block loopback, link-local, and private RFC1918 targets.
        if isLoopbackHost(normalizedHost) || isLinkLocalOrPrivateHost(normalizedHost) {
            return false
        }
        return true
    }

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

    public static func isResolvedTargetAllowedAsync(initialURL: URL, candidateURL: URL?) async -> Bool {
        guard isTargetURLAllowed(initialURL: initialURL, candidateURL: candidateURL),
            let candidateURL,
            let candidateRawHost = candidateURL.host,
            let candidateHost = normalizeHostForScope(candidateRawHost),
            let initRawHost = initialURL.host,
            let initHost = normalizeHostForScope(initRawHost)
        else {
            return false
        }

        if !parseIPv4Candidates(candidateHost).isEmpty || parseIPv6(candidateHost) != nil {
            return true
        }
        if isLoopbackHost(initHost)
            && (candidateHost == "localhost" || candidateHost.hasSuffix(".localhost")
                || candidateHost == "localhost.localdomain")
        {
            return true
        }

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(
                    returning: isResolvedTargetAllowed(initialURL: initialURL, candidateURL: candidateURL))
            }
        }
    }

    public static func isResolvedTargetAllowed(initialURL: URL, candidateURL: URL?) -> Bool {
        guard isTargetURLAllowed(initialURL: initialURL, candidateURL: candidateURL),
            let candidateURL,
            let candidateRawHost = candidateURL.host,
            let candidateHost = normalizeHostForScope(candidateRawHost),
            let initRawHost = initialURL.host,
            let initHost = normalizeHostForScope(initRawHost)
        else {
            return false
        }

        let initIsLoopback = isLoopbackHost(initHost)
        if !parseIPv4Candidates(candidateHost).isEmpty || parseIPv6(candidateHost) != nil {
            return true
        }
        if initIsLoopback
            && (candidateHost == "localhost" || candidateHost.hasSuffix(".localhost")
                || candidateHost == "localhost.localdomain")
        {
            return true
        }

        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM

        var resultList: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(candidateHost, nil, &hints, &resultList) == 0,
            let first = resultList
        else {
            return false
        }
        defer { freeaddrinfo(first) }

        var resolvedCount = 0
        var current: UnsafeMutablePointer<addrinfo>? = first
        while let info = current {
            if info.pointee.ai_family == AF_INET, let addrPtr = info.pointee.ai_addr {
                let sin = addrPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                let ip = UInt32(bigEndian: sin.sin_addr.s_addr)
                resolvedCount += 1
                if !isAllowedIPv4(ip, initIsLoopback: initIsLoopback) {
                    return false
                }
            } else if info.pointee.ai_family == AF_INET6, let addrPtr = info.pointee.ai_addr {
                var sin6 = addrPtr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
                let bytes = withUnsafeBytes(of: &sin6.sin6_addr) { Array($0) }
                resolvedCount += 1
                if !isAllowedIPv6(bytes, initIsLoopback: initIsLoopback) {
                    return false
                }
            }
            current = info.pointee.ai_next
        }
        return resolvedCount > 0
    }

    private static func isAllowedIPv4(_ ip: UInt32, initIsLoopback: Bool) -> Bool {
        let isLoopback = isLoopbackIPv4(ip)
        let isPrivate = isLinkLocalOrPrivateIPv4(ip)
        if initIsLoopback {
            return !(isPrivate && !isLoopback)
        }
        return !(isLoopback || isPrivate)
    }

    private static func isAllowedIPv6(_ bytes: [UInt8], initIsLoopback: Bool) -> Bool {
        let isLoopback = isLoopbackIPv6(bytes)
        let isPrivate = isLinkLocalOrPrivateIPv6(bytes)
        if initIsLoopback {
            return !(isPrivate && !isLoopback)
        }
        return !(isLoopback || isPrivate)
    }

    public static func isLoopbackHost(_ rawHost: String) -> Bool {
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

    public static func isLinkLocalOrPrivateHost(_ rawHost: String) -> Bool {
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

    private static func ipv4FromMappedIPv6(_ bytes: [UInt8]) -> UInt32? {
        guard bytes.count == 16,
            bytes[0..<10].allSatisfy({ $0 == 0 }),
            bytes[10] == 0xFF,
            bytes[11] == 0xFF
        else {
            return nil
        }
        return (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
    }

    private static func ipv4FromNAT64IPv6(_ bytes: [UInt8]) -> UInt32? {
        guard bytes.count == 16,
            bytes[0] == 0x00, bytes[1] == 0x64, bytes[2] == 0xFF, bytes[3] == 0x9B,
            bytes[4..<12].allSatisfy({ $0 == 0 })
        else {
            return nil
        }
        return (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
    }

    private static func isLoopbackIPv4(_ ip: UInt32) -> Bool {
        (ip & 0xFF00_0000) == 0x7F00_0000 || (ip & 0xFF00_0000) == 0x0000_0000
    }

    private static func isLoopbackIPv6(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 16 else { return false }
        let isLoopbackV6 = bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1
        let isUnspecifiedV6 = bytes.allSatisfy({ $0 == 0 })
        if isLoopbackV6 || isUnspecifiedV6 { return true }
        if let mappedV4 = ipv4FromMappedIPv6(bytes) {
            return isLoopbackIPv4(mappedV4)
        }
        if let nat64V4 = ipv4FromNAT64IPv6(bytes) {
            return isLoopbackIPv4(nat64V4)
        }
        return false
    }

    private static func isLinkLocalOrPrivateIPv6(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 16 else { return true }
        let isLinkLocal = bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80
        let isUniqueLocal = (bytes[0] & 0xFE) == 0xFC
        let isMulticast = bytes[0] == 0xFF
        if isLinkLocal || isUniqueLocal || isMulticast { return true }
        if let mappedV4 = ipv4FromMappedIPv6(bytes) {
            return isLinkLocalOrPrivateIPv4(mappedV4)
        }
        if let nat64V4 = ipv4FromNAT64IPv6(bytes) {
            return isLinkLocalOrPrivateIPv4(nat64V4)
        }
        return false
    }

    private static func isLinkLocalOrPrivateIPv4(_ ip: UInt32) -> Bool {
        // 0.0.0.0/8 ("this" network)
        if (ip & 0xFF00_0000) == 0x0000_0000 { return true }
        // 10.0.0.0/8
        if (ip & 0xFF00_0000) == 0x0A00_0000 { return true }
        // 100.64.0.0/10 (CGNAT)
        if (ip & 0xFFC0_0000) == 0x6440_0000 { return true }
        // 169.254.0.0/16 (link-local)
        if (ip & 0xFFFF_0000) == 0xA9FE_0000 { return true }
        // 172.16.0.0/12
        if (ip & 0xFFF0_0000) == 0xAC10_0000 { return true }
        // 192.0.0.0/24 (IETF protocol assignments)
        if (ip & 0xFFFF_FF00) == 0xC000_0000 { return true }
        // 192.168.0.0/16
        if (ip & 0xFFFF_0000) == 0xC0A8_0000 { return true }
        // 198.18.0.0/15 (benchmarking)
        if (ip & 0xFFFE_0000) == 0xC612_0000 { return true }
        // 224.0.0.0/4 (multicast) & 240.0.0.0/4 (reserved)
        if (ip & 0xE000_0000) == 0xE000_0000 { return true }
        return false
    }

    public func probe(
        rule: WatchRule,
        state: inout WatchProbeState
    ) async -> WatchOutcome {
        switch rule.extraction {
        case .httpJSON(let keyPath):
            let response: WatchHTTPResponse
            do {
                response = try await httpFetcher(rule.url)
            } catch {
                return classifyNetworkError(error)
            }
            if let authOrBlock = classifyHTTPStatusAndAuth(response: response, requestedURL: rule.url, htmlText: nil) {
                return authOrBlock
            }
            guard let raw = extractJSONValue(from: response.body, keyPath: keyPath) else {
                return .broken(reason: "Missing JSON key path '\(keyPath)'")
            }
            guard let obs = WatchObservation.from(rawValue: raw, kind: rule.valueKind) else {
                return .broken(reason: "Unable to normalize '\(raw)' as \(rule.valueKind.rawValue)")
            }
            return state.applyObservation(obs, threshold: rule.threshold)

        case .httpHTML(let pattern):
            let response: WatchHTTPResponse
            do {
                response = try await httpFetcher(rule.url)
            } catch {
                return classifyNetworkError(error)
            }
            let html = String(decoding: response.body, as: UTF8.self)
            if let statusOrRedirect = classifyHTTPStatusAndAuth(
                response: response,
                requestedURL: rule.url,
                htmlText: nil
            ) {
                return statusOrRedirect
            }
            let matched = extractHTMLMatch(from: html, pattern: pattern)
            let raw: String?
            if let matched {
                raw = matched
            } else if rule.valueKind == .exists && !looksLikeLoginHTML(html) {
                raw = "false"
            } else {
                raw = nil
            }
            guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                if looksLikeLoginHTML(html) {
                    return .needsSignin(reason: "Login form detected and target extraction failed")
                }
                return .broken(reason: "HTML pattern '\(pattern)' matched nothing")
            }
            guard let obs = WatchObservation.from(rawValue: raw, kind: rule.valueKind) else {
                return .broken(reason: "Unable to normalize '\(raw)' as \(rule.valueKind.rawValue)")
            }
            return state.applyObservation(obs, threshold: rule.threshold)

        case .domExtract(let selector):
            guard let domExtractor else {
                return .broken(reason: "No DOM extractor configured")
            }
            let snapshot: WatchDOMSnapshot
            do {
                snapshot = try await domExtractor(rule.url, selector)
            } catch {
                return classifyNetworkError(error)
            }
            if isLoginRedirect(requested: rule.url, final: snapshot.finalURL) {
                return .needsSignin(reason: "Redirected to sign-in page")
            }
            let trimmedText = snapshot.extractedText?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let raw = trimmedText, !raw.isEmpty else {
                if snapshot.hasPasswordForm {
                    return .needsSignin(reason: "Password form detected")
                }
                if rule.valueKind == .exists {
                    let obs = WatchObservation(kind: .exists, rawValue: "false", normalized: "false")
                    return state.applyObservation(obs, threshold: rule.threshold)
                }
                return .broken(reason: "DOM selector '\(selector ?? "document")' returned empty content")
            }
            guard let obs = WatchObservation.from(rawValue: raw, kind: rule.valueKind) else {
                return .broken(reason: "Unable to normalize '\(raw)' as \(rule.valueKind.rawValue)")
            }
            return state.applyObservation(obs, threshold: rule.threshold)
        }
    }

    // MARK: - Deterministic Extractors & Classifiers

    public func classifyHTTPStatusAndAuth(
        response: WatchHTTPResponse,
        requestedURL: URL,
        htmlText: String?,
        extractionSucceeded: Bool = false
    ) -> WatchOutcome? {
        if response.statusCode == 401 || response.statusCode == 403 {
            return .needsSignin(reason: "HTTP \(response.statusCode)")
        }
        if response.statusCode == 429 {
            return .blocked(statusCode: 429)
        }
        if response.statusCode >= 500 || response.statusCode == 404 || response.statusCode == 410 {
            return .broken(reason: "HTTP \(response.statusCode)")
        }
        if isLoginRedirect(requested: requestedURL, final: response.finalURL) {
            return .needsSignin(reason: "Redirected to \(response.finalURL.path)")
        }
        if !extractionSucceeded, let htmlText, looksLikeLoginHTML(htmlText) {
            return .needsSignin(reason: "Login form detected")
        }
        return nil
    }

    public func isLoginRedirect(requested: URL, final: URL) -> Bool {
        let reqPath = requested.path.lowercased()
        let finalPath = final.path.lowercased()
        let finalHost = (final.host ?? "").lowercased()
        let authTokens = ["/login", "/signin", "/sign-in", "/auth", "/sso", "/oauth"]
        let finalLooksLikeLogin =
            authTokens.contains { token in
                finalPath == token || finalPath.hasPrefix(token + "/") || finalPath.hasSuffix(token)
            } || finalHost.hasPrefix("login.") || finalHost.hasPrefix("accounts.")
        let requestedWasLogin = authTokens.contains { token in
            reqPath == token || reqPath.hasPrefix(token + "/") || reqPath.hasSuffix(token)
        }
        return finalLooksLikeLogin && !requestedWasLogin && final.absoluteString != requested.absoluteString
    }

    public func containsPasswordForm(_ html: String) -> Bool {
        let pattern = #"<input\b[^>]*type\s*=\s*["']?password["']?"#
        return html.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    public func looksLikeLoginHTML(_ html: String) -> Bool {
        if containsPasswordForm(html) { return true }
        let promptPattern =
            #"(?i)(?:sign\s*in|log\s*in)\s+to\s+(?:continue|your\s+account)|enter\s+your\s+password|authentication\s+required"#
        return html.range(of: promptPattern, options: .regularExpression) != nil
    }

    public func extractJSONValue(from data: Data, keyPath: String) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data, options: []) else {
            return nil
        }
        var current: Any = root
        for segment in keyPath.split(separator: ".").map(String.init) {
            if let dict = current as? [String: Any], let next = dict[segment] {
                current = next
            } else if let array = current as? [Any], let index = Int(segment), array.indices.contains(index) {
                current = array[index]
            } else {
                return nil
            }
        }
        if current is NSNull { return nil }
        if let s = current as? String { return s }
        if let b = current as? Bool { return b ? "true" : "false" }
        if let n = current as? NSNumber { return n.stringValue }
        if let arr = current as? [Any] {
            return arr.map { String(describing: $0) }.joined(separator: ", ")
        }
        return String(describing: current)
    }

    public func extractHTMLValue(from html: String, pattern: String, valueKind: WatchValueKind) -> String? {
        if let matched = extractHTMLMatch(from: html, pattern: pattern) {
            return matched
        }
        return valueKind == .exists ? "false" : nil
    }

    private func extractHTMLMatch(from html: String, pattern: String) -> String? {
        // 1. Simple `#id` selector
        if pattern.hasPrefix("#") {
            let id = NSRegularExpression.escapedPattern(for: String(pattern.dropFirst()))
            let regex = "<([a-zA-Z0-9]+)\\b[^>]*id\\s*=\\s*[\"']\(id)[\"'][^>]*>(.*?)</\\1>"
            if let match = firstCapture(in: html, pattern: regex, group: 2) {
                return stripHTMLTags(match)
            }
            return nil
        }
        // 2. Simple `.class` selector
        if pattern.hasPrefix(".") {
            let cls = NSRegularExpression.escapedPattern(for: String(pattern.dropFirst()))
            let regex = "<([a-zA-Z0-9]+)\\b[^>]*class\\s*=\\s*[\"'][^\"']*\\b\(cls)\\b[^\"']*[\"'][^>]*>(.*?)</\\1>"
            if let match = firstCapture(in: html, pattern: regex, group: 2) {
                return stripHTMLTags(match)
            }
            return nil
        }
        // 3. Regex with optional capture group 1 (falls back to group 0)
        if let regex = try? NSRegularExpression(
            pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
            let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html))
        {
            let groupIndex = match.numberOfRanges > 1 ? 1 : 0
            if let range = Range(match.range(at: groupIndex), in: html) {
                return stripHTMLTags(String(html[range]))
            }
        }
        return nil
    }

    public static func extractNumber(from text: String) -> Double? {
        guard let numStr = extractNumberString(from: text),
            let val = Double(numStr)
        else {
            return nil
        }
        return val
    }

    public static func extractNumberString(from text: String) -> String? {
        let cleaned = text.replacingOccurrences(of: ",", with: "")
        guard let range = cleaned.range(of: #"-?\d+(?:\.\d+)?"#, options: .regularExpression) else {
            return nil
        }
        return String(cleaned[range])
    }

    private func firstCapture(in text: String, pattern: String, group: Int) -> String? {
        guard
            let regex = try? NSRegularExpression(
                pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
            let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
            group < match.numberOfRanges,
            let range = Range(match.range(at: group), in: text)
        else {
            return nil
        }
        return String(text[range])
    }

    private func stripHTMLTags(_ raw: String) -> String {
        raw.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private func classifyNetworkError(_ error: Error) -> WatchOutcome {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
                .dnsLookupFailed, .timedOut:
                return .offline(reason: urlError.localizedDescription)
            default:
                return .broken(reason: urlError.localizedDescription)
            }
        }
        return .broken(reason: error.localizedDescription)
    }
}

private final class WatchHTTPDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private struct State {
        var data = Data()
        var response: HTTPURLResponse?
        var continuation: CheckedContinuation<WatchHTTPResponse, Error>?
        var task: URLSessionDataTask?
        var overrideError: Error?
    }

    private let initialURL: URL
    private let maxBytes: Int
    private let state = Mutex(State())

    init(initialURL: URL, maxBytes: Int) {
        self.initialURL = initialURL
        self.maxBytes = maxBytes
    }

    func setContinuation(_ continuation: CheckedContinuation<WatchHTTPResponse, Error>) {
        state.withLock { $0.continuation = continuation }
    }

    func setTask(_ task: URLSessionDataTask) {
        state.withLock { $0.task = task }
    }

    func cancel() {
        let task = state.withLock { s -> URLSessionDataTask? in
            if s.overrideError == nil {
                s.overrideError = CancellationError()
            }
            return s.task
        }
        task?.cancel()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard WatchProbe.isResolvedTargetAllowed(initialURL: initialURL, candidateURL: request.url) else {
            state.withLock { $0.overrideError = URLError(.noPermissionsToReadFile) }
            completionHandler(nil)
            task.cancel()
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            state.withLock { $0.overrideError = URLError(.badServerResponse) }
            completionHandler(.cancel)
            return
        }
        if http.expectedContentLength > Int64(maxBytes) {
            state.withLock { $0.overrideError = URLError(.dataLengthExceedsMaximum) }
            completionHandler(.cancel)
            return
        }
        state.withLock { $0.response = http }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        let shouldCancel = state.withLock { s -> Bool in
            if s.overrideError != nil {
                return true
            }
            if s.data.count + chunk.count > maxBytes {
                s.overrideError = URLError(.dataLengthExceedsMaximum)
                s.data.removeAll(keepingCapacity: false)
                return true
            }
            s.data.append(chunk)
            return false
        }
        if shouldCancel {
            dataTask.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        for transaction in metrics.transactionMetrics {
            // Only validate direct network loads; proxies resolve DNS themselves and local cache hits have no peer IP.
            guard transaction.resourceFetchType == .networkLoad, !transaction.isProxyConnection else {
                continue
            }
            guard let remoteAddress = transaction.remoteAddress, !remoteAddress.isEmpty,
                WatchProbe.isAllowedResolvedIPAddress(remoteAddress, initialURL: initialURL)
            else {
                state.withLock {
                    $0.overrideError = URLError(.noPermissionsToReadFile)
                    $0.data.removeAll(keepingCapacity: false)
                }
                task.cancel()
                return
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (continuation, outcome) = state.withLock {
            s -> (CheckedContinuation<WatchHTTPResponse, Error>?, Result<WatchHTTPResponse, Error>) in
            let cont = s.continuation
            s.continuation = nil
            let result: Result<WatchHTTPResponse, Error>
            if let overrideError = s.overrideError {
                result = .failure(overrideError)
            } else if let error {
                result = .failure(error)
            } else if let http = s.response {
                result = .success(
                    WatchHTTPResponse(
                        statusCode: http.statusCode,
                        finalURL: http.url ?? initialURL,
                        body: s.data
                    ))
            } else {
                result = .failure(URLError(.badServerResponse))
            }
            return (cont, result)
        }
        continuation?.resume(with: outcome)
    }
}
