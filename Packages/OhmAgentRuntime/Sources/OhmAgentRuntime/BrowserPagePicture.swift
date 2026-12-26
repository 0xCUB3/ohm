import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A picture of a page for the person to see, which a reply shows with the page it is of.
public struct BrowserPagePicture: Sendable {
    // MARK: - Variables

    /// As sharp as the screen shows the page, as a PNG.
    public let data: Data
    public let title: String
    /// Where the page is, down to the place shown.
    public let address: String
    /// The engine that actually rendered the pixels, including a hidden copy.
    public let engine: String?
    public let fallbackNote: String?

    // MARK: - Initializers

    public init(data: Data, title: String, address: String, engine: String? = nil, fallbackNote: String? = nil) {
        self.data = data
        self.title = title
        self.address = address
        self.engine = engine
        self.fallbackNote = fallbackNote
    }

    // MARK: - Actions

    /// Keeps the picture in `folder`, once however often it is taken, and answers its path and Markdown line.
    func saveFile(in folder: URL) throws -> (path: String, markdown: String) {
        let hash = SHA256.hash(data: data).prefix(6).map { String(format: "%02x", $0) }.joined()
        let name = title.split { !$0.isLetter && !$0.isNumber }.prefix(8).joined(separator: " ")
        func place(for type: UTType) -> URL {
            folder.appending(
                path: "\(name.isEmpty ? "Page" : name) \(hash).\(type.preferredFilenameExtension ?? "png")")
        }
        // Looked for before the picture is decoded and compressed, which takes far longer than the look.
        let kept = [UTType.heic, .jpeg, .png].map(place).first { FileManager.default.fileExists(atPath: $0.path) }
        let file: URL
        if let kept {
            file = kept
        } else {
            let (small, type) = compact()
            file = place(for: type)
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try small.write(to: file, options: .atomic)
        }
        let path = file.path.addingPercentEncoding(withAllowedCharacters: Self.pathCharacters) ?? file.path
        let caption = title.filter { !"[]\n".contains($0) }
        return (
            path: file.path,
            markdown: "[![\(caption)](\(path))](\(address.replacing("(", with: "%28").replacing(")", with: "%29")))"
        )
    }

    /// Keeps the picture in `folder`, once however often it is taken, and answers the Markdown that shows it.
    func save(in folder: URL) throws -> String {
        try saveFile(in: folder).markdown
    }

    private static let pathCharacters = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "()"))

    /// Flat pages stay exact as a PNG. One with photos is several times smaller as HEIC, or as JPEG when it is longer than
    /// HEIC takes.
    private func compact() -> (Data, UTType) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return (data, .png) }
        let type: UTType = max(image.width, image.height) > 16_000 ? .jpeg : .heic
        let output = NSMutableData()
        guard let written = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else {
            return (data, .png)
        }
        let look = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        CGImageDestinationAddImage(
            written, image,
            [
                kCGImageDestinationLossyCompressionQuality: 0.9,
                kCGImagePropertyDPIWidth: look?[kCGImagePropertyDPIWidth] ?? 144,
                kCGImagePropertyDPIHeight: look?[kCGImagePropertyDPIHeight] ?? 144,
            ] as CFDictionary)
        guard CGImageDestinationFinalize(written), output.length * 4 < data.count * 3 else { return (data, .png) }
        return (output as Data, type)
    }
}
