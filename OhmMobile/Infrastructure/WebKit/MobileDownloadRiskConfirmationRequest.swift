import Foundation

/// A download the core judged dangerous, as the window asks about it.
struct MobileDownloadRiskConfirmationRequest: Identifiable, Equatable, Sendable {
    let id = UUID()
    let assessment: DownloadRiskAssessment
    /// The host the file came from, when known.
    let sourceHost: String?
    let spaceName: String
    /// The profile the download belongs to. Only windows browsing it present
    /// the request.
    let profileID: UUID

    var title: String {
        PromptLabel.downloadQuestion.formatted(assessment.sanitizedFilename)
    }

    var message: String {
        var paragraphs = assessment.reasons.map { String(localized: $0.message) }
        if let sourceHost {
            paragraphs.append("Source: \(sourceHost)")
        }
        paragraphs.append("This request belongs only to the \(spaceName) Space.")
        paragraphs.append("Open this file only if you trust its source.")
        return paragraphs.joined(separator: "\n\n")
    }
}
