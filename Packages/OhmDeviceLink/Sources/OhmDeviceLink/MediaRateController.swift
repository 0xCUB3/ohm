/// Lightweight AIMD rate controller driven by real RTT, drops and send congestion.
public struct MediaRateController: Sendable {
    // MARK: - Static Variables

    public static let minBitrate = 1_500_000
    public static let maxBitrate = 45_000_000
    /// A cut takes this long to show in what the viewer acknowledges, or a round trip when that is longer.
    private static let reductionPauseNs: UInt64 = 500_000_000
    /// How much longer than the route's own a round trip has to take before frames are piling up on it.
    private static let queueingAllowanceMs = 80.0
    private static let responsiveRTTMs = 110.0

    // MARK: - Variables

    public private(set) var targetBitrate: Int
    public private(set) var smoothedRTTMs: Double = 0
    /// The shortest round trip lately. It creeps up, so a route that got longer for good isn't taken for a queue.
    private var routeRTTMs = Double.infinity
    private var lastReductionNs: UInt64?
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
                routeRTTMs = min(sampleMs, routeRTTMs * 1.0005)
            }
        }
        let isQueueing =
            smoothedRTTMs > Self.responsiveRTTMs && smoothedRTTMs > routeRTTMs + Self.queueingAllowanceMs
        guard feedback.dropCount > 0 || isQueueing else {
            cleanFrames += 1
            guard cleanFrames >= 30 else { return false }
            cleanFrames = 0
            return setTarget(targetBitrate + max(500_000, targetBitrate / 10))
        }
        cleanFrames = 0
        let pause = max(Self.reductionPauseNs, UInt64(smoothedRTTMs * 1_000_000))
        if let lastReductionNs, nowNs < lastReductionNs + pause { return false }
        lastReductionNs = nowNs
        return setTarget(targetBitrate * 3 / 4)
    }

    private mutating func setTarget(_ bitrate: Int) -> Bool {
        let previous = targetBitrate
        targetBitrate = min(Self.maxBitrate, max(Self.minBitrate, bitrate))
        return targetBitrate != previous
    }
}
