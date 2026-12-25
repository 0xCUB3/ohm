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
    /// Files smaller than this are already tiny enough to send in one frame without re-encoding.
    private static let thumbnailThreshold = 64 * 1024
    private static let thumbnailCacheCostLimit = 16 * 1024 * 1024
    private static let thumbnailCacheCountLimit = 48
    private static let thumbnailJPEGQuality = 0.74
    private static let thumbnailHEICQuality = 0.74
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
    /// Bounded cache of encoded thumbnails so multi-chunk reads and repeat requests return without re-decoding.
    nonisolated(unsafe) private static let sized: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.totalCostLimit = thumbnailCacheCostLimit
        cache.countLimit = thumbnailCacheCountLimit
        return cache
    }()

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
            let start = gate.start > picture.count ? 0 : gate.start
            return ChatFilePiece(
                modified: file.modified, size: picture.count, offset: start,
                data: picture.subdata(in: start..<min(start + pieceSize, picture.count)))
        }
        let start = gate.start > file.size ? 0 : gate.start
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

    /// The picture in `file` no larger than `pixels`, or nil when the file itself is already small or more compact.
    private static func smaller(_ file: File, at path: String, pixels: Int) -> Data? {
        guard file.isPicture, pixels > 0, file.size > thumbnailThreshold else { return nil }
        let key = "\(pixels)|\(file.modified)|\(file.size)|\(path)" as NSString
        if let known = sized.object(forKey: key) { return known as Data }
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let whole = try? file.handle.readToEnd(),
            let source = CGImageSourceCreateWithData(whole as CFData, sourceOptions as CFDictionary)
        else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let rawWidth = properties?[kCGImagePropertyPixelWidth] as? Double ?? 1
        let rawHeight = properties?[kCGImagePropertyPixelHeight] as? Double ?? 1
        let orientation = properties?[kCGImagePropertyOrientation] as? Int ?? 1
        let isTurned = orientation > 4
        let (width, height) = isTurned ? (rawHeight, rawWidth) : (rawWidth, rawHeight)
        // Keep tall full-page screenshots readable across their width while capping height.
        let longest = height > 2.6 * width ? min(Double(pixels) * height / width / 2, 16_000) : Double(pixels)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: false,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(longest.rounded(.up))),
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let reportsAlpha = properties?[kCGImagePropertyHasAlpha] as? Bool == true
        let keepsAlpha = reportsAlpha && hasTransparency(thumbnail)
        guard let encoded = encode(thumbnail, hasAlpha: keepsAlpha, sourceSize: file.size) else { return nil }
        sized.setObject(encoded as NSData, forKey: key, cost: encoded.count)
        return encoded
    }

    /// Detects whether any pixel in `image` has alpha < 255. Opaque screenshots (which macOS writes as RGBA) return false.
    private static func hasTransparency(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        case .alphaOnly:
            return true
        case .first, .last, .premultipliedFirst, .premultipliedLast:
            break
        @unknown default:
            return true
        }
        // Avoid allocating a scan buffer for very tall full-page screenshots.
        guard image.width > 0, image.height > 0, image.width * image.height <= 1_500_000 else { return true }
        var alphaBytes = [UInt8](repeating: 0, count: image.width * image.height)
        guard
            let context = CGContext(
                data: &alphaBytes, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)
        else { return true }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return alphaBytes.contains { $0 < 255 }
    }

    /// Encodes opaque thumbnails as compact JPEG, and transparent thumbnails as PNG (or HEIC if PNG won't fit one piece).
    private static func encode(_ image: CGImage, hasAlpha: Bool, sourceSize: Int) -> Data? {
        if !hasAlpha {
            return encode(image, as: .jpeg, quality: thumbnailJPEGQuality, maxBytes: sourceSize)
        }
        let png = encode(image, as: .png, quality: nil, maxBytes: sourceSize)
        if let png, png.count <= pieceSize {
            return png
        }
        let heic = encode(image, as: .heic, quality: thumbnailHEICQuality, maxBytes: sourceSize)
        switch (png, heic) {
        case (let p?, let h?): return h.count < p.count ? h : p
        case (nil, let h?): return h
        case (let p?, nil): return p
        case (nil, nil): return nil
        }
    }

    private static func encode(_ image: CGImage, as type: UTType, quality: Double?, maxBytes: Int) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            return nil
        }
        let properties: CFDictionary? = quality.map {
            [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary
        }
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination), data.length < maxBytes else { return nil }
        return data as Data
    }
}
