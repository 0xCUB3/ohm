import AppKit
import Darwin
import Foundation
import OhmCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Types

/// How a command-line editor launcher encodes a file, line, column, and project folder.
enum OrbitAskEditorLaunchStyle: Equatable, Sendable {
    case goto
    case directPath
    case zed
    case lineColumnZeroBased
    case xcode
    case plusLine
    case lineColumnOneBased
    case dashL
    case novaURL
}

/// The exact executable path and argument vector for opening a file or folder in an editor.
struct OrbitAskEditorLaunch: Equatable, Sendable {
    let executablePath: String
    let arguments: [String]
}

/// Classifies a local file URL before Ohm ever opens it, ensuring agent-written links cannot run programs.
enum OrbitAskFileSafety: Equatable, Sendable {
    // MARK: - Cases

    case regular
    case executableScript
    case executableOrBundle
    case notRegular

    // MARK: - Static Variables

    private static let executableScriptExtensions: Set<String> = [
        "command", "tool",
    ]
    private static let dangerousExtensions: Set<String> = [
        "app", "bundle", "plugin", "prefpane", "saver", "action", "workflow", "xpc", "kext", "qlgenerator",
        "mdimporter", "pkg", "mpkg", "dmg", "sparseimage", "sparsebundle", "terminal", "inetloc", "webloc", "fileloc",
        "url", "scpt", "scptd", "applescript", "osa", "jar", "jnlp", "exe", "bat", "cmd", "msi", "appref-ms",
    ]
    private static let refusedDefaultAppBundles: Set<String> = [
        "com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "net.kovidgoyal.kitty",
        "org.alacritty", "com.github.wez.wezterm", "dev.warp", "dev.warp.warp-stable", "com.apple.scripteditor2",
        "com.apple.automator", "com.apple.shortcuts", "com.apple.installer", "com.apple.diskimagemounter",
        "com.apple.java.javalauncher", "com.apple.coreservices.uiagent",
    ]
    private static let binaryTypes: [UTType] =
        [
            .executable, .unixExecutable, .application, .applicationBundle, .package, .diskImage, .appleScript,
        ] + [UTType("com.apple.installer-package-archive")].compactMap(\.self)

    // MARK: - Computed Properties

    /// True when Ohm must never hand this file to macOS's default application (`NSWorkspace.open(file)`).
    var blocksDefaultApp: Bool { self != .regular }

    /// True when Ohm may open this file as text inside a known code editor (never executing it).
    var allowsEditor: Bool { self == .regular || self == .executableScript }

    // MARK: - Actions

    static func assess(url: URL) -> Self {
        guard ExternalLocalDocument.accepts(url) else { return .notRegular }
        let path = url.standardizedFileURL.path(percentEncoded: false)
        var linkStat = stat()
        guard lstat(path, &linkStat) == 0 else { return .notRegular }
        let resolvedURL = url.standardizedFileURL.resolvingSymlinksInPath()
        let resolvedPath = resolvedURL.path(percentEncoded: false)
        var targetStat = stat()
        guard stat(resolvedPath, &targetStat) == 0 else { return .notRegular }
        guard (targetStat.st_mode & S_IFMT) == S_IFREG else { return .notRegular }

        let linkValues = try? url.resourceValues(forKeys: [.isPackageKey, .isApplicationKey])
        let targetValues = try? resolvedURL.resourceValues(forKeys: [.isPackageKey, .isApplicationKey])
        let isPackage =
            linkValues?.isPackage == true || linkValues?.isApplication == true
            || targetValues?.isPackage == true || targetValues?.isApplication == true
        let hasShebang = startsWithShebang(path: resolvedPath)
        let isBinary = (targetStat.st_mode & 0o111) != 0 && hasBinaryContent(path: resolvedPath)
        if isBinary { return .executableOrBundle }
        let targetAssessment = assess(
            path: resolvedPath,
            isRegularFile: true,
            isPackage: isPackage,
            mode: targetStat.st_mode,
            hasShebang: hasShebang)
        if resolvedPath == path { return targetAssessment }
        let linkAssessment = assess(
            path: path,
            isRegularFile: true,
            isPackage: isPackage,
            mode: targetStat.st_mode,
            hasShebang: hasShebang)
        // Take the stricter classification between the symlink name and its resolved target.
        if targetAssessment == .executableOrBundle || linkAssessment == .executableOrBundle {
            return .executableOrBundle
        }
        if targetAssessment == .executableScript || linkAssessment == .executableScript {
            return .executableScript
        }
        return .regular
    }

