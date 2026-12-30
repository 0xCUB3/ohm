import AppKit
import CryptoKit
import OhmCore

/// What a folder says about itself: the repository it is a checkout of, its icon and its rules for agents.
public struct WorkspaceFolderFacts: Codable, Sendable, Hashable {
    // MARK: - Static Variables

    private static let ruleNames = ["AGENTS.md", "CLAUDE.md"]
    private static let iconSize = 48
    private static let maximumIconBytes = 2_000_000
    /// Where a project keeps its icon, best first, as T3 Code looks for it.
    private static let iconPaths = [
        "favicon.svg", "favicon.ico", "favicon.png", "public/favicon.svg", "public/favicon.ico", "public/favicon.png",
        "web/public/favicon.svg", "web/public/favicon.ico", "web/public/favicon.png", "app/favicon.ico",
        "app/icon.svg", "app/icon.png", "src/app/favicon.ico", "src/app/icon.svg", "src/app/icon.png",
        "assets/icon.svg", "assets/icon.png", "assets/logo.svg", "assets/logo.png", ".idea/icon.svg",
        "Resources/AppIcon.icns", "AppIcon.icns", "static/favicon.svg", "static/favicon.png",
    ]

    // MARK: - Variables

    /// Digest of the normalized hosted `origin` URL and checkout subfolder, matching `ChatFolder.repository`.
    public let repositoryFingerprint: String?
    public let webRepository: ChatRepository?
    /// Deterministic root commit SHA from `git rev-list --max-parents=0 HEAD` for originless or mirrored repos.
    public let rootCommitSHA: String?

    // MARK: - Initializers

    public init(
        repositoryFingerprint: String? = nil, rootCommitSHA: String? = nil, webRepository: ChatRepository? = nil
    ) {
        self.repositoryFingerprint = repositoryFingerprint
        self.rootCommitSHA = rootCommitSHA
        self.webRepository = webRepository
    }

    // MARK: - Actions

