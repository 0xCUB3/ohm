import Foundation
import Testing

@testable import OhmCore

@Suite("Agent step work")
struct AgentStepWorkTests {
    @Test("A change says which lines went and came, with their numbers")
    func change() {
        let old = (1...20).map { "line \($0)" }.joined(separator: "\n") + "\n"
        let new = old.replacingOccurrences(of: "line 2\n", with: "line two\n") + "line 21\n"
        let change = AgentFileChange(path: "/a", from: old, to: new)
        #expect(change.additions == 2 && change.deletions == 1)
        #expect(change.lines.filter { $0.kind == .gap }.count == 1)
        #expect(change.lines.first { $0.kind == .removed } == .init(kind: .removed, text: "line 2", old: 2))
        #expect(change.lines.last == .init(kind: .added, text: "line 21", new: 21))
        #expect(AgentFileChange(path: "/a", from: old, to: old).lines.isEmpty)
    }

    @Test("Part of a file has no line numbers, and a patch loses its file names")
    func parts() {
        let part = AgentFileChange(path: "/a", from: "x", to: "y", isPart: true)
        #expect(part.lines.allSatisfy { $0.old == nil && $0.new == nil })
        let named = AgentFileChange(path: "/a", kind: .changed, patch: "--- a/a\n+++ b/a\n@@ -4,1 +4,1 @@\n-x\n+y\n")
        #expect(named.additions == 1 && named.deletions == 1)
        #expect(named.lines.last?.new == 4)
    }

    @Test("A command is told by what it does, not by what it sets up first")
    func headline() {
        let cases = [
            ("cd some/folder && python3 check.py", "python3 check.py"),
            ("cd \"a b\"; FOO=1 BAR='x y' swift test\necho done", "swift test"),
            ("set -euo pipefail\n# Build it\nmake all", "make all"),
            ("cd some/folder", "cd some/folder"), ("KEY=value", "KEY=value"), ("ls -la", "ls -la"),
        ]
        for (command, headline) in cases { #expect(AgentStepWork(command: command).headline == headline) }
    }

    @Test("Output past what a step keeps loses its beginning, never its end")
    func longOutput() {
        var work = AgentStepWork()
        for number in 0..<60_000 { work.append(output: "line \(number)\n") }
        #expect(work.isOutputCut)
        #expect(work.output?.hasSuffix("line 59999\n") == true)
        #expect(work.output?.hasPrefix("line ") == true)
    }
}