    /// Pure classification over file facts, used by both runtime launch checks and unit tests.
    static func assess(
        path: String,
        isRegularFile: Bool,
        isPackage: Bool,
        mode: mode_t,
        hasShebang: Bool = false
    ) -> Self {
        guard isRegularFile else { return .notRegular }
        let filename = (path as NSString).lastPathComponent
        let ext = (filename as NSString).pathExtension.lowercased()
        if isPackage || dangerousExtensions.contains(ext) {
            return .executableOrBundle
        }
        if executableScriptExtensions.contains(ext) {
            return .executableScript
        }
        if let utType = UTType(filenameExtension: ext),
            binaryTypes.contains(where: { utType.conforms(to: $0) })
        {
            return .executableOrBundle
        }
        let hasExecuteBit = (mode & 0o111) != 0
        if hasExecuteBit {
            let isKnownText = ChatFileLink(target: filename)?.isCodeOrText == true
            return (isKnownText || hasShebang) ? .executableScript : .executableOrBundle
        }
        return .regular
    }

    /// Whether a macOS default application bundle ID is a terminal, script runner, installer, or Ohm itself.
    static func isRefusedDefaultApp(bundleIdentifier: String?) -> Bool {
        guard let id = bundleIdentifier?.lowercased(), !id.isEmpty else { return false }
        if let own = Bundle.main.bundleIdentifier?.lowercased(), id == own { return true }
        return refusedDefaultAppBundles.contains { refused in
            id == refused || id.hasPrefix(refused + ".")
        }
    }

    private static func startsWithShebang(path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        guard let prefix = try? handle.read(upToCount: 2), prefix.count == 2 else { return false }
        return prefix[0] == 0x23 && prefix[1] == 0x21
    }

    private static func hasBinaryContent(path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        guard let sample = try? handle.read(upToCount: 512), !sample.isEmpty else { return false }
        return sample.contains(0)
    }
}

/// Self-describing registry of macOS editors and terminals that can open Ohm chat files and folders.
struct OrbitAskEditor: Identifiable, Hashable, Sendable {
    // MARK: - Static Variables

    // Ordered to match T3 Code's discovery order, followed by additional macOS editors.
    static let cursor = Self(
        id: "cursor", title: "Cursor", bundleIdentifiers: ["com.todesktop.230313mzl4w4u92"],
        cliRelativePath: "Contents/Resources/app/bin/cursor", baseArguments: ["--classic"], launchStyle: .goto)
    static let trae = Self(
        id: "trae", title: "Trae", bundleIdentifiers: ["com.trae.app"],
        cliRelativePath: "Contents/Resources/app/bin/trae", launchStyle: .goto)
    static let kiro = Self(
        id: "kiro", title: "Kiro", bundleIdentifiers: ["dev.kiro.desktop"],
        cliRelativePath: "Contents/Resources/app/bin/kiro", baseArguments: ["ide"], launchStyle: .goto)
    static let vscode = Self(
        id: "vscode", title: "VS Code", bundleIdentifiers: ["com.microsoft.VSCode"],
        cliRelativePath: "Contents/Resources/app/bin/code", launchStyle: .goto)
    static let vscodeInsiders = Self(
        id: "vscode-insiders", title: "VS Code Insiders", bundleIdentifiers: ["com.microsoft.VSCodeInsiders"],
        cliRelativePath: "Contents/Resources/app/bin/code-insiders", launchStyle: .goto)
    static let vscodium = Self(
        id: "vscodium", title: "VSCodium", bundleIdentifiers: ["com.visualstudio.code.oss", "com.vscodium"],
        cliRelativePath: "Contents/Resources/app/bin/codium", launchStyle: .goto)
    static let zed = Self(
        id: "zed", title: "Zed",
        bundleIdentifiers: ["dev.zed.Zed", "dev.zed.Zed-Preview", "dev.zed.Zed-Nightly"],
        cliRelativePath: "Contents/MacOS/cli", launchStyle: .zed)
    static let antigravity = Self(
        id: "antigravity", title: "Antigravity",
        bundleIdentifiers: ["com.google.antigravity-ide", "dev.antigravity.ide"],
        cliRelativePath: "Contents/Resources/app/bin/antigravity-ide", launchStyle: .goto)
    static let idea = jetBrains(
        "idea", title: "IntelliJ IDEA",
        bundleIdentifiers: ["com.jetbrains.intellij", "com.jetbrains.intellij.ce"])
    private static let jetBrainsEditors: [Self] = [
        idea,
        jetBrains("aqua", title: "Aqua", bundleIdentifiers: ["com.jetbrains.aqua"]),
        jetBrains("clion", title: "CLion", bundleIdentifiers: ["com.jetbrains.CLion"]),
        jetBrains("datagrip", title: "DataGrip", bundleIdentifiers: ["com.jetbrains.datagrip"]),
        jetBrains("dataspell", title: "DataSpell", bundleIdentifiers: ["com.jetbrains.dataspell"]),
        jetBrains("goland", title: "GoLand", bundleIdentifiers: ["com.jetbrains.goland"]),
        jetBrains("phpstorm", title: "PhpStorm", bundleIdentifiers: ["com.jetbrains.PhpStorm"]),
        jetBrains(
            "pycharm", title: "PyCharm",
            bundleIdentifiers: ["com.jetbrains.pycharm", "com.jetbrains.pycharm.ce"]),
        jetBrains("rider", title: "Rider", bundleIdentifiers: ["com.jetbrains.rider"]),
        jetBrains("rubymine", title: "RubyMine", bundleIdentifiers: ["com.jetbrains.rubymine"]),
        jetBrains("rustrover", title: "RustRover", bundleIdentifiers: ["com.jetbrains.rustrover"]),
        jetBrains("webstorm", title: "WebStorm", bundleIdentifiers: ["com.jetbrains.WebStorm"]),
    ]

