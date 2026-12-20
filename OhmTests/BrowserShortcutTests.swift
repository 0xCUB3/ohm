import AppKit
import XCTest

@testable import Ohm

final class BrowserShortcutTests: XCTestCase {
    @MainActor
    func testNativeDispatchUsesCurrentOverridesAndLeavesDisabledCommandsToTheResponder() throws {
        let store = BrowserShortcutStore()
        let event = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero,
                modifierFlags: [.command, .shift], timestamp: 0, windowNumber: 0, context: nil,
                characters: "i", charactersIgnoringModifiers: "i", isARepeat: false, keyCode: 34))
        XCTAssertEqual(store.command(for: event, isEnabled: { _ in true }), .toggleDeveloperToolbar)
        XCTAssertNil(store.command(for: event, isEnabled: { _ in false }))
        store.clearShortcut(for: .toggleDeveloperToolbar)
        XCTAssertNil(store.command(for: event, isEnabled: { _ in true }))
        XCTAssertTrue(
            store.assign(BrowserShortcut(key: .character("i"), modifiers: [.command, .shift]), to: .newTab)
                is BrowserShortcutAssigned)
        XCTAssertEqual(store.command(for: event, isEnabled: { _ in true }), .newTab)
    }

    func testDisplayStringUsesSpecialKeyGlyphsAndTitles() {
        XCTAssertEqual(special(.tab, [.control]).displayString, "⌃⇥")
        XCTAssertEqual(special(.leftArrow, [.command]).displayString, "⌘←")
        XCTAssertEqual(special(.rightArrow, [.command]).displayString, "⌘→")
        XCTAssertEqual(special(.f12, []).displayString, "F12")
        XCTAssertEqual(special(.space, [.command]).displayString, "⌘\(String(localized: "Space"))")
    }

    @MainActor
    func testSettingsModelSearchConflictAndReset() throws {
        let store = BrowserShortcutStore()
        let model = BrowserShortcutSettingsModel(
            shortcuts: store,
            searchProvider: OrbitShortcutsSettingsPane.SearchProvider()
        )

        let nextTab = ShortcutCommand.nextTab
        let openLocation = ShortcutCommand.openLocation
        let newTab = ShortcutCommand.newTab
        let originalNewTab = try XCTUnwrap(model.shortcut(for: newTab))
        let originalNextTab = try XCTUnwrap(model.shortcut(for: nextTab))

        model.searchText = String(localized: openLocation.title)
        XCTAssertTrue(model.commandGroups.flatMap(\.commands).contains(openLocation))

        model.searchText = originalNextTab.displayString
        XCTAssertTrue(model.commandGroups.flatMap(\.commands).contains(nextTab))

        let uniqueChord = BrowserShortcut(key: .character("k"), modifiers: [.control, .option, .command])
        model.record(uniqueChord, for: newTab)
        XCTAssertEqual(model.shortcut(for: newTab), uniqueChord)
        XCTAssertTrue(model.isCustomized(newTab))
        XCTAssertNil(model.pendingConflict)

        let conflictingChord = try XCTUnwrap(model.shortcut(for: openLocation))
        model.record(conflictingChord, for: newTab)
        XCTAssertEqual(model.pendingConflict?.command, newTab)
        XCTAssertEqual(model.pendingConflict?.shortcut, conflictingChord)
        XCTAssertTrue(model.pendingConflict?.conflictingCommands.contains(openLocation) == true)

        model.replacePendingConflict()
        XCTAssertNil(model.pendingConflict)
        XCTAssertEqual(model.shortcut(for: newTab), conflictingChord)
        XCTAssertNil(model.shortcut(for: openLocation))

        model.reset(newTab)
        XCTAssertEqual(model.shortcut(for: newTab), originalNewTab)
        XCTAssertFalse(model.isCustomized(newTab))

        model.resetAllOhmShortcuts()
        XCTAssertFalse(model.hasOhmCustomizations)
        XCTAssertNotNil(model.shortcut(for: openLocation))
    }

    @MainActor
    func testShellAndWindowCyclingChordsRejected() {
        XCTAssertTrue(
            OrbitShortcutsSettingsPane.isShellReserved(
                BrowserShortcut(key: .character("q"), modifiers: .command)
            )
        )
        XCTAssertTrue(
            OrbitShortcutsSettingsPane.isShellReserved(
                BrowserShortcut(key: .character(","), modifiers: .command)
            )
        )
        XCTAssertFalse(
            OrbitShortcutsSettingsPane.isShellReserved(
                BrowserShortcut(key: .character("r"), modifiers: [.control, .command])
            )
        )

        let cycling = BrowserMacWindowCycling(keyCode: 50, modifiers: .command)
        XCTAssertEqual(cycling.match(keyCode: 50, modifierFlags: .command), false)
        XCTAssertEqual(cycling.match(keyCode: 50, modifierFlags: [.command, .shift]), true)
        XCTAssertNil(cycling.match(keyCode: 50, modifierFlags: [.command, .option]))
        XCTAssertNil(cycling.match(keyCode: 40, modifierFlags: .command))
    }

    private func special(
        _ key: ShortcutSpecialKey,
        _ modifiers: ShortcutModifiers
    ) -> BrowserShortcut {
        BrowserShortcut(key: .special(key), modifiers: modifiers)
    }
}
