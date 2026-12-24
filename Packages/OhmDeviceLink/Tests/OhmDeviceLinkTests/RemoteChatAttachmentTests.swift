import Foundation
import OhmDeviceLink
import Testing

@Suite("Remote chat attachments and handwriting requests")
struct RemoteChatAttachmentTests {
    private static let pngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    private static let jpegHeader = Data([0xFF, 0xD8, 0xFF, 0xE0])

    @Test("Old send requests without handwriting or attachments still decode")
    func decodesLegacySendRequest() throws {
        let json = Data(#"{"prompt":"Hello","steer":false}"#.utf8)
        let request = try JSONDecoder().decode(RemoteChatSendRequest.self, from: json)
        #expect(request.prompt == "Hello")
        #expect(request.supportsHandwriting == nil)
        #expect(request.attachments == nil)
    }

    @Test("Validates attachment count, size, type, signature, and filename")
    func validatesAttachments() {
        let validPNG = RemoteChatAttachment(
            filename: "Handwriting.png", mimeType: "image/png", data: Self.pngHeader + Data([1, 2, 3]))
        let validJPEG = RemoteChatAttachment(
            filename: "Work.jpg", mimeType: "image/jpeg", data: Self.jpegHeader + Data([1, 2, 3]))
        #expect(RemoteChatAttachment.areValid([validPNG, validJPEG]))

        // Oversized (> 1 MB).
        let oversized = RemoteChatAttachment(
            filename: "Big.png", mimeType: "image/png",
            data: Self.pngHeader + Data(repeating: 0, count: RemoteChatAttachment.maxBytes))
        #expect(!oversized.hasValidContent)
        #expect(!RemoteChatAttachment.areValid([oversized]))

        // Wrong MIME type.
        let pdf = RemoteChatAttachment(
            filename: "Doc.pdf", mimeType: "application/pdf", data: Data("%PDF-1.4".utf8))
        #expect(!pdf.hasValidContent)
        #expect(!RemoteChatAttachment.areValid([pdf]))

        // Spoofed magic bytes claiming to be PNG.
        let spoofed = RemoteChatAttachment(
            filename: "Fake.png", mimeType: "image/png", data: Data("not a png".utf8))
        #expect(!spoofed.hasValidContent)

        // Empty payload.
        let empty = RemoteChatAttachment(filename: "Empty.png", mimeType: "image/png", data: Data())
        #expect(!empty.hasValidContent)

        // Too many attachments (> 4).
        let tooMany = Array(repeating: validPNG, count: RemoteChatAttachment.maxCount + 1)
        #expect(!RemoteChatAttachment.areValid(tooMany))

        // Path traversal in filename is stripped.
        let traversal = RemoteChatAttachment(
            filename: "../../etc/evil.txt", mimeType: "image/png", data: Self.pngHeader)
        #expect(traversal.sanitizedFilename == "evil.txt.png")
    }
}