    private static func jetBrains(_ id: String, title: String, bundleIdentifiers: [String]) -> Self {
        Self(
            id: id, title: title, bundleIdentifiers: bundleIdentifiers,
            cliRelativePath: "Contents/MacOS/\(id)", launchStyle: .lineColumnZeroBased)
    }
    static let devin = Self(
        id: "devin", title: "Devin", bundleIdentifiers: ["ai.cognition.devin-desktop"],
        cliRelativePath: "Contents/Resources/app/bin/devin-desktop", launchStyle: .goto)
    static let xcode = Self(
        id: "xcode", title: "Xcode", bundleIdentifiers: ["com.apple.dt.Xcode"],
        cliRelativePath: "Contents/Developer/usr/bin/xed", launchStyle: .xcode)
    static let sublimeText = Self(
        id: "sublime", title: "Sublime Text", bundleIdentifiers: ["com.sublimetext.4", "com.sublimetext.3"],
        cliRelativePath: "Contents/SharedSupport/bin/subl", launchStyle: .directPath)
    static let windsurf = Self(
        id: "windsurf", title: "Windsurf", bundleIdentifiers: ["com.exafunction.windsurf"],
        cliRelativePath: "Contents/Resources/app/bin/windsurf", launchStyle: .goto)
    static let nova = Self(
        id: "nova", title: "Nova", bundleIdentifiers: ["com.panic.Nova"],
        cliRelativePath: "Contents/SharedSupport/nova", launchStyle: .novaURL)
    static let bbedit = Self(
        id: "bbedit", title: "BBEdit", bundleIdentifiers: ["com.barebones.bbedit"],
        cliRelativePath: "Contents/Helpers/bbedit", launchStyle: .plusLine)
    static let cotEditor = Self(
        id: "coteditor", title: "CotEditor", bundleIdentifiers: ["com.coteditor.CotEditor"],
        cliRelativePath: "Contents/SharedSupport/bin/cot", launchStyle: .lineColumnOneBased)
    static let textMate = Self(
        id: "textmate", title: "TextMate", bundleIdentifiers: ["com.macromates.TextMate"],
        cliRelativePath: "Contents/Resources/mate", launchStyle: .dashL)

    static let ghostty = Self(
        id: "ghostty", title: "Ghostty", bundleIdentifiers: ["com.mitchellh.ghostty"],
        cliRelativePath: nil, launchStyle: .directPath, isTerminal: true)
    static let terminal = Self(
        id: "terminal", title: "Terminal", bundleIdentifiers: ["com.apple.Terminal"],
        cliRelativePath: nil, launchStyle: .directPath, isTerminal: true)

    static let allEditors: [Self] =
        [cursor, trae, kiro, vscode, vscodeInsiders, vscodium, zed, antigravity]
        + jetBrainsEditors
        + [devin, xcode, sublimeText, windsurf, nova, bbedit, cotEditor, textMate]

    static let allTerminals: [Self] = [ghostty, terminal]

    // MARK: - Variables

    let id: String
    let title: String
    let bundleIdentifiers: [String]
    let cliRelativePath: String?
    var baseArguments: [String] = []
    let launchStyle: OrbitAskEditorLaunchStyle
    var isTerminal = false

    // MARK: - Actions

    static func editor(id: String) -> Self? {
        allEditors.first { $0.id == id }
    }

