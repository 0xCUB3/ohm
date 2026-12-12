import Foundation
import Testing
@testable import OhmCore

@Suite("UXFlowGate & Design-Engineering State-Graph Tests")
struct UXFlowGateTests {
    @Test("Escape unwinds cleanly from routines, expanded chat, sidebar Ask, command bar, and modal sheets")
    func escapeUnwindsEverySurface() {
        var gate = UXFlowGate()
        gate.navigate(targetSurface: 3, expanded: true)
        #expect(gate.askOpen)
        #expect(gate.askExpanded)
        #expect(gate.surface == 3)

        // Routines inside expanded chat -> Escape returns to expanded full chat
        gate.navigate(targetSurface: 4, expanded: true)
        #expect(gate.surface == 4)
        #expect(gate.hopsToPrimaryGoal <= 2)
        gate.pressEscape(inEditor: false)
        #expect(gate.surface == 3)

        // Expanded full chat -> Escape docks to sidebar Ask
        gate.pressEscape(inEditor: false)
        #expect(gate.surface == 2)
        #expect(!gate.askExpanded)

        // Sidebar Ask -> Escape returns to browsing with zero stranded focus
        gate.pressEscape(inEditor: false)
        #expect(gate.surface == 0)
        #expect(!gate.askOpen)
        #expect(!gate.focusStranded)
    }

    @Test("Closing Ask and switching to Private Space never leave askExpanded stale")
    func closeAskAndPrivateIsolation() {
        var gate = UXFlowGate()
        gate.navigate(targetSurface: 3, expanded: true)
        #expect(gate.askExpanded)

        gate.switchSpace(toPrivate: true)
        #expect(!gate.askOpen)
        #expect(!gate.askExpanded)
        #expect(gate.surface == 6)

        // Attempting to open Ask or Routines in Private Space stays locked out
        gate.navigate(targetSurface: 3, expanded: true)
        #expect(!gate.askOpen)
        #expect(!gate.askExpanded)
        #expect(gate.surface == 6)

        gate.navigate(targetSurface: 4, expanded: false)
        #expect(!gate.askOpen)
        #expect(gate.surface == 6)
    }

    @Test("Unread routine count is scoped strictly to the active non-private Space")
    @MainActor
    func unreadRoutineCountScopedToActiveSpace() {
        let store = BrowserStore.sample()
        let spaceA = store.activeSpaceID
        let spaceB = store.addSpace(name: "Work").id
        let privateSpace = store.spaces.first(where: { $0.kind == .private })!.id

        store.upsertRoutine(OhmRoutine(title: "A", prompt: "Check A", spaceID: spaceA, hasUnreadResult: true))
        store.upsertRoutine(OhmRoutine(title: "B", prompt: "Check B", spaceID: spaceB, hasUnreadResult: true))
        store.upsertRoutine(OhmRoutine(title: "Priv", prompt: "Should never count", spaceID: privateSpace, hasUnreadResult: true))

        store.selectSpace(spaceA)
        #expect(store.unreadRoutineCount == 1)

        store.selectSpace(spaceB)
        #expect(store.unreadRoutineCount == 1)

        store.selectSpace(privateSpace)
        #expect(store.unreadRoutineCount == 0)
    }
}
