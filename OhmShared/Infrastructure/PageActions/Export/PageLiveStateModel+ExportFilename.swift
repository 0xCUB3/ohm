import Foundation

extension PageLiveStateModel {
    // MARK: - Static Variables

    /// The longest name, before its extension, an exported page is saved as.
    private static let maximumExportNameLength = 120
    private static let unsafeFilenameRegex = /[\x00-\x1F\x7F\/\\:*?"<>|]+/

    // MARK: - Actions - Export

    /// The name a save panel proposes for this document exported with
    /// `pathExtension`: its title, else its host, else "Web Page", made safe
    /// for a file name.
    func suggestedFilename(pathExtension: String) -> String {
        let source =
            Self.normalized(title)
            ?? Self.normalized(documentURL?.host())
            ?? "Web Page"
        var candidate = source.replacing(Self.unsafeFilenameRegex, with: "-")
        candidate =
            candidate
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while candidate.hasSuffix(".") {
            candidate.removeLast()
        }
        let suffix = ".\(pathExtension.lowercased())"
        if candidate.lowercased().hasSuffix(suffix) {
            candidate.removeLast(suffix.count)
        }
        candidate = String(candidate.prefix(Self.maximumExportNameLength))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(candidate.isEmpty ? "Web Page" : candidate).\(pathExtension)"
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.isEmpty ? nil : normalized
    }
}
