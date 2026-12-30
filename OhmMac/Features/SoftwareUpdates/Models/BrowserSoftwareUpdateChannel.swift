import Foundation

/// The release lines Ohm can follow, each with the feed and Sparkle channels
/// that carry it.
///
/// `name` is persisted: the chosen channel and the packaged default
/// (`OhmDefaultUpdateChannel`) are stored by it.
struct BrowserSoftwareUpdateChannel: Hashable, Identifiable, Sendable {
    // MARK: - Static Variables

    static let stable = BrowserSoftwareUpdateChannel(channel: .stable)
    static let nightly = BrowserSoftwareUpdateChannel(channel: .nightly)
    static let development = BrowserSoftwareUpdateChannel(channel: .development, appcastName: "appcast-development")

    /// Every channel, in the order the picker lists them.
    static let all: [BrowserSoftwareUpdateChannel] = [stable, nightly, development]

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

    private let appcastName: String?

    var id: String { name }

    var customFeedURL: URL? {
        let engine = BrowserEngineRegistration.current.implementationId.family
        guard let filename = appcastName ?? engine.mainAppcastName else { return nil }
        return ProductIdentity.updateFeedBase.map { $0.appending(path: "\(filename).xml") }
    }

    // MARK: - Initializers

    init?(_ channel: UpdateChannel) {
        guard let knownChannel = Self.all.first(where: { $0.channel == channel }) else { return nil }
        self = knownChannel
    }

    private init(channel: UpdateChannel, appcastName: String? = nil) {
        self.channel = channel
        self.appcastName = appcastName
    }

    // MARK: - Actions - Lookup

    static func named(_ name: String) -> BrowserSoftwareUpdateChannel? {
        all.first { $0.name == name }
    }

    // MARK: - Actions - Identity

    static func == (lhs: BrowserSoftwareUpdateChannel, rhs: BrowserSoftwareUpdateChannel) -> Bool {
        lhs.name == rhs.name
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(name)
    }
}