    /// Builds the direct argv launch for opening `targetPath` at an optional 1-based line and column.
    /// Never builds a shell command string.
    func launch(
        for targetPath: String,
        isDirectory: Bool = false,
        line: Int? = nil,
        column: Int? = nil,
        projectRoot: String? = nil,
        executablePath: String,
        pathExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> OrbitAskEditorLaunch {
        let clampedLine = line.map { max(1, $0) }
        let clampedColumn = clampedLine == nil ? nil : column.map { max(1, $0) }
        let positionedTarget: String = {
            guard let clampedLine else { return targetPath }
            if let clampedColumn { return "\(targetPath):\(clampedLine):\(clampedColumn)" }
            return "\(targetPath):\(clampedLine)"
        }()
        let cleanProject = projectRoot.flatMap { root -> String? in
            guard !root.isEmpty, root != targetPath else { return nil }
            return root
        }

        let styleArgs: [String]
        switch launchStyle {
        case .goto:
            if isDirectory {
                styleArgs = ["--new-window", targetPath]
            } else if clampedLine != nil,
                targetPath.split(separator: ":").contains(where: { Int($0) != nil })
            {
                styleArgs = [targetPath]
            } else if clampedLine != nil {
                styleArgs = ["--goto", positionedTarget]
            } else {
                styleArgs = [targetPath]
            }
        case .zed:
            if isDirectory {
                styleArgs = [targetPath]
            } else {
                // Zed treats existing `path:line[:col]` filenames as literal files, so drop position on collision.
                let hasCollision =
                    clampedLine != nil
                    && (targetPath.contains(/:\d+(?=:|$)/) || pathExists(positionedTarget))
                let fileArg = hasCollision ? targetPath : positionedTarget
                if let cleanProject {
                    styleArgs = [cleanProject, fileArg]
                } else {
                    styleArgs = [fileArg]
                }
            }
        case .directPath:
            if isDirectory {
                styleArgs = [targetPath]
            } else if let cleanProject {
                styleArgs = [cleanProject, positionedTarget]
            } else {
                styleArgs = [positionedTarget]
            }
        case .lineColumnZeroBased:
            guard let clampedLine else {
                styleArgs = [targetPath]
                break
            }
            var args: [String] = []
            if let cleanProject { args.append(cleanProject) }
            args += ["--line", String(clampedLine)]
            if let clampedColumn { args += ["--column", String(max(0, clampedColumn - 1))] }
            args.append(targetPath)
            styleArgs = args
        case .xcode:
            var args: [String] = []
            if !isDirectory, let cleanProject { args += ["-p", cleanProject] }
            if let clampedLine { args += ["-l", String(clampedLine)] }
            args.append(targetPath)
            styleArgs = args
        case .plusLine:
            if let clampedLine {
                styleArgs = ["+\(clampedLine)", targetPath]
            } else {
                styleArgs = [targetPath]
            }
        case .lineColumnOneBased:
            var args: [String] = []
            if let clampedLine { args += ["--line", String(clampedLine)] }
            if let clampedColumn { args += ["--column", String(clampedColumn)] }
            args.append(targetPath)
            styleArgs = args
        case .dashL:
            if let clampedLine {
                let spec = clampedColumn.map { "\(clampedLine):\($0)" } ?? String(clampedLine)
                styleArgs = ["-l", spec, targetPath]
            } else {
                styleArgs = [targetPath]
            }
        case .novaURL:
            styleArgs = [targetPath]
        }

        return OrbitAskEditorLaunch(executablePath: executablePath, arguments: baseArguments + styleArgs)
    }

    /// Builds a `nova://open` URL when opening a file at a line number in Nova.
    static func novaURL(for targetPath: String, line: Int?, column: Int?) -> URL? {
        var components = URLComponents()
        components.scheme = "nova"
        components.host = "open"
        components.path = "/"
        var items = [URLQueryItem(name: "path", value: targetPath)]
        if let line { items.append(URLQueryItem(name: "line", value: String(max(1, line)))) }
        if line != nil, let column { items.append(URLQueryItem(name: "column", value: String(max(1, column)))) }
        components.queryItems = items
        return components.url
    }
}

/// Discovers installed editors and terminals on this Mac, remembers the user's choice, launches files safely,
/// and builds Finder-style file context menus.
@MainActor
final class OrbitAskEditorStore {
    // MARK: - Static Variables

    static let shared = OrbitAskEditorStore()
    static let preferredEditorKey = "ohm.ask.preferredEditor"

    // MARK: - Types

