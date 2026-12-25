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
    private static let maxThumbnailSourceSize = 50 * 1024 * 1024
    private static let thumbnailCacheCostLimit = 16 * 1024 * 1024
    private static let thumbnailCacheCountLimit = 48
    private static let thumbnailJPEGQuality = 0.74
    private static let thumbnailHEICQuality = 0.74
    /// Maximum size of a UTF-8 text or source code file streamed to a linked device.
    private static let maxTextFileSize = 2 * 1024 * 1024
    /// Bytes sniffed from the start of a text/source file to reject binary payloads containing NUL bytes.
    private static let textSniffSize = 4096
    /// Sensitive file extensions that must never stream to another device.
    private static let sensitiveExtensions: Set<String> = [
        "pem", "key", "p12", "pfx", "jks", "keystore", "kdbx", "mobileprovision", "cer", "der",
    ]
    /// Sensitive exact basenames that must never stream to another device.
    private static let sensitiveBasenames: Set<String> = [
        "id_rsa", "id_ed25519", "id_ecdsa", "id_dsa", ".netrc", ".npmrc", ".pypirc", ".dockercfg", "credentials",
        "credentials.json", "secrets.json", "secrets.yml", "secrets.yaml", ".git-credentials", "master.key", "token",
        "auth.json",
    ]
    /// Path directory components whose contents must never stream to another device.
    private static let sensitiveDirectoryNames: Set<String> = [".ssh", ".aws", ".gnupg"]
    /// Text and source types a linked device may preview within `maxTextFileSize` when no NUL bytes are present.
    private static let sendableTextTypes: [UTType] = [
        .text, .sourceCode, .json, .yaml, .xml, .propertyList, .script, .shellScript,
    ]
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
        if let pixels = request.pixels, pixels < 1 { return nil }
        let path = resolved(request.path, in: workspacePath)
        let matchedShown =
            path == nil
            ? []
            : shown?.filter { $0 == request.path || resolved($0, in: workspacePath) == path } ?? []
        let isShown = !matchedShown.isEmpty
        let isSensitive =
            isSensitiveSecretFile(request.path) || path.map(isSensitiveSecretFile) == true
            || matchedShown.contains(where: isSensitiveSecretFile)
        // Nothing is opened before it is known to be one of them and not a sensitive file.
        let file = isShown && !isSensitive ? path.flatMap { open($0, workspacePath: workspacePath) } : nil
        defer { try? file?.handle.close() }
        let isAllowedFile =
            file.map { opened in
                isClaimAllowed(request.path, file: opened)
                    && matchedShown.contains { isClaimAllowed($0, file: opened) }
            } == true
        var gate = LinkedFileGate()
        guard
            gate.propose(
                isChatReadable: shown != nil, isShown: isShown, isMedia: isAllowedFile,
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
        let isPDF: Bool
        let isAudiovisual: Bool
    }

    /// Rejects symlink extension spoofing (for example a `.pdf` link targeting plain text).
    private static func isClaimAllowed(_ claimedPath: String, file: File) -> Bool {
        guard file.isSendable else { return false }
        let filename = ChatFileLink(target: claimedPath)?.filename ?? (claimedPath as NSString).lastPathComponent
        let ext = (filename as NSString).pathExtension.lowercased()
        if ext == "pdf" {
            return file.isPDF
        }
        if let type = UTType(filenameExtension: ext) {
            if type.conforms(to: .image) {
                return file.isPicture
            }
            if type.conforms(to: .audiovisualContent), ext != "ts" {
                return file.isAudiovisual
            }
        }
        return true
    }

    /// `path` resolved against `workspacePath` with every symlink followed, or nil when nothing is there.
    private static func resolved(_ path: String, in workspacePath: String?) -> String? {
        guard let candidate = ChatFileLink.resolve(path, in: workspacePath) else { return nil }
        return canonicalPath(candidate)
    }

    private static func canonicalPath(_ candidate: String) -> String? {
        guard candidate.hasPrefix("/"), !candidate.utf8.contains(0),
            let real = realpath(candidate, nil)
        else { return nil }
        defer { free(real) }
        return String(cString: real)
    }

    /// Returns true when `path` names a secret, credential, private key, or keychain location that must never stream.
    private static func isSensitiveSecretFile(_ path: String) -> Bool {
        let normalized = path.lowercased()
        let components = normalized.split(separator: "/")
        if components.contains(where: { sensitiveDirectoryNames.contains(String($0)) }) {
            return true
        }
        if components.count >= 2 {
            for index in 0..<(components.count - 1)
            where components[index] == "library" && components[index + 1] == "keychains" {
                return true
            }
        }
        let basename = (normalized as NSString).lastPathComponent
        if basename == ".env" || basename.hasPrefix(".env") {
            return true
        }
        if sensitiveBasenames.contains(basename) {
            return true
        }
        let ext = (basename as NSString).pathExtension
        return !ext.isEmpty && sensitiveExtensions.contains(ext)
    }

    /// Opens the file at `path`, which is resolved: a symlink put in its way since then is refused.
    private static func open(_ path: String, workspacePath: String?) -> File? {
        guard !isSensitiveSecretFile(path) else { return nil }
        let descriptor = Darwin.open(path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var about = stat()
        guard fstat(descriptor, &about) == 0, about.st_mode & S_IFMT == S_IFREG else { return nil }
        let fileSize = Int(about.st_size)
        let type = UTType(filenameExtension: (path as NSString).pathExtension)
        // A picture may have no name that says so.
        let isPicture =
            type?.conforms(to: .image)
            ?? CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil).flatMap(CGImageSourceGetType)
            .flatMap { UTType($0 as String)?.conforms(to: .image) } ?? false
        let isPDF = type?.conforms(to: .pdf) == true && hasPDFHeader(descriptor: descriptor)
        let isKnownTextType = type.map { fileType in sendableTextTypes.contains { fileType.conforms(to: $0) } } == true
        let isKnownCodeExtension = ChatFileLink(target: path)?.isCodeOrText == true
        let isTextLike = isKnownTextType || isKnownCodeExtension
        if isTextLike {
            guard let workspacePath, let workspace = canonicalPath(workspacePath),
                path == workspace || path.hasPrefix(workspace + "/")
            else { return nil }
        }
        let isText =
            isTextLike && fileSize >= 0 && fileSize <= maxTextFileSize && !hasNullBytes(descriptor: descriptor)
        let isDocument =
            !isTextLike
            && (isPDF
                || type.map { fileType in previewableDocumentTypes.contains { fileType.conforms(to: $0) } } == true)
        let isAudiovisual = type?.conforms(to: .audiovisualContent) == true
        return File(
            handle: handle, size: fileSize,
            modified: about.st_mtimespec.tv_sec * 1_000_000_000 + about.st_mtimespec.tv_nsec,
            isSendable: isPicture || isAudiovisual || isDocument || isText,
            isPicture: isPicture, isPDF: isPDF, isAudiovisual: isAudiovisual)
    }

    /// Checks whether the first `textSniffSize` bytes contain any NUL byte without moving the descriptor offset.
    private static func hasNullBytes(descriptor: Int32) -> Bool {
        var buffer = [UInt8](repeating: 0, count: textSniffSize)
        let count = buffer.withUnsafeMutableBytes { pointer in
            pread(descriptor, pointer.baseAddress, pointer.count, 0)
        }
        guard count >= 0 else { return true }
        return buffer.prefix(count).contains(0)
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

    // gdp: law Thumbnail requests stay bounded: result <= 4096
    private static func boundedPixels(_ pixels: Int) -> Int {
        return min(pixels, 4096)
    }

    /// The picture in `file` no larger than `pixels`, or nil when the file itself is already small or more compact.
    private static func smaller(_ file: File, at path: String, pixels: Int) -> Data? {
        guard file.isPicture, file.size > thumbnailThreshold, file.size <= maxThumbnailSourceSize else { return nil }
        let pixels = boundedPixels(pixels)
        let key = "\(pixels)|\(file.modified)|\(file.size)|\(path)" as NSString
        if let known = sized.object(forKey: key) { return known as Data }
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let whole = try? file.handle.read(upToCount: file.size),
            let source = CGImageSourceCreateWithData(whole as CFData, sourceOptions as CFDictionary)
        else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let rawWidth = properties?[kCGImagePropertyPixelWidth] as? Double ?? 1
        let rawHeight = properties?[kCGImagePropertyPixelHeight] as? Double ?? 1
        let orientation = properties?[kCGImagePropertyOrientation] as? Int ?? 1
        let isTurned = orientation > 4
        let (width, height) = isTurned ? (rawHeight, rawWidth) : (rawWidth, rawHeight)
        guard width.isFinite, height.isFinite, width >= 1, height >= 1 else { return nil }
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
