import Foundation

/// The release lines Ohm can follow, each with the feed and Sparkle channels
/// that carry it.
///
/// `name` is persisted: the chosen channel and the packaged default
/// (`OhmDefaultUpdateChannel`) are stored by it.
struct BrowserSoftwareUpdateChannel: Hashable, Identifiable, Sendable {
    // MARK: - Static Variables

    static let stable = BrowserSoftwareUpdateChannel(
        channel: .stable, releaseChannel: .stable)
    static let nightly = BrowserSoftwareUpdateChannel(
        channel: .nightly,
        releaseChannel: .nightly)
    static let development = BrowserSoftwareUpdateChannel(
        channel: .development,
        releaseChannel: .development, appcastName: "appcast-development")
    static let experimental = BrowserSoftwareUpdateChannel(
        channel: .experimental,
        releaseChannel: .development, appcastName: "appcast-experimental")

    /// Every channel, in the order the picker lists them.
    static let all: [BrowserSoftwareUpdateChannel] = [stable, nightly, development, experimental]

    /// The channel this build was packaged for, or nil when it names none.
    static var bundled: BrowserSoftwareUpdateChannel? {
        named(Bundle.main.object(forInfoDictionaryKey: "OhmDefaultUpdateChannel") as? String ?? "")
    }

    // MARK: - Variables

    let channel: UpdateChannel

    var name: String { channel.name }
    var title: LocalizedStringResource { channel.title }
    var guidance: LocalizedStringResource { channel.guidance }

    /// The Sparkle channels whose items this channel accepts, beyond the
    /// default channel every item without one belongs to.
    var allowedSparkleChannels: Set<String> { channel.acceptsOwnTag ? [channel.name] : [] }

    /// The feed this channel has of its own, before the engine's suffix, or
    /// `nil` where the product's main feed carries it.
    let appcastName: String?

    /// The release line whose pages on the site list this channel's
    /// releases. Experimental builds are Development's, until they reach it.
    let releaseChannel: BrowserReleasePage.Channel

    var id: String { name }

    var customFeedURL: URL? {
        feedURL(for: BrowserEngineRegistration.current.implementationId.family)
    }

    // MARK: - Initializers

    init?(_ channel: UpdateChannel) {
        guard let knownChannel = Self.all.first(where: { $0.channel == channel }) else { return nil }
        self = knownChannel
    }

    private init(
        channel: UpdateChannel, releaseChannel: BrowserReleasePage.Channel, appcastName: String? = nil
    ) {
        self.channel = channel
        self.releaseChannel = releaseChannel
        self.appcastName = appcastName
    }

    // MARK: - Actions - Lookup

    static func named(_ name: String) -> BrowserSoftwareUpdateChannel? {
        all.first { $0.name == name }
    }

    /// Feeds follow the installed product composition. A WebKit preference
    /// inside the Chromium product keeps updating that same dual-engine app.
    func feedURL(for engine: BrowserEngineImplementation.Family) -> URL? {
        guard let filename = appcastName.map({ $0 + engine.appcastSuffix }) ?? engine.mainAppcastName else {
            return nil
        }
        return ProductIdentity.updateFeedBase.map { $0.appending(path: "\(filename).xml") }
    }

    // MARK: - Actions - Identity

    static func == (lhs: BrowserSoftwareUpdateChannel, rhs: BrowserSoftwareUpdateChannel) -> Bool {
        lhs.name == rhs.name
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(name)
    }
}
