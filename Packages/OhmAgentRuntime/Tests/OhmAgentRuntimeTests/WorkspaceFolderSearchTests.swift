import Foundation
import Testing

@testable import OhmAgentRuntime

@Suite("Finding a folder by typing the way to it")
struct WorkspaceFolderSearchTests {
    @Test("Lists what is inside a folder, then only what starts as typed, and never a file, an app or a hidden folder")
    func completesPaths() async throws {
        let root = URL(filePath: "/private/tmp/ohm-folders-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["Kitchen", "kites", "Trip", ".git", "Thing.app"] {
            try FileManager.default.createDirectory(at: root.appending(path: name), withIntermediateDirectories: true)
        }
        try Data().write(to: root.appending(path: "Kit"))
        func names(_ query: String) async -> [String] {
            await WorkspaceFolderSearch.folders(matching: query).map { ($0.path as NSString).lastPathComponent }
        }
        #expect(await names(root.path + "/") == [root.lastPathComponent, "Kitchen", "kites", "Trip"])
        #expect(await names(root.path + "/ki") == ["Kitchen", "kites"])
        #expect(await names(root.path + "/x").isEmpty)
        let top = await WorkspaceFolderSearch.folders(matching: "/User")
        #expect(top == [.init(path: "/Users", isUsable: false)])
    }
}