    struct InstalledApp: Identifiable, Hashable {
        let id: String
        let title: String
        let url: URL
        let editor: OrbitAskEditor?
        let bundleIdentifier: String?
    }

    struct FileMenuActions {
        var openInTab: (() -> Void)?
        var quickLook: () -> Void
        var showChanges: (() -> Void)?
        var share: ((URL) -> Void)?
    }

    // MARK: - Variables

    private let defaults: UserDefaults
    private var iconCache: [String: NSImage] = [:]

    // MARK: - Initializers

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    // MARK: - Actions - Discovery & Preference

    var preferredEditorID: String? {
        get { defaults.string(forKey: Self.preferredEditorKey) }
        set { defaults.set(newValue, forKey: Self.preferredEditorKey) }
    }

    var installedEditors: [InstalledApp] {
        OrbitAskEditor.allEditors.compactMap(installedApp(for:))
    }

    var installedTerminals: [InstalledApp] {
        OrbitAskEditor.allTerminals.compactMap(installedApp(for:))
    }

    func installedApp(for editor: OrbitAskEditor) -> InstalledApp? {
        for bundleID in editor.bundleIdentifiers {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                return InstalledApp(
                    id: editor.id, title: editor.title, url: url, editor: editor, bundleIdentifier: bundleID)
            }
        }
        return nil
    }

    /// Returns the user's remembered editor if still installed, otherwise the first installed editor in T3's order.
    func defaultEditor() -> InstalledApp? {
        if let savedID = preferredEditorID, let editor = OrbitAskEditor.editor(id: savedID),
            let app = installedApp(for: editor)
        {
            return app
        }
        return installedEditors.first
    }

    /// Resolves the primary app for opening `file`: remembered editor, first installed editor, or a safe macOS default.
    func primaryApp(for file: URL) -> InstalledApp? {
        if let editor = defaultEditor() { return editor }
        let safety = OrbitAskFileSafety.assess(url: file)
        guard !safety.blocksDefaultApp,
            let appURL = NSWorkspace.shared.urlForApplication(toOpen: file)
        else { return nil }
        let bundle = Bundle(url: appURL)
        let bundleID = bundle?.bundleIdentifier
        guard !OrbitAskFileSafety.isRefusedDefaultApp(bundleIdentifier: bundleID) else { return nil }
        let name = appURL.deletingPathExtension().lastPathComponent
        return InstalledApp(
            id: bundleID ?? appURL.path, title: name, url: appURL, editor: nil, bundleIdentifier: bundleID)
    }

    /// All apps for an "Open With" submenu: installed editors first, then safe apps macOS offers for this file.
    func openWithApps(for file: URL) -> [InstalledApp] {
        let safety = OrbitAskFileSafety.assess(url: file)
        guard safety != .notRegular else { return [] }
        var seenBundles = Set<String>()
        var seenPaths = Set<String>()
        var results: [InstalledApp] = []

        func append(_ app: InstalledApp) {
            let path = app.url.standardizedFileURL.path
            guard seenPaths.insert(path).inserted else { return }
            if let bid = app.bundleIdentifier?.lowercased(), !seenBundles.insert(bid).inserted { return }
            results.append(app)
        }

        if safety.allowsEditor {
            for editor in installedEditors { append(editor) }
        }
        if !safety.blocksDefaultApp {
            for appURL in NSWorkspace.shared.urlsForApplications(toOpen: file) {
                let bundleID = Bundle(url: appURL)?.bundleIdentifier
                guard !OrbitAskFileSafety.isRefusedDefaultApp(bundleIdentifier: bundleID) else { continue }
                let matchingEditor = OrbitAskEditor.allEditors.first {
                    guard let bundleID else { return false }
                    return $0.bundleIdentifiers.contains(bundleID)
                }
                let title = matchingEditor?.title ?? appURL.deletingPathExtension().lastPathComponent
                append(
                    InstalledApp(
                        id: matchingEditor?.id ?? bundleID ?? appURL.path,
                        title: title,
                        url: appURL,
                        editor: matchingEditor,
                        bundleIdentifier: bundleID))
            }
        }
        return results
    }

    // MARK: - Actions - Icons

    func icon(forFileAt path: String, size: CGFloat = 16) -> NSImage {
        let key = "file:\(path):\(Int(size))"
        if let cached = iconCache[key] { return cached }
        let raw: NSImage
        if FileManager.default.fileExists(atPath: path) {
            raw = NSWorkspace.shared.icon(forFile: path)
        } else {
            let ext = (path as NSString).pathExtension
            if let type = UTType(filenameExtension: ext) {
                raw = NSWorkspace.shared.icon(for: type)
            } else {
                raw = NSWorkspace.shared.icon(for: .data)
            }
        }
        let sized = Self.resized(raw, to: size)
        cache(sized, for: key)
        return sized
    }

