import Foundation
import OhmCore
import OhmDeviceLinkHost
import Testing

@Suite("Linked file reader and chat file links")
struct LinkedFileReaderTests {
    @Test("ChatFileLink parses relative, tilde, absolute and file URLs and extracts #page=N")
    func parsesFileLinks() throws {
        let relative = try #require(ChatFileLink(target: "pdfs/6s095/6S095_Standard_Textbook.pdf#page=3"))
        #expect(relative.path == "pdfs/6s095/6S095_Standard_Textbook.pdf")
        #expect(relative.page == 3)
        #expect(relative.filename == "6S095_Standard_Textbook.pdf")
        #expect(relative.isPDF)

        let rawURL = try #require(URL(string: "pdfs/6s095/6S095_Standard_Textbook.pdf#page=3"))
        let fromURL = try #require(ChatFileLink(url: rawURL))
        #expect(fromURL == relative)

        let tilde = try #require(ChatFileLink(target: "~/Documents/notes.pdf#page=12"))
        #expect(tilde.path == "~/Documents/notes.pdf")
        #expect(tilde.page == 12)

        let fileURL = try #require(ChatFileLink(target: "file:///tmp/my%20book.pdf#page=5"))
        #expect(fileURL.path == "/tmp/my book.pdf")
        #expect(fileURL.page == 5)

        let absolute = try #require(ChatFileLink(target: "/tmp/report.pdf"))
        #expect(absolute.path == "/tmp/report.pdf")
        #expect(absolute.page == nil)

        #expect(ChatFileLink(target: "https://example.com/a.pdf#page=2") == nil)
        #expect(ChatFileLink(target: "mailto:test@example.com") == nil)
        #expect(ChatFileLink(target: "#section") == nil)
        #expect(ChatFileLink(target: "pdfs/folder/") == nil)
    }

    @Test("Relative PDFs resolve against the chat folder, require PDF contents, and stream in pieces")
    func resolvesAndStreamsOnlyShownDocuments() throws {
        let workspace = FileManager.default.temporaryDirectory
            .appending(path: "ohm-linked-files-\(UUID().uuidString)", directoryHint: .isDirectory)
        let pdfFolder = workspace.appending(path: "pdfs/6s095", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: pdfFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }

        let pdfData = Data("%PDF-1.4\n".utf8) + Data(repeating: 0x41, count: 600 * 1024)
        let pdfURL = pdfFolder.appending(path: "6S095_Standard_Textbook.pdf")
        try pdfData.write(to: pdfURL)

        let hiddenPDFURL = pdfFolder.appending(path: "hidden.pdf")
        try Data("%PDF-1.4\nhidden".utf8).write(to: hiddenPDFURL)

        let secretURL = workspace.appending(path: "secret.txt")
        try Data("secret".utf8).write(to: secretURL)
        let fakePDFURL = pdfFolder.appending(path: "fake.pdf")
        try FileManager.default.createSymbolicLink(
            atPath: fakePDFURL.path(percentEncoded: false),
            withDestinationPath: secretURL.path(percentEncoded: false))

        let shown = ["pdfs/6s095/6S095_Standard_Textbook.pdf", "pdfs/6s095/fake.pdf"]
        let root = workspace.path(percentEncoded: false)

        // First piece fetched with relative path and fragment stripped.
        let firstReq = ChatFileRequest(
            sessionID: UUID(), path: "pdfs/6s095/6S095_Standard_Textbook.pdf#page=3")
        let first = try #require(LinkedFileReader.piece(for: firstReq, shown: shown, workspacePath: root))
        #expect(first.offset == 0)
        #expect(first.size == pdfData.count)
        #expect(first.data.count == 512 * 1024)

        // Second piece resumes cleanly from offset.
        var secondReq = firstReq
        secondReq.modified = first.modified
        secondReq.offset = first.data.count
        let second = try #require(LinkedFileReader.piece(for: secondReq, shown: shown, workspacePath: root))
        #expect(second.offset == first.data.count)
        #expect(first.data + second.data == pdfData)

        // Absolute path pointing to the same shown file is accepted.
        let absReq = ChatFileRequest(sessionID: UUID(), path: pdfURL.path(percentEncoded: false))
        #expect(LinkedFileReader.piece(for: absReq, shown: shown, workspacePath: root) != nil)

        // Without workspacePath, a relative request cannot resolve.
        #expect(LinkedFileReader.piece(for: firstReq, shown: shown, workspacePath: nil) == nil)

        // Unshown files and unreadable chats are denied.
        let hiddenReq = ChatFileRequest(sessionID: UUID(), path: "pdfs/6s095/hidden.pdf")
        #expect(LinkedFileReader.piece(for: hiddenReq, shown: shown, workspacePath: root) == nil)
        #expect(LinkedFileReader.piece(for: firstReq, shown: nil, workspacePath: root) == nil)

        // Traversal to an unshown file is denied.
        let traversalReq = ChatFileRequest(sessionID: UUID(), path: "pdfs/../secret.txt")
        #expect(LinkedFileReader.piece(for: traversalReq, shown: shown, workspacePath: root) == nil)

        // A symlink with a .pdf name pointing at plain text is denied.
        let fakeReq = ChatFileRequest(sessionID: UUID(), path: "pdfs/6s095/fake.pdf")
        #expect(LinkedFileReader.piece(for: fakeReq, shown: shown, workspacePath: root) == nil)
    }
}
