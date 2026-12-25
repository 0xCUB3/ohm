import CoreGraphics
import Foundation
import ImageIO
import OhmCore
import OhmDeviceLinkHost
import Testing
import UniformTypeIdentifiers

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

    @Test("Thumbnail requests downsample opaque Retina PNGs to single-piece JPEG and enforce security")
    func downsamplesOpaquePNGToSinglePieceJPEGAndEnforcesSecurity() throws {
        let workspace = FileManager.default.temporaryDirectory
            .appending(path: "ohm-linked-thumbs-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }

        let originalData = try Self.makePNGData(width: 1920, height: 1200, transparentCorner: false, seed: 17)
        let imageURL = workspace.appending(path: "screenshot.png")
        try originalData.write(to: imageURL)

        let root = workspace.path(percentEncoded: false)
        let shown = ["screenshot.png"]

        let thumbReq = ChatFileRequest(sessionID: UUID(), path: "screenshot.png", pixels: 480)
        let piece = try #require(LinkedFileReader.piece(for: thumbReq, shown: shown, workspacePath: root))
        #expect(piece.offset == 0)
        #expect(piece.data.count == piece.size)
        #expect(piece.size < 512 * 1024)
        #expect(piece.size < originalData.count / 10)

        let source = try #require(CGImageSourceCreateWithData(piece.data as CFData, nil))
        let typeID = try #require(CGImageSourceGetType(source)) as String
        #expect(UTType(typeID) == .jpeg)

        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let outWidth = try #require(props[kCGImagePropertyPixelWidth] as? Int)
        let outHeight = try #require(props[kCGImagePropertyPixelHeight] as? Int)
        #expect(outWidth == 480)
        #expect(outHeight == 300)

        print(
            "Thumbnail test: opaque 1920x1200 PNG \(originalData.count) bytes -> 480x300 JPEG \(piece.size) bytes"
        )

        // Repeat revalidation at end offset returns empty 0-byte piece.
        var revalidateReq = thumbReq
        revalidateReq.modified = piece.modified
        revalidateReq.offset = piece.size
        let revalidated = try #require(
            LinkedFileReader.piece(for: revalidateReq, shown: shown, workspacePath: root))
        #expect(revalidated.offset == piece.size)
        #expect(revalidated.size == piece.size)
        #expect(revalidated.data.isEmpty)

        // A stale offset past the current thumbnail size restarts cleanly from offset 0.
        var staleOffsetReq = thumbReq
        staleOffsetReq.modified = piece.modified
        staleOffsetReq.offset = piece.size + 10_000
        let restarted = try #require(
            LinkedFileReader.piece(for: staleOffsetReq, shown: shown, workspacePath: root))
        #expect(restarted.offset == 0)
        #expect(restarted.data == piece.data)

        // Security checks still fail closed when pixels is specified.
        #expect(LinkedFileReader.piece(for: thumbReq, shown: nil, workspacePath: root) == nil)
        #expect(LinkedFileReader.piece(for: thumbReq, shown: ["other.png"], workspacePath: root) == nil)
        let traversalReq = ChatFileRequest(sessionID: UUID(), path: "../screenshot.png", pixels: 480)
        #expect(LinkedFileReader.piece(for: traversalReq, shown: shown, workspacePath: root) == nil)
    }

    @Test("Thumbnail requests preserve EXIF orientation and transparency")
    func preservesOrientationAndTransparency() throws {
        let workspace = FileManager.default.temporaryDirectory
            .appending(path: "ohm-linked-orient-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }

        let root = workspace.path(percentEncoded: false)

        // Landscape pixels tagged with EXIF orientation 6 (90° CW -> displayed as portrait).
        let rotatedData = try Self.makeJPEGData(width: 1600, height: 1000, orientation: 6, seed: 3)
        let rotatedURL = workspace.appending(path: "rotated.jpg")
        try rotatedData.write(to: rotatedURL)

        let rotatedReq = ChatFileRequest(sessionID: UUID(), path: "rotated.jpg", pixels: 480)
        let rotatedPiece = try #require(
            LinkedFileReader.piece(for: rotatedReq, shown: ["rotated.jpg"], workspacePath: root))
        let rotatedSource = try #require(CGImageSourceCreateWithData(rotatedPiece.data as CFData, nil))
        let rotatedProps = try #require(
            CGImageSourceCopyPropertiesAtIndex(rotatedSource, 0, nil) as? [CFString: Any])
        let rotWidth = try #require(rotatedProps[kCGImagePropertyPixelWidth] as? Int)
        let rotHeight = try #require(rotatedProps[kCGImagePropertyPixelHeight] as? Int)
        #expect(rotWidth == 300)
        #expect(rotHeight == 480)

        // Transparent corner PNG keeps alpha after downsampling.
        let alphaData = try Self.makePNGData(width: 1200, height: 800, transparentCorner: true, seed: 9)
        let alphaURL = workspace.appending(path: "alpha.png")
        try alphaData.write(to: alphaURL)

        let alphaReq = ChatFileRequest(sessionID: UUID(), path: "alpha.png", pixels: 480)
        let alphaPiece = try #require(
            LinkedFileReader.piece(for: alphaReq, shown: ["alpha.png"], workspacePath: root))
        let alphaSource = try #require(CGImageSourceCreateWithData(alphaPiece.data as CFData, nil))
        let alphaTypeID = try #require(CGImageSourceGetType(alphaSource)) as String
        #expect(UTType(alphaTypeID) == .png || UTType(alphaTypeID) == .heic)
        let alphaImage = try #require(CGImageSourceCreateImageAtIndex(alphaSource, 0, nil))
        #expect(alphaImage.width == 480)
        #expect(alphaImage.height == 320)
        #expect(Self.cornerAlpha(of: alphaImage) < 255)
    }

    @Test("Thumbnail cache invalidates when file mtime or size changes on disk")
    func invalidatesThumbnailCacheOnChange() throws {
        let workspace = FileManager.default.temporaryDirectory
            .appending(path: "ohm-linked-cache-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }

        let imageURL = workspace.appending(path: "live.png")
        let firstData = try Self.makePNGData(width: 1200, height: 800, transparentCorner: false, seed: 1)
        try firstData.write(to: imageURL)

        let root = workspace.path(percentEncoded: false)
        let req = ChatFileRequest(sessionID: UUID(), path: "live.png", pixels: 480)
        // Overwrite with different image content while forcing the exact same mtime to prove size keys invalidate.
        let fixedMtime = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes(
            [.modificationDate: fixedMtime], ofItemAtPath: imageURL.path(percentEncoded: false))
        let first = try #require(LinkedFileReader.piece(for: req, shown: ["live.png"], workspacePath: root))

        let secondData = try Self.makePNGData(width: 1200, height: 600, transparentCorner: false, seed: 2)
        #expect(secondData.count != firstData.count)
        try secondData.write(to: imageURL)
        try FileManager.default.setAttributes(
            [.modificationDate: fixedMtime], ofItemAtPath: imageURL.path(percentEncoded: false))

        let second = try #require(LinkedFileReader.piece(for: req, shown: ["live.png"], workspacePath: root))
        #expect(second.data != first.data)

        let secondSource = try #require(CGImageSourceCreateWithData(second.data as CFData, nil))
        let secondProps = try #require(
            CGImageSourceCopyPropertiesAtIndex(secondSource, 0, nil) as? [CFString: Any])
        #expect(secondProps[kCGImagePropertyPixelWidth] as? Int == 480)
        #expect(secondProps[kCGImagePropertyPixelHeight] as? Int == 240)
    }

    @Test("ChatFileLink parses #L, #line=, and :line suffixes into clamped lineRange while keeping path clean")
    func parsesLineRanges() throws {
        let singleFrag = try #require(ChatFileLink(target: "Sources/OrbitAskTabView.swift#L489"))
        #expect(singleFrag.path == "Sources/OrbitAskTabView.swift")
        #expect(singleFrag.lineRange == 489...489)
        #expect(singleFrag.isCodeOrText)
        #expect(!singleFrag.isPDF)

        let lowerFrag = try #require(ChatFileLink(target: "Sources/OrbitAskTabView.swift#l42"))
        #expect(lowerFrag.lineRange == 42...42)

        let rangeFrag = try #require(ChatFileLink(target: "Sources/OrbitAskTabView.swift#L42-L58"))
        #expect(rangeFrag.path == "Sources/OrbitAskTabView.swift")
        #expect(rangeFrag.lineRange == 42...58)

        let shortRangeFrag = try #require(ChatFileLink(target: "Sources/OrbitAskTabView.swift#L42-58"))
        #expect(shortRangeFrag.lineRange == 42...58)

        let namedLineFrag = try #require(ChatFileLink(target: "Sources/OrbitAskTabView.swift#line=15"))
        #expect(namedLineFrag.lineRange == 15...15)

        let fileURLFrag = try #require(ChatFileLink(target: "file:///tmp/check.mjs#L12-L20"))
        #expect(fileURLFrag.path == "/tmp/check.mjs")
        #expect(fileURLFrag.lineRange == 12...20)
        #expect(fileURLFrag.isCodeOrText)

        let singleSuffix = try #require(ChatFileLink(target: "scripts/check.mjs:42"))
        #expect(singleSuffix.path == "scripts/check.mjs")
        #expect(singleSuffix.lineRange == 42...42)
        #expect(singleSuffix.isCodeOrText)

        let rangeSuffix = try #require(ChatFileLink(target: "scripts/check.mjs:42-58"))
        #expect(rangeSuffix.path == "scripts/check.mjs")
        #expect(rangeSuffix.lineRange == 42...58)

        let columnSuffix = try #require(ChatFileLink(target: "scripts/check.mjs:42:10"))
        #expect(columnSuffix.path == "scripts/check.mjs")
        #expect(columnSuffix.lineRange == 42...42)

        let invertedFrag = try #require(ChatFileLink(target: "app.swift#L50-L30"))
        #expect(invertedFrag.lineRange == 50...50)

        let zeroFrag = try #require(ChatFileLink(target: "app.swift#L0"))
        #expect(zeroFrag.lineRange == 1...1)

        let zeroRange = try #require(ChatFileLink(target: "app.swift:0-5"))
        #expect(zeroRange.lineRange == 1...5)

        let makefile = try #require(ChatFileLink(target: "build/Makefile"))
        #expect(makefile.isCodeOrText)
        let pdf = try #require(ChatFileLink(target: "docs/book.pdf"))
        #expect(!pdf.isCodeOrText)
    }

    @Test("LinkedFileReader streams linked code/text files and refuses unlinked, secret, binary, and oversized files")
    func streamsSafeCodeFilesAndBlocksSecretsAndBinary() throws {
        let workspace = FileManager.default.temporaryDirectory
            .appending(path: "ohm-linked-code-\(UUID().uuidString)", directoryHint: .isDirectory)
        let sshDir = workspace.appending(path: ".ssh", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sshDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }

        let root = workspace.path(percentEncoded: false)

        let files: [(String, Data)] = [
            ("App.swift", Data("import Foundation\nlet x = 1\n".utf8)),
            ("check.mjs", Data("export function check() { return true; }\n".utf8)),
            ("README.md", Data("# Hello\nWorld\n".utf8)),
            ("config.json", Data("{\"ok\": true}\n".utf8)),
            ("unlinked.swift", Data("let hidden = true\n".utf8)),
            (".env", Data("SECRET=123\n".utf8)),
            (".env.local", Data("TOKEN=abc\n".utf8)),
            ("server.pem", Data("-----BEGIN PRIVATE KEY-----\n".utf8)),
            ("id_rsa", Data("private key material\n".utf8)),
            (".ssh/config", Data("Host example\n".utf8)),
            ("disguised.txt", Data("hello\0world".utf8)),
            ("huge.txt", Data(repeating: 0x61, count: 2 * 1024 * 1024 + 1)),
        ]
        for (name, data) in files {
            try data.write(to: workspace.appending(path: name))
        }

        // Everything except unlinked.swift is explicitly listed in shown to verify fail-closed checks.
        let shown = files.map(\.0).filter { $0 != "unlinked.swift" }

        for allowed in ["App.swift", "check.mjs", "README.md", "config.json"] {
            let req = ChatFileRequest(sessionID: UUID(), path: "\(allowed)#L1-L2")
            let piece = try #require(
                LinkedFileReader.piece(for: req, shown: shown, workspacePath: root),
                "Expected \(allowed) to stream")
            #expect(piece.offset == 0)
            #expect(piece.data.count == piece.size)
        }

        let refused = [
            "unlinked.swift",
            ".env",
            ".env.local",
            "server.pem",
            "id_rsa",
            ".ssh/config",
            "disguised.txt",
            "huge.txt",
        ]
        for blocked in refused {
            let req = ChatFileRequest(sessionID: UUID(), path: blocked)
            #expect(
                LinkedFileReader.piece(for: req, shown: shown, workspacePath: root) == nil,
                "Expected \(blocked) to be refused")
        }
    }

    @Test("Explicit text links cannot leave the canonical workspace")
    func confinesTextLinks() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: UUID().uuidString)
        let workspace = root.appending(path: "work")
        let sibling = root.appending(path: "work-copy")
        try manager.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        try manager.createDirectory(at: sibling, withIntermediateDirectories: true)
        let alias = workspace.appending(path: "alias")
        try manager.createSymbolicLink(at: alias, withDestinationURL: sibling)
        for name in ["notes.txt", "token.json"] {
            let outside = sibling.appending(path: name)
            try Data("private".utf8).write(to: outside)
            for path in [outside.path, "alias/\(name)", "../work-copy/\(name)"] {
                let request = ChatFileRequest(sessionID: UUID(), path: path)
                #expect(LinkedFileReader.piece(for: request, shown: [path], workspacePath: workspace.path) == nil)
                #expect(LinkedFileReader.piece(for: request, shown: [path]) == nil)
            }
        }
        let hugeOutsideCSV = sibling.appending(path: "export.csv")
        try Data(repeating: UInt8(ascii: "a"), count: 2 * 1024 * 1024 + 128).write(to: hugeOutsideCSV)
        let csvRequest = ChatFileRequest(sessionID: UUID(), path: hugeOutsideCSV.path)
        #expect(
            LinkedFileReader.piece(for: csvRequest, shown: [hugeOutsideCSV.path], workspacePath: workspace.path) == nil)
        #expect(LinkedFileReader.piece(for: csvRequest, shown: [hugeOutsideCSV.path]) == nil)
    }

    @Test("Peer thumbnail dimensions are bounded before decoding")
    func boundsThumbnailRequests() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).png")
        try Self.makePNGData(width: 4400, height: 128, transparentCorner: false, seed: 5).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        func read(_ pixels: Int) -> ChatFilePiece? {
            LinkedFileReader.piece(for: .init(sessionID: UUID(), path: url.path, pixels: pixels), shown: [url.path])
        }
        #expect(read(0) == nil)
        #expect(read(-1) == nil)
        let piece = try #require(read(Int.max))
        let source = try #require(CGImageSourceCreateWithData(piece.data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 4096)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 51 * 1024 * 1024)
        try handle.close()
        #expect(read(480)?.size == 51 * 1024 * 1024)
    }

    // MARK: - Helpers

    private static func makeImage(width: Int, height: Int, transparentCorner: Bool, seed: UInt64) throws -> CGImage {
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 255, count: bytesPerRow * height)
        var state = seed &+ 0x9E37_79B9_7F4A_7C15
        for y in 0..<height {
            for x in 0..<width {
                // Mix smooth gradients with deterministic noise so PNG files are realistic multi-megabyte sizes.
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                let noise = UInt8((state >> 56) & 0xFF)
                let index = y * bytesPerRow + x * 4
                pixels[index] = UInt8((x * 255 / max(1, width - 1)) ^ Int(noise & 0x3F))
                pixels[index + 1] = UInt8((y * 255 / max(1, height - 1)) ^ Int((noise >> 2) & 0x3F))
                pixels[index + 2] = noise
                pixels[index + 3] = (transparentCorner && x < 48 && y < 48) ? 0 : 255
            }
        }
        let data = Data(pixels) as CFData
        let provider = try #require(CGDataProvider(data: data))
        return try #require(
            CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    private static func makePNGData(
        width: Int, height: Int, transparentCorner: Bool, seed: UInt64
    ) throws -> Data {
        let image = try makeImage(width: width, height: height, transparentCorner: transparentCorner, seed: seed)
        let data = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private static func makeJPEGData(
        width: Int, height: Int, orientation: Int, seed: UInt64
    ) throws -> Data {
        let image = try makeImage(width: width, height: height, transparentCorner: false, seed: seed)
        let data = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        let props: [CFString: Any] = [
            kCGImagePropertyOrientation: orientation,
            kCGImageDestinationLossyCompressionQuality: 0.92,
        ]
        CGImageDestinationAddImage(destination, image, props as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private static func cornerAlpha(of image: CGImage) -> UInt8 {
        guard let pixel = image.cropping(to: CGRect(x: 0, y: 0, width: 1, height: 1)) else { return 255 }
        var alpha: UInt8 = 255
        guard
            let context = CGContext(
                data: &alpha, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)
        else { return 255 }
        context.setBlendMode(.copy)
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return alpha
    }
}
