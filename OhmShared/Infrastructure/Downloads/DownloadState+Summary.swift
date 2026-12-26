import Foundation

extension DownloadState {
    // MARK: - Variables

    /// Zero is determinate only when the transfer has a known size.
    var progressFraction: Double? {
        guard (telemetry.totalBytes ?? 0) > 0 || progress > 0 else { return nil }
        return min(max(progress, 0), 1)
    }

    // MARK: - Actions - Summaries

    /// Progress, size, and time remaining for an in-flight download, or `nil`
    /// before bytes arrive.
    var liveStatusSummary: String? {
        let received = telemetry.bytesReceived.formatted(.byteCount(style: .file))
        if let total = telemetry.totalBytes, total > 0 {
            let totalText = total.formatted(.byteCount(style: .file))
            if let eta = telemetry.estimatedTimeRemaining, eta.isFinite, eta >= 1 {
                let remaining = Duration.seconds(Int64(eta.rounded()))
                    .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2))
                return String(localized: "\(received) of \(totalText) · \(remaining)")
            }
            return String(localized: "\(received) of \(totalText)")
        }
        return telemetry.bytesReceived > 0 ? received : nil
    }

    /// File size for a finished download, or the stop reason for an ended one.
    var statusSummary: String {
        if phase.isComplete {
            if let total = telemetry.totalBytes, total > 0 {
                return Int64(clamping: total).formatted(.byteCount(style: .file))
            }
            return String(localized: "Downloaded")
        }
        return message
            ?? failure.map { String(localized: $0.message) }
            ?? phase.title.map { String(localized: $0) }
            ?? String(localized: "Stopped")
    }
}
