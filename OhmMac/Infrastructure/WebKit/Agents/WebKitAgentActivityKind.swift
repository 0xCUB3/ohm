import Foundation
import OhmPageProbe

/// What a watched page's activity observer posted, as it spells it, and
/// how an agent watching the page keeps it.
struct WebKitAgentActivityKind: Decodable, Sendable {
    // MARK: - Static Variables

    /// A console message or an error.
    static let console = Self(name: "console") { message, activity in
        let level = message.level?.engineLevel ?? .log
        let text = PageDevToolsScript.truncateUTF8(message.text ?? "", maxBytes: WebKitPageAgents.maximumText)
        let now = Date()
        if level == .error, !text.isEmpty, activity.isDuplicateRecentError(text, at: now) {
            return
        }
        activity.consoleSequence += 1
        let sequence = activity.consoleSequence
        let isHydration = (message.isHydrationError ?? false) || PageDevToolsScript.isHydrationError(text)
        if isHydration {
            activity.hydrationSequences.insert(sequence)
        }
        if let stack = message.stack, !stack.isEmpty {
            activity.consoleStacks[sequence] = PageDevToolsScript.truncateUTF8(
                stack, maxBytes: WebKitPageAgents.maximumText)
        }
        let entry = PageConsoleMessage(
            sequence: sequence, level: level, text: text,
            source: message.source.map {
                PageDevToolsScript.truncateUTF8($0, maxBytes: WebKitPageAgents.maximumText)
            },
            line: max(0, message.line ?? 0), at: now)
        if let evicted = activity.console.append(entry) {
            activity.consoleDropped += 1
            activity.hydrationSequences.remove(evicted.sequence)
            activity.consoleStacks.removeValue(forKey: evicted.sequence)
        }
        if level == .error, !text.isEmpty {
            activity.recordRecentError(text, at: now)
        }
    }

    /// A resource, fetch, or XMLHttpRequest the page loaded.
    static let network = Self(name: "network") { message, activity in
        let urlString = PageDevToolsScript.truncateUTF8(message.url ?? "", maxBytes: WebKitPageAgents.maximumText)
        let rawMethod = (message.method ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let method = rawMethod.isEmpty ? "" : String(rawMethod.prefix(16))
        let resourceType = String((message.type ?? "").prefix(32))
        let status = max(0, message.status ?? 0)
        let failure = message.failure.flatMap { raw -> String? in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return PageDevToolsScript.truncateUTF8(trimmed, maxBytes: WebKitPageAgents.maximumText)
        }
        activity.networkSequence += 1
        let sequence = activity.networkSequence
        let isSameOrigin = message.isSameOrigin ?? activity.matchesPageOrigin(urlString)
        if isSameOrigin {
            activity.sameOriginNetworkSequences.insert(sequence)
        }
        let entry = PageNetworkRequest(
            sequence: sequence, url: urlString, method: method, resourceType: resourceType, status: status,
            mimeType: nil, requestHeaders: [], responseHeaders: [],
            started: started(at: message.start), duration: amount(message.duration),
            bytes: Int64(exactly: amount(message.bytes).rounded()) ?? 0, failure: failure)
        if let evicted = activity.network.append(entry) {
            activity.networkDropped += 1
            activity.sameOriginNetworkSequences.remove(evicted.sequence)
        }
    }

    /// A passive Web Vitals observation (LCP or CLS) from a loopback dev page.
    static let vital = Self(name: "vital") { message, activity in
        guard let name = message.vitalName, name == "LCP" || name == "CLS",
            let value = message.vitalValue, value.isFinite, value >= 0
        else { return }
        activity.webVitals[name] = value
    }

    static let all: [WebKitAgentActivityKind] = [console, network, vital]

    /// The latest time a page may give, in milliseconds since 1970, the last a script's own `Date` can hold.
    private static let latestStart = 8.64e15

    // MARK: - Variables

    let name: String
    private let keeping: @MainActor @Sendable (WebKitAgentActivityMessage, inout WebKitPageAgents.Activity) -> Void

    // MARK: - Initializers

    private init(
        name: String,
        keeping:
            @escaping @MainActor @Sendable (WebKitAgentActivityMessage, inout WebKitPageAgents.Activity) -> Void
    ) {
        self.name = name
        self.keeping = keeping
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let name = try container.decode(String.self)
        guard let kind = Self.all.first(where: { $0.name == name }) else {
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "The observer posts no activity \(name).")
        }
        self = kind
    }

    // MARK: - Actions - Numbers

    /// A length or size the page gave, or zero when it is no number, endless or negative.
    private static func amount(_ value: Double?) -> Double {
        value.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 0
    }

    /// The time the page gave in milliseconds since 1970, or now when there is no such time.
    private static func started(at milliseconds: Double?) -> Date {
        guard let milliseconds, (0...latestStart).contains(milliseconds) else { return Date() }
        return Date(timeIntervalSince1970: milliseconds / 1000)
    }

    // MARK: - Actions - Activity

    /// Keeps `message`, one of this kind, in the activity an agent
    /// watching the page keeps.
    @MainActor
    func keep(_ message: WebKitAgentActivityMessage, in activity: inout WebKitPageAgents.Activity) {
        keeping(message, &activity)
    }
}
