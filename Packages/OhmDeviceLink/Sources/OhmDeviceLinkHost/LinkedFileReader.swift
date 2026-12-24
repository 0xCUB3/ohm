import Foundation
import ImageIO
import OhmCore
import UniformTypeIdentifiers

/// Reads the pictures, videos, sounds and previewable documents that a chat's replies show, piece by piece, for a
/// device that may read the chat, as `LinkedFileGate` allows.
public enum LinkedFileReader {
    // MARK: - Static Variables

    /// Small enough for one frame of the link once it is written out as text, and for a slow connection to carry in time.
    private static let pieceSize = 512 * 1024
    /// Document types a linked device may preview besides pictures, video and audio.
    private static let previewableDocumentTypes: [UTType] =
        [
            .epub, .rtf, .rtfd, .spreadsheet, .presentation, .commaSeparatedText,
        ]
        + [
            "org.openxmlformats.wordprocessingml.document",
            "com.microsoft.word.doc",
            "com.apple.iwork.pages.sffpages",
            "com.apple.iwork.pages.pages",
            "com.apple.iwork.numbers.sffnumbers",
            "com.apple.iwork.numbers.numbers",
            "com.apple.iwork.keynote.sffkey",
            "com.apple.iwork.keynote.key",
        ].compactMap(UTType.init)
    private static let pdfHeader = Data("%PDF-".utf8)
    /// The pictures made smaller last, which take more than one piece to send.
    nonisolated(unsafe) private static let sized = NSCache<NSString, NSData>()

    // MARK: - Actions

    /// The piece `request` asks for, or nil when the device may not have it or it isn't there. `shown` are the files the
    /// chat's replies show or link, and nil when the device may not read the chat. Relative and `~/` paths resolve
    /// against `workspacePath`.
    public static func piece(
        for request: ChatFileRequest, shown: [String]?, workspacePath: String? = nil
    ) -> ChatFilePiece? {
        let path = resolved(request.path, in: workspacePath)
        let isShown =
            path != nil
            && shown?.contains { $0 == request.path || resolved($0, in: workspacePath) == path } == true
        // Nothing is opened before it is known to be one of them.
        let file = isShown ? path.flatMap(open) : nil
        defer { try? file?.handle.close() }
        var gate = LinkedFileGate()
        guard
            gate.propose(
                isChatReadable: shown != nil, isShown: isShown, isMedia: file?.isSendable == true,
                isSameVersion: file != nil && request.modified == file?.modified, offset: request.offset),
            let path, let file
        else { return nil }
        if let pixels = request.pixels, let picture = smaller(file, at: path, pixels: pixels) {
            let start = min(gate.start, picture.count)
            return ChatFilePiece(
                modified: file.modified, size: picture.count, offset: start,
                data: picture.subdata(in: start..<min(start + pieceSize, picture.count)))
        }
        let start = min(gate.start, file.size)
        guard (try? file.handle.seek(toOffset: UInt64(start))) != nil,
            let data = try? file.handle.read(upToCount: min(pieceSize, file.size - start)) ?? Data()
        else { return nil }
        return ChatFilePiece(modified: file.modified, size: file.size, offset: start, data: data)
    }

    private struct File {
        let handle: FileHandle
        let size: Int
        let modified: Int
        let isSendable: Bool
        let isPicture: Bool
    }

    /// `path` resolved against `workspacePath` with every symlink followed, or nil when nothing is there.
    private static func resolved(_ path: String, in workspacePath: String?) -> String? {
        guard let candidate = ChatFileLink.resolve(path, in: workspacePath),
            candidate.hasPrefix("/"),
            let real = realpath(candidate, nil)
        else { return nil }
        defer { free(real) }
        return String(cString: real)
    }

    /// Opens the file at `path`, which is resolved: a symlink put in its way since then is refused.
    private static func open(_ path: String) -> File? {
        let descriptor = Darwin.open(path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var about = stat()
        guard fstat(descriptor, &about) == 0, about.st_mode & S_IFMT == S_IFREG else { return nil }
        let type = UTType(filenameExtension: (path as NSString).pathExtension)
        // A picture may have no name that says so.
        let isPicture =
            type?.conforms(to: .image)
            ?? CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil).flatMap(CGImageSourceGetType)
            .flatMap { UTType($0 as String)?.conforms(to: .image) } ?? false
        let isPDF = type?.conforms(to: .pdf) == true && hasPDFHeader(descriptor: descriptor)
        let isDocument =
            isPDF || type.map { fileType in previewableDocumentTypes.contains { fileType.conforms(to: $0) } } == true
        return File(
            handle: handle, size: Int(about.st_size),
            modified: about.st_mtimespec.tv_sec * 1_000_000_000 + about.st_mtimespec.tv_nsec,
            isSendable: isPicture || type?.conforms(to: .audiovisualContent) == true || isDocument,
            isPicture: isPicture)
    }

    /// Checks for `%PDF-` within the first 1024 bytes without moving the descriptor's read offset.
    private static func hasPDFHeader(descriptor: Int32) -> Bool {
        var buffer = [UInt8](repeating: 0, count: 1024)
        let count = buffer.withUnsafeMutableBytes { pointer in
            pread(descriptor, pointer.baseAddress, pointer.count, 0)
        }
        guard count >= pdfHeader.count else { return false }
        return Data(buffer.prefix(count)).range(of: pdfHeader) != nil
    }

    /// The picture in `file` no larger than `pixels`, or nil when the file itself is as good.
    private static func smaller(_ file: File, at path: String, pixels: Int) -> Data? {
        guard file.isPicture, file.size > pieceSize else { return nil }
        let key = "\(pixels) \(file.modified) \(path)" as NSString
        if let known = sized.object(forKey: key) { return known as Data }
        let data = NSMutableData()
        guard let whole = try? file.handle.readToEnd(), let source = CGImageSourceCreateWithData(whole as CFData, nil)
        else { return nil }
        let look = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let (width, height) = (
            look?[kCGImagePropertyPixelWidth] as? Double ?? 1, look?[kCGImagePropertyPixelHeight] as? Double ?? 1
        )
        // A whole page is as wide as any other picture, and as long as HEIC takes.
        let longest = height > 2.6 * width ? min(Double(pixels) * height / width / 2, 16_000) : Double(pixels)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longest,
        ]
        guard let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
            let written = CGImageDestinationCreateWithData(data, UTType.heic.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(
            written, picture, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(written), data.length < file.size else { return nil }
        sized.totalCostLimit = 32 * 1024 * 1024
        sized.setObject(data, forKey: key, cost: data.length)
        return data as Data
    }
}
