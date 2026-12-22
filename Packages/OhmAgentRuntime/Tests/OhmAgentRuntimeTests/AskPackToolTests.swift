import Foundation
import OhmCore
import Testing

@testable import OhmAgentRuntime

/// The Ask pack says what tools do. Which exist, what they take and what they may do is compiled.
@Suite("Ask pack and the tools Ohm has")
struct AskPackToolTests {
    @Test("The pack describes exactly the tools Ohm has, and says something for each")
    func describesEveryTool() {
        let names = AgentToolCatalog.allTools.map(\.name)
        #expect(Set(AskPack.current.describedTools) == Set(names))
        for name in names { #expect(!AskPack.current.description(ofTool: name).isEmpty, "\(name)") }
        for prompt in AskPack.Prompt.allCases { #expect(!AskPack.current[prompt].isEmpty, "\(prompt)") }
        for visual in AskPack.Visual.allCases { #expect(!AskPack.current[visual].isEmpty, "\(visual)") }
    }
}