    func icon(forAppAt url: URL, size: CGFloat = 16) -> NSImage {
        let key = "app:\(url.path):\(Int(size))"
        if let cached = iconCache[key] { return cached }
        let sized = Self.resized(NSWorkspace.shared.icon(forFile: url.path), to: size)
        cache(sized, for: key)
        return sized
    }

    private func cache(_ image: NSImage, for key: String) {
        if iconCache.count > 256 { iconCache.removeAll() }
        iconCache[key] = image
    }

    private static func resized(_ image: NSImage, to size: CGFloat) -> NSImage {
        let copy = (image.copy() as? NSImage) ?? image
        copy.size = NSSize(width: size, height: size)
        return copy
    }

    // MARK: - Actions - Launching

    @discardableResult
    func open(
        _ file: URL,
        line: Int? = nil,
        column: Int? = nil,
        workspacePath: String? = nil,
        in app: InstalledApp? = nil,
        rememberChoice: Bool = false
    ) -> Bool {
        let safety = OrbitAskFileSafety.assess(url: file)
        guard safety != .notRegular else { return false }

        let targetApp = app ?? primaryApp(for: file)
        guard let targetApp else {
            NSWorkspace.shared.activateFileViewerSelecting([file])
            return true
        }
        if rememberChoice, let editor = targetApp.editor, !editor.isTerminal {
            preferredEditorID = editor.id
        }

        if safety == .executableOrBundle {
            NSWorkspace.shared.activateFileViewerSelecting([file])
            return true
        }
        guard safety.allowsEditor || (!safety.blocksDefaultApp && targetApp.editor == nil) else {
            NSWorkspace.shared.activateFileViewerSelecting([file])
            return true
        }
        if safety.blocksDefaultApp, targetApp.editor == nil {
            NSWorkspace.shared.activateFileViewerSelecting([file])
            return true
        }

        let targetPath = file.standardizedFileURL.path(percentEncoded: false)
        if let editor = targetApp.editor {
            if editor.launchStyle == .novaURL, line != nil,
                let novaURL = OrbitAskEditor.novaURL(for: targetPath, line: line, column: column)
            {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                NSWorkspace.shared.open([novaURL], withApplicationAt: targetApp.url, configuration: configuration)
                return true
            }
            if let cliRelative = editor.cliRelativePath {
                let executablePath = targetApp.url.appending(path: cliRelative).path(percentEncoded: false)
                if FileManager.default.isExecutableFile(atPath: executablePath) {
                    let projectRoot: String?
                    if editor.launchStyle == .xcode {
                        projectRoot = Self.nearestXcodeProject(for: file, in: workspacePath)
                    } else {
                        projectRoot = Self.existingDirectory(workspacePath)
                    }
                    let launch = editor.launch(
                        for: targetPath,
                        isDirectory: false,
                        line: line,
                        column: column,
                        projectRoot: projectRoot,
                        executablePath: executablePath)
                    if Self.spawn(launch) { return true }
                }
            }
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([file], withApplicationAt: targetApp.url, configuration: configuration)
        return true
    }

    func openFolder(_ folder: URL, in app: InstalledApp, rememberChoice: Bool = true) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path(percentEncoded: false), isDirectory: &isDir),
            isDir.boolValue
        else { return }
        if rememberChoice, let editor = app.editor, !editor.isTerminal {
            preferredEditorID = editor.id
        }
        let targetPath = folder.standardizedFileURL.path(percentEncoded: false)
        if let editor = app.editor, !editor.isTerminal, let cliRelative = editor.cliRelativePath {
            let executablePath = app.url.appending(path: cliRelative).path(percentEncoded: false)
            if FileManager.default.isExecutableFile(atPath: executablePath) {
                let launch = editor.launch(
                    for: targetPath, isDirectory: true, executablePath: executablePath)
                if Self.spawn(launch) { return }
            }
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([folder], withApplicationAt: app.url, configuration: configuration)
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func copyFile(_ file: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([file as NSURL])
    }

    /// Launches the editor CLI directly using argv without invoking a shell.
    private static func spawn(_ launch: OrbitAskEditorLaunch) -> Bool {
        let process = Process()
        process.executableURL = URL(filePath: launch.executablePath)
        process.arguments = launch.arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            return true
        } catch {
            return false
        }
    }

