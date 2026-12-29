import Darwin
import Foundation
import OhmCore
import XCTest

@testable import Ohm

final class OrbitAskEditorTests: XCTestCase {
    func testFileSafetyBlocksExecutablesBundlesAndExecutableScripts() throws {
        XCTAssertEqual(
            OrbitAskFileSafety.assess(path: "/tmp/lab06.py", isRegularFile: true, isPackage: false, mode: 0o644),
            .regular)
        XCTAssertEqual(
            OrbitAskFileSafety.assess(path: "/tmp/notes.md", isRegularFile: true, isPackage: false, mode: 0o644),
            .regular)
        XCTAssertEqual(
            OrbitAskFileSafety.assess(path: "/tmp/run.sh", isRegularFile: true, isPackage: false, mode: 0o755),
            .executableScript)
        XCTAssertEqual(
            OrbitAskFileSafety.assess(path: "/tmp/helper.py", isRegularFile: true, isPackage: false, mode: 0o700),
            .executableScript)
        XCTAssertEqual(
            OrbitAskFileSafety.assess(path: "/tmp/start.command", isRegularFile: true, isPackage: false, mode: 0o644),
            .executableScript)
        XCTAssertEqual(
            OrbitAskFileSafety.assess(
                path: "/tmp/mystery", isRegularFile: true, isPackage: false, mode: 0o755, hasShebang: true),
            .executableScript)
        XCTAssertEqual(
            OrbitAskFileSafety.assess(
                path: "/tmp/tool", isRegularFile: true, isPackage: false, mode: 0o755, hasShebang: false),
            .executableOrBundle)
        XCTAssertEqual(
            OrbitAskFileSafety.assess(path: "/tmp/Fake.app", isRegularFile: true, isPackage: true, mode: 0o644),
            .executableOrBundle)
        XCTAssertEqual(
            OrbitAskFileSafety.assess(path: "/tmp/site.webloc", isRegularFile: true, isPackage: false, mode: 0o644),
            .executableOrBundle)
        XCTAssertEqual(
            OrbitAskFileSafety.assess(path: "/tmp/dir", isRegularFile: false, isPackage: false, mode: 0o755),
            .notRegular)

        XCTAssertTrue(OrbitAskFileSafety.executableScript.blocksDefaultApp)
        XCTAssertTrue(OrbitAskFileSafety.executableScript.allowsEditor)
        XCTAssertTrue(OrbitAskFileSafety.executableOrBundle.blocksDefaultApp)
        XCTAssertFalse(OrbitAskFileSafety.executableOrBundle.allowsEditor)
        XCTAssertTrue(OrbitAskFileSafety.isRefusedDefaultApp(bundleIdentifier: "com.apple.Terminal"))
        XCTAssertTrue(OrbitAskFileSafety.isRefusedDefaultApp(bundleIdentifier: "com.mitchellh.ghostty"))
        XCTAssertTrue(OrbitAskFileSafety.isRefusedDefaultApp(bundleIdentifier: "com.apple.ScriptEditor2"))
        XCTAssertFalse(OrbitAskFileSafety.isRefusedDefaultApp(bundleIdentifier: "dev.zed.Zed"))
    }