    @concurrent
    public static func facts(of path: String) async -> ChatFolder {
        let folder = URL(filePath: path, directoryHint: .isDirectory)
        let origin = origin(of: folder)
        return ChatFolder(
            path: path, repository: origin.repositoryFingerprint, webRepository: origin.webRepository,
            icon: icon(of: folder),
            rules: ruleNames.filter { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) })
    }

    /// Reads the repository identity (normalized hosted `origin` fingerprint and root commit fallback) of `path`.
    @concurrent
    public static func identity(of path: String) async -> WorkspaceFolderFacts {
        identity(of: URL(filePath: path, directoryHint: .isDirectory))
    }

    /// Reads the repository identity (normalized hosted `origin` fingerprint and root commit fallback) of `folder`.
    public static func identity(of folder: URL) -> WorkspaceFolderFacts {
        let origin = origin(of: folder)
        return WorkspaceFolderFacts(
            repositoryFingerprint: origin.repositoryFingerprint, rootCommitSHA: rootCommit(of: folder),
            webRepository: origin.webRepository)
    }

    // MARK: - Actions - Repository

    /// Matches two checkouts by normalized hosted `origin` fingerprint, or by `rootCommitSHA` when origin is missing
    /// or differs across mirrors or remote names.
    public func matchesRepository(_ other: WorkspaceFolderFacts) -> Bool {
        if let lhs = repositoryFingerprint, !lhs.isEmpty,
            let rhs = other.repositoryFingerprint, !rhs.isEmpty,
            lhs == rhs
        {
            return true
        }
        if let lhs = rootCommitSHA, !lhs.isEmpty,
            let rhs = other.rootCommitSHA, !rhs.isEmpty
        {
            return lhs == rhs
        }
        return false
    }

    /// Names the repository `folder` is a checkout of and the place in it, the same on every Mac, without saying which.
    static func repository(of folder: URL) -> String? {
        origin(of: folder).repositoryFingerprint
    }

    private static func origin(of folder: URL) -> WorkspaceFolderFacts {
        guard let root = gitRoot(of: folder), let address = remote(in: root.appending(path: ".git")) else {
            return WorkspaceFolderFacts()
        }
        let webRepository = ChatRepository(remoteURL: address)
        guard let remote = hosted(address) else { return WorkspaceFolderFacts(webRepository: webRepository) }
        let place = folder.standardizedFileURL.path.dropFirst(root.path.count)
        let digest = SHA256.hash(data: Data("\(remote)\n\(place)".utf8))
        let fingerprint = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return WorkspaceFolderFacts(repositoryFingerprint: fingerprint, webRepository: webRepository)
    }

    /// Returns the deterministic root commit SHA (`git rev-list --max-parents=0 HEAD`, sorted) for `folder`.
    static func rootCommit(of folder: URL) -> String? {
        guard let root = gitRoot(of: folder),
            let output = try? Git(root.path)("rev-list", "--max-parents=0", "HEAD")
        else { return nil }
        return output.split(whereSeparator: \.isNewline)
            .map(String.init)
            .filter(DelegatedGitTransfer.isValidCommitSHA)
            .sorted()
            .first
    }

    private static func gitRoot(of folder: URL) -> URL? {
        var root = folder.standardizedFileURL
        while root.path != "/" {
            if FileManager.default.fileExists(atPath: root.appending(path: ".git").path) {
                return root
            }
            root.deleteLastPathComponent()
        }
        return nil
    }

    /// The original address of the checkout's origin. A worktree's is with the repository it belongs to.
    private static func remote(in git: URL) -> String? {
        var common = git
        if let link = try? String(contentsOf: git, encoding: .utf8), let path = link.firstMatch(of: /gitdir: (.+)/)?.1 {
            let own = URL(filePath: String(path), relativeTo: git.deletingLastPathComponent())
            let shared = try? String(contentsOf: own.appending(path: "commondir"), encoding: .utf8)
            common =
                shared.map {
                    own.appending(path: $0.trimmingCharacters(in: .whitespacesAndNewlines))
                } ?? own
        }
        guard let config = try? String(contentsOf: common.appending(path: "config"), encoding: .utf8),
            let origin = config.firstMatch(of: /\[remote "origin"\][^\[]*?\n\s*url\s*=\s*(\S+)/)
        else { return nil }
        return String(origin.1)
    }

    /// `address` as its host and path alone, however git was told to reach it, or nil for a folder of this Mac's.
    static func hosted(_ address: String) -> String? {
        let place: Substring? =
            if let url = address.wholeMatch(of: /(?:https?|ssh|git):\/\/(?:[^\/@]*@)?([^\/:]+)(?::\d+)?\/(.+)/) {
                "\(url.1)/\(url.2)"
            } else if let short = address.wholeMatch(of: /(?:[^@\/:]+@)?([^\/:]+):([^\/].*)/) {
                "\(short.1)/\(short.2)"
            } else {
                nil
            }
        guard let place else { return nil }
        let path = place.lowercased().prefix { $0 != "?" && $0 != "#" }
        return String(path).replacing(/(?:\.git)?\/*$/, with: "")
    }

    // MARK: - Actions - Icon

    private static func icon(of folder: URL) -> Data? {
        for path in iconPaths {
            let file = folder.appending(path: path)
            guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maximumIconBytes,
                let image = NSImage(contentsOf: file), image.isValid, let png = png(of: image)
            else { continue }
            return png
        }
        return nil
    }

    private static func png(of image: NSImage) -> Data? {
        guard
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: iconSize, pixelsHigh: iconSize, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: bitmap)
        else { return nil }
        let fit = CGFloat(iconSize) / max(image.size.width, image.size.height, 1)
        let size = CGSize(width: image.size.width * fit, height: image.size.height * fit)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(
            in: CGRect(
                x: (CGFloat(iconSize) - size.width) / 2, y: (CGFloat(iconSize) - size.height) / 2, width: size.width,
                height: size.height))
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:])
    }
}
