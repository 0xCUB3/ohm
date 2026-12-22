import Foundation
import OhmCore
import Testing

@testable import OhmAgentRuntime

/// The Ask pack says what tools do. Which exist, what they take and what they may do is compiled.
@Suite("Ask pack and the tools Ohm has")
struct AskPackToolTests {
    /// Finds the folder the package's programs are built into, beside its tests.
    private final class Here {}

    @Test("The pack describes exactly the tools Ohm has, and says something for each")
    func describesEveryTool() {
        let names = AgentToolCatalog.allTools.map(\.name)
        #expect(Set(AskPack.current.describedTools) == Set(names))
        for name in names { #expect(!AskPack.current.description(ofTool: name).isEmpty, "\(name)") }
        for prompt in AskPack.Prompt.allCases { #expect(!AskPack.current[prompt].isEmpty, "\(prompt)") }
        for visual in AskPack.Visual.allCases { #expect(!AskPack.current[visual].isEmpty, "\(visual)") }
    }

    @Test("A copy of `ohm` without the files beside it says so in one line and fails, rather than crashing")
    func copyWithoutPackSaysSo() throws {
        let built = Bundle(for: Here.self).bundleURL.deletingLastPathComponent().appending(path: "ohm")
        let folder = FileManager.default.temporaryDirectory.appending(path: "ohm-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = folder.appending(path: "ohm")
        try FileManager.default.copyItem(at: built, to: copy)

        for (program, status) in [(built, 0), (copy, 1)] {
            let process = Process()
            let errors = Pipe()
            process.executableURL = program
            process.arguments = ["skills", "list"]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = errors
            try process.run()
            let said = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            #expect(process.terminationReason == .exit)
            #expect(process.terminationStatus == Int32(status))
            #expect(said.split(separator: "\n").count == status, "\(said)")
        }
    }
}