    private static func existingDirectory(_ path: String?) -> String? {
        guard let path, path.hasPrefix("/") else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return nil }
        return URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL.path(percentEncoded: false)
    }

    private static func nearestXcodeProject(for file: URL, in workspacePath: String?) -> String? {
        guard let root = existingDirectory(workspacePath) else { return nil }
        let rootURL = URL(filePath: root, directoryHint: .isDirectory)
        let fm = FileManager.default
        if let items = try? fm.contentsOfDirectory(
            at: rootURL, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        {
            if let workspace = items.first(where: { $0.pathExtension == "xcworkspace" }) {
                return workspace.path(percentEncoded: false)
            }
            if let project = items.first(where: { $0.pathExtension == "xcodeproj" }) {
                return project.path(percentEncoded: false)
            }
            if let package = items.first(where: { $0.lastPathComponent == "Package.swift" }) {
                return package.path(percentEncoded: false)
            }
        }
        return nil
    }

    // MARK: - Actions - Menus

    fileprivate enum FileMenuEntry {
        case action(title: String, symbol: String? = nil, image: NSImage? = nil, handler: () -> Void)
        case submenu(title: String, symbol: String, items: [FileMenuEntry])
        case separator
        case share(URL, handler: ((URL) -> Void)?)
    }

    fileprivate func fileMenuEntries(
        for file: URL,
        link: ChatFileLink?,
        workspacePath: String?,
        isRemote: Bool,
        actions: FileMenuActions,
        includeShare: Bool = true
    ) -> [FileMenuEntry] {
        let path = isRemote ? (link?.path ?? file.path) : file.standardizedFileURL.path(percentEncoded: false)
        let filename = link?.filename ?? file.lastPathComponent
        let exists = !isRemote && FileManager.default.fileExists(atPath: path)
        let safety = exists ? OrbitAskFileSafety.assess(url: file) : .notRegular
        let opensInTab = link?.opensInBrowserTab == true
        let primary = exists && !opensInTab && safety.allowsEditor ? primaryApp(for: file) : nil
        let openAction: (InstalledApp) -> () -> Void = { [weak self] app in
            {
                self?.open(
                    file,
                    line: link?.lineRange?.lowerBound,
                    column: link?.column,
                    workspacePath: workspacePath,
                    in: app,
                    rememberChoice: true)
            }
        }

        var entries: [FileMenuEntry] = []
        if let openInTab = actions.openInTab, exists, opensInTab {
            entries.append(
                .action(title: String(localized: "Open in New Tab"), symbol: "plus.square", handler: openInTab))
        } else if let primary {
            entries.append(
                .action(
                    title: String(localized: "Open in \(primary.title)"),
                    image: icon(forAppAt: primary.url),
                    handler: openAction(primary)))
        }
        if exists {
            let apps = openWithApps(for: file)
            if !apps.isEmpty {
                entries.append(
                    .submenu(
                        title: String(localized: "Open With"),
                        symbol: "arrow.up.forward.app",
                        items: apps.map { app in
                            .action(title: app.title, image: icon(forAppAt: app.url), handler: openAction(app))
                        }))
            }
        }
        entries.append(.action(title: String(localized: "Quick Look"), symbol: "eye", handler: actions.quickLook))
        if let showChanges = actions.showChanges {
            entries.append(
                .action(
                    title: String(localized: "Show Changes"), symbol: "plus.forwardslash.minus", handler: showChanges))
        }
        if exists {
            entries.append(
                .action(title: String(localized: "Show in Finder"), symbol: "folder") { [weak self] in
                    self?.revealInFinder(file)
                })
        }
        entries.append(.separator)
        if exists {
            entries.append(
                .action(title: String(localized: "Copy"), symbol: "doc.on.doc") { [weak self] in
                    self?.copyFile(file)
                })
        }
        entries.append(
            .action(title: String(localized: "Copy Path"), symbol: "link") { OrbitAskMarkdownView.copyString(path) })
        entries.append(
            .action(title: String(localized: "Copy Name"), symbol: "textformat") {
                OrbitAskMarkdownView.copyString(filename)
            })
        if exists, includeShare {
            entries.append(.separator)
            entries.append(.share(file, handler: actions.share))
        }
        return entries
    }

    /// Builds a Finder-style `NSMenu` for a file link in a reply (no Quote, Search With Google, Speech, or Services).
    func fileContextMenu(
        for file: URL,
        link: ChatFileLink,
        workspacePath: String?,
        isRemote: Bool,
        actions: FileMenuActions
    ) -> NSMenu {
        Self.makeNSMenu(
            from: fileMenuEntries(
                for: file, link: link, workspacePath: workspacePath, isRemote: isRemote, actions: actions,
                includeShare: actions.share != nil))
    }

    private static func makeNSMenu(from entries: [FileMenuEntry]) -> NSMenu {
        let menu = NSMenu()
        for entry in entries {
            switch entry {
            case .separator:
                menu.addItem(.separator())
            case .action(let title, let symbol, let image, let handler):
                let item = MenuClosureItem(title: title, handler: handler)
                item.image = image ?? symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
                menu.addItem(item)
            case .submenu(let title, let symbol, let items):
                let item = MenuClosureItem(title: title, handler: nil)
                item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                item.submenu = makeNSMenu(from: items)
                menu.addItem(item)
            case .share(let url, let handler):
                guard let handler else { continue }
                let item = MenuClosureItem(title: String(localized: "Share…")) { handler(url) }
                item.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
                menu.addItem(item)
            }
        }
        return menu
    }
}

