import Foundation

/// A time in the video a page plays, as a link says it.
struct OrbitAskVideoMoment: Equatable, Sendable {
    // MARK: - Static Variables

    private static let names: Set<String> = ["t", "start", "time_continue"]
    /// Sites whose watch pages take a time in their address.
    private static let hosts = ["youtube.com", "youtu.be", "vimeo.com", "twitch.tv", "dailymotion.com"]

    // MARK: - Variables

    /// The video's page, without a time.
    let page: URL
    let seconds: Int

    /// The link that opens the page at this time.
    var url: URL {
        page.appending(queryItems: [URLQueryItem(name: "t", value: "\(seconds)s")])
    }

    // MARK: - Initializers

    init(page: URL, seconds: Int) {
        self.page = Self.withoutTime(page)
        self.seconds = seconds
    }

    /// The moment `url` names, or nil when it names none.
    init?(url: URL) {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let fragment = url.fragment().flatMap { $0.hasPrefix("t=") ? String($0.dropFirst(2)) : nil }
        guard let spelled = items.first(where: { Self.names.contains($0.name) })?.value ?? fragment,
            let seconds = Self.seconds(spelled)
        else { return nil }
        self.init(page: url, seconds: seconds)
    }

    // MARK: - Actions

    /// The video page the times in a reply are about: the one its own links
    /// give times for, or the page the person asked about.
    static func page(in reply: String, attached: String?) -> URL? {
        for match in reply.matches(of: /https?:\/\/[^\s)>\]"']+/) {
            if let url = URL(string: String(match.output)), let moment = OrbitAskVideoMoment(url: url) {
                return moment.page
            }
        }
        guard let attached, let url = URL(string: attached), let host = url.host()?.lowercased(),
            hosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }), url.path().count > 1
        else { return nil }
        return withoutTime(url)
    }

    private static func withoutTime(_ url: URL) -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        let kept = parts.queryItems?.filter { !names.contains($0.name) } ?? []
        parts.queryItems = kept.isEmpty ? nil : kept
        if parts.fragment?.hasPrefix("t=") == true { parts.fragment = nil }
        return parts.url ?? url
    }

    /// `1501`, `1501s` or `25m1s` in seconds.
    private static func seconds(_ text: String) -> Int? {
        if let plain = Int(text) { return plain >= 0 ? plain : nil }
        guard let match = text.wholeMatch(of: /(?:(\d{1,3})h)?(?:(\d{1,4})m)?(?:(\d{1,6})s)?/), !text.isEmpty else {
            return nil
        }
        return [match.1, match.2, match.3].map { $0.flatMap { Int($0) } ?? 0 }.reduce(0) { $0 * 60 + $1 }
    }
}
