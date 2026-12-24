import Foundation
import OhmAgentRuntime
import OhmMemory
import Testing

@Suite("iPad handwriting turn context")
struct HandwritingContextTests {
    @Test("Includes scratchpad instruction only when handwriting is supported outside Private Spaces")
    func handwritingContext() {
        let withPad = OhmContextLayer.turnContext(
            pageTitle: nil, pageAddress: nil, memory: .empty,
            isPrivateSpace: false, supportsHandwriting: true)
        #expect(withPad?.contains("[scratchpad]") == true)

        let withoutPad = OhmContextLayer.turnContext(
            pageTitle: nil, pageAddress: nil, memory: .empty,
            isPrivateSpace: false, supportsHandwriting: false)
        #expect(withoutPad == nil)

        let privatePad = OhmContextLayer.turnContext(
            pageTitle: nil, pageAddress: nil, memory: .empty,
            isPrivateSpace: true, supportsHandwriting: true)
        #expect(privatePad == nil)
    }
}
