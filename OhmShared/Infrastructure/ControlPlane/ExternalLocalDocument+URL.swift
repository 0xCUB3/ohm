import Foundation
import UniformTypeIdentifiers

extension ExternalLocalDocument {
    // MARK: - Actions - Answer

    /// Whether Ohm opens this URL as a local document. Only document-open
    /// routes ask; a web link never reaches a local path through this. An
    /// unanswered question refuses the document.
    static func accepts(_ url: URL) -> Bool {
        let facts = LocalDocumentFacts(
            isFile: url.isFileURL, hasUser: url.user() != nil, hasPath: !url.path().isEmpty,
            host: url.host(percentEncoded: false).nonEmpty)
        return (try? OhmKernel.answer(ExternalLocalDocument(facts: facts)))?.accepted ?? false
    }
}

extension URL {
    // MARK: - Variables

    /// Whether a page of Ohm's shows this file.
    var opensAsPage: Bool {
        let pages: [UTType] = [.html, .pdf, .png, .jpeg, .gif, .webP, .svg, .mpeg4Movie, .mp3]
        return ["md", "markdown", "txt", "text"].contains(pathExtension.lowercased())
            || UTType(filenameExtension: pathExtension).map { type in pages.contains { type.conforms(to: $0) } } == true
    }
}
