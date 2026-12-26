import Foundation

/// A page's media and what is said around one moment of its main one.
public struct PageMediaMoment: Codable, Sendable, Hashable {
    // MARK: - Types

    /// Which moment to read, and how much of what is said around it.
    public struct Request: Sendable, Hashable {
        /// Seconds into the media, or nil for where it is now.
        public let around: Double?
        /// How many seconds to read, half of them before the moment.
        public let window: Double
        public let language: String?
        public let maxChars: Int

        /// Keeps each value within what one short answer holds.
        public init(around: Double? = nil, window: Double? = nil, language: String? = nil, maxChars: Int? = nil) {
            self.around = around.map { min(max($0, 0), 1_000_000_000) }
            self.window = min(max(window ?? 60, 10), 600)
            self.language = language
            self.maxChars = min(max(maxChars ?? 6_000, 500), 24_000)
        }
    }

    /// Whether the answer has what is said, or why it doesn't.
    public enum TranscriptStatus: String, Codable, Sendable {
        case available
        case nothingSaidHere
        /// The media lists captions, but the page hands out none of their text.
        case unreadable
        case noCaptionTracks
        case noMedia
    }

    // MARK: - Variables

    public let url: String
    public let title: String
    /// The main media first.
    public let media: [PageMediaItem]
    /// The moment read around, in seconds.
    public let around: Double
    public let transcriptStatus: TranscriptStatus
    public let language: String?
    public let cues: [PageTranscript.Cue]
    /// Whether what is said farthest from the moment was left out.
    public let isTruncated: Bool

    /// Whether the main media has a picture to look at.
    public var hasVideo: Bool { media.first?.kind == "video" }

    // MARK: - Initializers

    public init(
        url: String, title: String, media: [PageMediaItem], around: Double, transcriptStatus: TranscriptStatus,
        language: String?, cues: [PageTranscript.Cue], isTruncated: Bool
    ) {
        self.url = url
        self.title = title
        self.media = media
        self.around = around
        self.transcriptStatus = transcriptStatus
        self.language = language
        self.cues = cues
        self.isTruncated = isTruncated
    }

    /// The answer of `PageMediaScript.momentScript`, or nil when the page gave none that can be trusted.
    public init?(decoding raw: Any?) {
        guard let raw, JSONSerialization.isValidJSONObject(raw),
            let data = try? JSONSerialization.data(withJSONObject: raw),
            let value = try? JSONDecoder().decode(Self.self, from: data)
        else { return nil }
        self = value
    }

    // MARK: - Actions

    public func redacting(_ transform: (String) -> String) -> Self {
        Self(
            url: url, title: transform(title), media: media.map { $0.redacting(transform) }, around: around,
            transcriptStatus: transcriptStatus, language: language,
            cues: cues.map { PageTranscript.Cue(at: $0.at, text: transform($0.text)) },
            isTruncated: isTruncated)
    }
}