    func testFileSafetyFollowsSymlinkTarget() throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "ohm-editor-safety-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let target = dir.appending(path: "payload")
        try Data([0xCF, 0xFA, 0xED, 0xFE, 0, 0, 0, 0]).write(to: target)
        chmod(target.path, 0o755)
        let alias = dir.appending(path: "notes.txt")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: target)

        XCTAssertEqual(OrbitAskFileSafety.assess(url: alias), .executableOrBundle)
    }

    func testEditorLaunchArgumentsFollowEditorConventions() {
        let zed = OrbitAskEditor.zed.launch(
            for: "/repo/lab06.py", line: 39, column: 5, projectRoot: "/repo",
            executablePath: "/Applications/Zed.app/Contents/MacOS/cli", pathExists: { _ in false })
        XCTAssertEqual(zed.arguments, ["/repo", "/repo/lab06.py:39:5"])

        let zedCollision = OrbitAskEditor.zed.launch(
            for: "/repo/lab06.py", line: 39, column: 5, projectRoot: "/repo",
            executablePath: "/Applications/Zed.app/Contents/MacOS/cli", pathExists: { $0.hasSuffix(":39:5") })
        XCTAssertEqual(zedCollision.arguments, ["/repo", "/repo/lab06.py"])

        let xcode = OrbitAskEditor.xcode.launch(
            for: "/repo/App.swift", line: 42, column: 3, projectRoot: "/repo/App.xcodeproj",
            executablePath: "/Applications/Xcode.app/Contents/Developer/usr/bin/xed")
        XCTAssertEqual(xcode.arguments, ["-p", "/repo/App.xcodeproj", "-l", "42", "/repo/App.swift"])

        let cursor = OrbitAskEditor.cursor.launch(
            for: "/repo/lab06.py", line: 39, column: 2,
            executablePath: "/Applications/Cursor.app/Contents/Resources/app/bin/cursor")
        XCTAssertEqual(cursor.arguments, ["--classic", "--goto", "/repo/lab06.py:39:2"])

        let vscodeFolder = OrbitAskEditor.vscode.launch(
            for: "/repo", isDirectory: true,
            executablePath: "/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code")
        XCTAssertEqual(vscodeFolder.arguments, ["--new-window", "/repo"])

        let idea = OrbitAskEditor.idea.launch(
            for: "/repo/Main.kt", line: 12, column: 4, projectRoot: "/repo",
            executablePath: "/Applications/IntelliJ IDEA.app/Contents/MacOS/idea")
        XCTAssertEqual(idea.arguments, ["/repo", "--line", "12", "--column", "3", "/repo/Main.kt"])

        let bbedit = OrbitAskEditor.bbedit.launch(
            for: "/repo/a.py", line: 7,
            executablePath: "/Applications/BBEdit.app/Contents/Helpers/bbedit")
        XCTAssertEqual(bbedit.arguments, ["+7", "/repo/a.py"])

        let cot = OrbitAskEditor.cotEditor.launch(
            for: "/repo/a.py", line: 7, column: 2,
            executablePath: "/Applications/CotEditor.app/Contents/SharedSupport/bin/cot")
        XCTAssertEqual(cot.arguments, ["--line", "7", "--column", "2", "/repo/a.py"])

        let mate = OrbitAskEditor.textMate.launch(
            for: "/repo/a.py", line: 7, column: 2,
            executablePath: "/Applications/TextMate.app/Contents/Resources/mate")
        XCTAssertEqual(mate.arguments, ["-l", "7:2", "/repo/a.py"])

        XCTAssertEqual(
            OrbitAskEditor.novaURL(for: "/repo/a.py", line: 9, column: 3)?.absoluteString,
            "nova://open/?path=/repo/a.py&line=9&column=3")
    }

    func testChatFileLinkClassificationAndDisplayTitle() throws {
        XCTAssertTrue(try XCTUnwrap(ChatFileLink(target: "/tmp/doc.pdf#page=2")).opensInBrowserTab)
        XCTAssertTrue(try XCTUnwrap(ChatFileLink(target: "/tmp/page.html")).opensInBrowserTab)
        XCTAssertTrue(try XCTUnwrap(ChatFileLink(target: "/tmp/chart.svg")).opensInBrowserTab)
        XCTAssertTrue(try XCTUnwrap(ChatFileLink(target: "/tmp/pic.png")).opensInBrowserTab)
        XCTAssertTrue(try XCTUnwrap(ChatFileLink(target: "/tmp/clip.mp4")).opensInBrowserTab)
        XCTAssertFalse(try XCTUnwrap(ChatFileLink(target: "/tmp/app.ts")).opensInBrowserTab)
        XCTAssertFalse(try XCTUnwrap(ChatFileLink(target: "/tmp/notes.md")).opensInBrowserTab)
        XCTAssertFalse(try XCTUnwrap(ChatFileLink(target: "/tmp/readme.txt")).opensInBrowserTab)
        XCTAssertFalse(try XCTUnwrap(ChatFileLink(target: "/tmp/lab06.py#L39")).opensInBrowserTab)

        let py = try XCTUnwrap(ChatFileLink(target: "/Users/skula/lab06.py#L39"))
        XCTAssertEqual(py.displayTitle(for: "Open lab06.py"), "lab06.py")
        XCTAssertEqual(py.displayTitle(for: "View lab06.py:39"), "lab06.py")
        XCTAssertEqual(py.displayTitle(for: "See the bug in lab06.py"), "See the bug in lab06.py")
        XCTAssertEqual(py.lineSuffix, ":39")
    }
}
