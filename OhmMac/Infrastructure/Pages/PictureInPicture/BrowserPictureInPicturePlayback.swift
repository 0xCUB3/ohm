import Foundation
import Observation

/// Where the floated video is, as its engine reports it to the system
/// presenter: whether it plays, where it stands and at what rate, and how long
/// it runs, or that it is live and has no end. The player's controls draw it
/// and ask to move within it.
@MainActor
@Observable
final class BrowserPictureInPicturePlayback {
    // MARK: - Types

    /// One report from the engine.
    struct Report: Equatable {
        let elapsed: TimeInterval
        let rate: Double
        let isPlaying: Bool
        /// The video's length, or nil when the engine has none to give.
        let duration: TimeInterval?
        let isLive: Bool
    }

    // MARK: - Static Variables

    /// How far the skip controls move, as the system's own player does.
    static let skipInterval: TimeInterval = 10

    // MARK: - Variables

    private(set) var isPlaying = false
    /// Whether the video is live, with no end to move toward.
    private(set) var isLive = false
    /// The video's length, or nil while unknown and for a live video.
    private(set) var duration: TimeInterval?
    /// Whether the engine moves within the video when asked.
    var canSeek = false
    private var position: TimeInterval = 0
    private var rate: Double = 0
    private var reportedAt = Date()

    /// Whether the controls offer moving within the video: its engine can,
    /// and it has an end.
    var offersSeeking: Bool { canSeek && !isLive && duration != nil }

    // MARK: - Actions - Position

    /// Where the video stands at `date`, moving on from the last report at
    /// its rate while it plays.
    func elapsed(at date: Date) -> TimeInterval {
        let moved = position + max(0, date.timeIntervalSince(reportedAt)) * rate
        return min(max(0, moved), duration ?? .infinity)
    }

    /// How far to move from where the video stands now to reach `time`.
    func interval(to time: TimeInterval) -> TimeInterval {
        time - elapsed(at: Date())
    }

    // MARK: - Mutators

    func receive(_ report: Report) {
        position = report.elapsed.isFinite ? report.elapsed : 0
        rate = report.isPlaying && report.rate.isFinite ? report.rate : 0
        reportedAt = Date()
        isPlaying = report.isPlaying
        isLive = report.isLive
        duration = report.isLive ? nil : report.duration
    }

    func setPlaying(_ playing: Bool) {
        guard playing != isPlaying else { return }
        position = elapsed(at: Date())
        reportedAt = Date()
        rate = playing ? max(rate, 1) : 0
        isPlaying = playing
    }

    /// The controls asked to move to `time`; the video stands there until the
    /// engine reports otherwise.
    func moved(to time: TimeInterval) {
        position = min(max(0, time), duration ?? .infinity)
        reportedAt = Date()
    }
}
