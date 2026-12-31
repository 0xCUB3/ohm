/// Lightweight AIMD rate controller driven by drops and by frames piling up on the way.
///
/// A longer round trip alone says little, since a route can be long or become so. Cutting tells the two apart. Frames that
/// pile up arrive sooner once there is less of them, while a long route stays as long, and then the cut is taken back.
public struct MediaRateController: Sendable {
    // MARK: - Types

    /// Cuts made to see whether the round trip gets shorter.
    private struct Trial {
        /// What to go back to if it doesn't.
        let bitrate: Int
        var rttMs: Double
        var cutAtNs: UInt64
    }

    // MARK: - Static Variables

    public static let minBitrate = 1_500_000
    public static let maxBitrate = 45_000_000
    /// A cut takes this long to show in what the viewer acknowledges, or a round trip when that is longer.
    private static let reductionPauseNs: UInt64 = 500_000_000
    /// How much longer than the route's own a round trip has to take before frames may be piling up on it.
    private static let queueingAllowanceMs = 80.0
    private static let responsiveRTTMs = 110.0
    /// How far apart two round trips are that count as the same.
    private static let sameRTT = 0.9...1.1

    // MARK: - Variables

    public private(set) var targetBitrate: Int
    public private(set) var smoothedRTTMs: Double = 0
    /// How long the route itself takes, as far as is known.
    private var routeRTTMs = Double.infinity
    private var trial: Trial?
    private var lastLossCutNs: UInt64?
    private var cleanFrames = 0

    // MARK: - Initializers

    public init(width: Int, height: Int, fps: Int) {
        let pixels = max(1, width * height)
        targetBitrate = min(Self.maxBitrate, max(6_000_000, pixels * max(30, fps) / 10))
    }

    // MARK: - Actions

    /// Takes one acknowledgment, and answers whether the bitrate changed.
    public mutating func recordFeedback(_ feedback: MediaFeedback, nowNs: UInt64) -> Bool {
        guard feedback.ackedSequence > 0 else { return false }
        if feedback.echoHostTimeNs > 0, nowNs > feedback.echoHostTimeNs {
            let sampleMs = Double(nowNs - feedback.echoHostTimeNs) / 1_000_000
            if sampleMs < 2_000 {
                smoothedRTTMs = smoothedRTTMs == 0 ? sampleMs : smoothedRTTMs * 0.8 + sampleMs * 0.2
                routeRTTMs = min(sampleMs, routeRTTMs)
            }
        }
        if feedback.dropCount > 0 {
            (cleanFrames, trial) = (0, nil)
            if let lastLossCutNs, nowNs < lastLossCutNs + pauseNs { return false }
            lastLossCutNs = nowNs
            return setTarget(targetBitrate * 3 / 4)
        }
        guard smoothedRTTMs > Self.responsiveRTTMs, smoothedRTTMs > routeRTTMs + Self.queueingAllowanceMs else {
            trial = nil
            cleanFrames += 1
            guard cleanFrames >= 30 else { return false }
            cleanFrames = 0
            return setTarget(targetBitrate + max(500_000, targetBitrate / 10))
        }
        cleanFrames = 0
        if let trial {
            guard nowNs >= trial.cutAtNs + pauseNs else { return false }
            if Self.sameRTT.contains(smoothedRTTMs / trial.rttMs) {
                (routeRTTMs, self.trial) = (smoothedRTTMs, nil)
                return setTarget(trial.bitrate)
            }
        }
        // A cut that helped stays. One made while the round trip was still growing hasn't been judged.
        let judged = trial.map { smoothedRTTMs < $0.rttMs } ?? true
        trial = Trial(
            bitrate: judged ? targetBitrate : trial?.bitrate ?? targetBitrate, rttMs: smoothedRTTMs, cutAtNs: nowNs)
        return setTarget(targetBitrate * 3 / 4)
    }

    private var pauseNs: UInt64 { max(Self.reductionPauseNs, UInt64(smoothedRTTMs * 1_000_000)) }

    private mutating func setTarget(_ bitrate: Int) -> Bool {
        let previous = targetBitrate
        targetBitrate = min(Self.maxBitrate, max(Self.minBitrate, bitrate))
        return targetBitrate != previous
    }
}