private final class MenuClosureItem: NSMenuItem {
    private let handler: (() -> Void)?

    init(title: String, handler: (() -> Void)?) {
        self.handler = handler
        super.init(title: title, action: handler == nil ? nil : #selector(invoke), keyEquivalent: "")
        if handler != nil { target = self }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func invoke() { handler?() }
}

/// Reusable SwiftUI submenu for opening a chat's folder in an installed editor, terminal, or Finder.
struct OrbitAskOpenFolderMenu: View {
    let path: String

    private var folderURL: URL {
        URL(filePath: path, directoryHint: .isDirectory)
    }

    var body: some View {
        let store = OrbitAskEditorStore.shared
        let editors = store.installedEditors
        let terminals = store.installedTerminals
        Menu {
            Group {
                ForEach(editors) { app in
                    Button {
                        store.openFolder(folderURL, in: app, rememberChoice: true)
                    } label: {
                        Label {
                            Text(verbatim: app.title)
                        } icon: {
                            Image(nsImage: store.icon(forAppAt: app.url))
                        }
                    }
                }
                if !editors.isEmpty && !terminals.isEmpty {
                    Divider()
                }
                ForEach(terminals) { app in
                    Button {
                        store.openFolder(folderURL, in: app, rememberChoice: false)
                    } label: {
                        Label {
                            Text(verbatim: app.title)
                        } icon: {
                            Image(nsImage: store.icon(forAppAt: app.url))
                        }
                    }
                }
                Divider()
                Button("Finder", systemImage: "folder") {
                    store.revealInFinder(folderURL)
                }
            }
            .labelStyle(.titleAndIcon)
        } label: {
            Label("Open in", systemImage: "arrow.up.forward.app")
        }
    }
}

/// Reusable SwiftUI context-menu items matching the Finder-style file menu for SwiftUI rows like made files.
struct OrbitAskFileContextMenuItems: View {
    let file: URL
    var workspacePath: String?
    var onOpenInTab: (() -> Void)?
    var onQuickLook: () -> Void
    var onShowChanges: (() -> Void)?

    var body: some View {
        let entries = OrbitAskEditorStore.shared.fileMenuEntries(
            for: file,
            link: ChatFileLink(url: file),
            workspacePath: workspacePath,
            isRemote: false,
            actions: .init(openInTab: onOpenInTab, quickLook: onQuickLook, showChanges: onShowChanges))
        Group {
            ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                row(for: entry)
            }
        }
        .labelStyle(.titleAndIcon)
    }

    @ViewBuilder
    private func row(for entry: OrbitAskEditorStore.FileMenuEntry) -> some View {
        switch entry {
        case .separator:
            Divider()
        case .action(let title, let symbol, let image, let handler):
            actionButton(title: title, symbol: symbol, image: image, handler: handler)
        case .submenu(let title, let symbol, let items):
            Menu {
                Group {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        if case .action(let itemTitle, let itemSymbol, let itemImage, let handler) = item {
                            actionButton(title: itemTitle, symbol: itemSymbol, image: itemImage, handler: handler)
                        }
                    }
                }
                .labelStyle(.titleAndIcon)
            } label: {
                Label(title, systemImage: symbol)
            }
        case .share(let url, _):
            ShareLink(item: url) {
                Label("Share…", systemImage: "square.and.arrow.up")
            }
        }
    }

    private func actionButton(title: String, symbol: String?, image: NSImage?, handler: @escaping () -> Void)
        -> some View
    {
        Button(action: handler) {
            Label {
                Text(verbatim: title)
            } icon: {
                if let image {
                    Image(nsImage: image)
                } else if let symbol {
                    Image(systemName: symbol)
                }
            }
        }
    }
}
