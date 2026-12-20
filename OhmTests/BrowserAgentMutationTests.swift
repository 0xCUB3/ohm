import AppKit
import WebKit
import XCTest

@testable import Ohm

/// Deleting history stays inside the Space the agent may reach and happens
/// only once the person agrees.
@MainActor
final class BrowserAgentMutationTests: XCTestCase {
    // MARK: - Actions - Mutations

    /// An agent answers a page's alert, confirm or prompt in a tab it uses,
    /// never a question about leaving the page, which keeps the person's
    /// unsaved work theirs to decide about.
    func testAnAgentAnswersAPageDialogButNeverOneAboutLeavingThePage() async throws {
        let fixture = try BrowserAgentFixture()
        let opening = try await fixture.invoke(
            "open_tab",
            ["space": .string(fixture.space.id.uuidString), "url": .string("https://dialog.ohm.test/")])
        let tabID = try XCTUnwrap(opening["tab"]?["id"]?.string.flatMap(UUID.init(uuidString:)))
        let page = try fixture.page(for: tabID)
        let answer: [String: AgentJSON] = ["tab": .string(tabID.uuidString), "accept": .bool(true)]
        await fixture.assertRefused("handle_dialog", answer)
        func asking(_ kind: JavaScriptDialogKind) -> ScriptDialogAsked {
            ScriptDialogAsked(
                promptID: UUID(), pageID: page.corePage.id,
                question: ScriptDialogQuestion(
                    kind: kind, message: "Leave?", defaultText: "", sourceURL: "https://dialog.ohm.test/"))
        }
        page.scriptDialog = asking(.beforeUnload)
        await fixture.assertRefused("handle_dialog", answer)
        page.scriptDialog = asking(.confirm)
        let answered = try await fixture.message("handle_dialog", answer)
        XCTAssertEqual(answered, "Accepted the page's dialog.")
    }

    /// Deletion is scoped and idempotent, asks the person only about an address
    /// the Space has visited, and checks access before asking and again after.
    func testHistoryDeletionPreservesOtherSpacesAndRejectsUnavailableReach() async throws {
        let fixture = try BrowserAgentFixture()
        let browser = fixture.application.browser
        let url = try XCTUnwrap(URL(string: "https://history.ohm.test/target"))
        let kept = try XCTUnwrap(URL(string: "https://history.ohm.test/keep"))
        browser.seedVisit(to: url, titled: "Delete", in: fixture.space.id)
        browser.seedVisit(to: kept, titled: "Keep", in: fixture.space.id)
        try browser.addSpace()
        let other = try XCTUnwrap(browser.shownSpace)
        browser.seedVisit(to: url, titled: "Other Space", in: other.id)
        fixture.windows.openPrivateWindow()
        defer { fixture.application.closePrivateBrowsingWindow() }
        let privateSpace = try XCTUnwrap(fixture.application.privateBrowser.shownSpace)
        fixture.application.privateBrowser.seedVisit(to: url, titled: "Private")
        let spaceArgument = AgentJSON.string(fixture.space.id.uuidString)
        let urlArgument = AgentJSON.string(url.absoluteString + "#section")
        let arguments: [String: AgentJSON] = ["space": spaceArgument, "url": urlArgument]
        await fixture.assertRefused("delete_history", ["space": spaceArgument])
        await fixture.assertRefused("delete_history", ["url": urlArgument])
        await fixture.assertRefused(
            "delete_history", ["space": spaceArgument, "url": .string("file:///tmp/history")])
        for inaccessible in [other.id, privateSpace.id, UUID()] {
            await fixture.assertRefused(
                "delete_history", ["space": .string(inaccessible.uuidString), "url": urlArgument])
        }
        XCTAssertTrue(fixture.space.history.entries.contains { $0.url == url.absoluteString })
        XCTAssertEqual(fixture.answers.deletions, [])
        fixture.answers.deletesHistory = false
        await fixture.assertRefused("delete_history", arguments)
        XCTAssertTrue(fixture.space.history.entries.contains { $0.url == url.absoluteString })
        fixture.answers.deletesHistory = true
        let deleted = try await fixture.invoke("delete_history", arguments)
        XCTAssertEqual(deleted["removed"], .number(1))
        XCTAssertEqual(deleted["space"], arguments["space"])
        XCTAssertEqual(fixture.answers.deletions.map(\.agentName), ["Test", "Test"])
        XCTAssertEqual(fixture.answers.deletions.map(\.address), [url.absoluteString, url.absoluteString])
        XCTAssertFalse(fixture.space.history.entries.contains { $0.url == url.absoluteString })
        XCTAssertTrue(fixture.space.history.entries.contains { $0.url == kept.absoluteString })
        XCTAssertTrue(other.history.entries.contains { $0.url == url.absoluteString })
        XCTAssertTrue(privateSpace.history.entries.contains { $0.url == url.absoluteString })
        let repeated = try await fixture.invoke("delete_history", arguments)
        XCTAssertEqual(repeated["removed"], .number(0))
        XCTAssertEqual(fixture.answers.deletions.count, 2)
        browser.seedVisit(to: url, titled: "Protected", in: fixture.space.id)
        browser.updateSpaceAccessPolicy(.deviceOwnerAuthentication, in: fixture.space.id)
        await fixture.assertRefused("delete_history", arguments)
        browser.unlockForTesting(fixture.space.value.seed)
        browser.updateSpaceAccessPolicy(.open, in: fixture.space.id)
        let unlocked = try await fixture.invoke("search_history", ["query": .string("Protected")])
        XCTAssertEqual(try unlocked["entries"]?.decoded(as: [AgentJSON].self).count, 1)
        try fixture.core.send(AllowAgentSpace(spaceID: fixture.space.id, allowed: false))
        await fixture.assertRefused("delete_history", arguments)
        try fixture.core.send(SetAgents(isOn: false))
        await fixture.assertRefused("delete_history", arguments)
        XCTAssertTrue(fixture.space.history.entries.contains { $0.url == url.absoluteString })
    }

    /// A link that disconnects before session creation never spawns a session
    /// begin task or registers an orphaned core session.
    func testDisconnectBeforeSessionCreationDoesNotRegisterOrphanedSession() async throws {
        let fixture = try BrowserAgentFixture()
        var descriptors: [Int32] = [0, 0]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0 else {
            throw POSIXError(.EIO)
        }
        Darwin.close(descriptors[1])
        let peer = BrowserAgentPeer(helperProcessID: getpid(), agent: nil)
        let disconnectedLink = BrowserMacAgents.Link(
            connection: BrowserAgentConnection(descriptor: descriptors[0], peer: peer))
        disconnectedLink.isAttached = true
        disconnectedLink.isDisconnected = true

        let sessionsBefore = fixture.core.state.agentSessions.map(\.sessionID)
        fixture.agents.call(1, name: "list_spaces", arguments: .object([:]), from: disconnectedLink)
        await Task.yield()

        XCTAssertNil(disconnectedLink.beginning)
        XCTAssertNil(disconnectedLink.sessionID)
        XCTAssertEqual(fixture.core.state.agentSessions.map(\.sessionID), sessionsBefore)
    }

    /// Only inputs that may start a navigation record `lastInput` for the
    /// settled-page load grace window; hover, scroll, and single-line typing
    /// or filling do not pay the delay.
    func testOnlyLoadStartingInputRecordsLastInput() async throws {
        let fixture = try BrowserAgentFixture()
        let address = try XCTUnwrap(URL(string: "https://input.ohm.test/"))
        let opening = try await fixture.invoke(
            "open_tab", ["space": .string(fixture.space.id.uuidString), "url": .string(address.absoluteString)])
        let tabID = try XCTUnwrap(opening["tab"]?["id"]?.string.flatMap(UUID.init(uuidString:)))
        let page = try fixture.page(for: tabID)
        let html = """
            <!doctype html>
            <style>body { height: 2000px; } input, button { display: block; width: 200px; height: 32px; margin: 12px; }</style>
            <form onsubmit="event.preventDefault()">
              <input id="name" aria-label="Name">
              <button>Apply</button>
            </form>
            """
        page.webView.loadSimulatedRequest(URLRequest(url: address), responseHTML: html)
        try await waitUntil("the input page") {
            let shown = try? await page.webView.evaluateJavaScript("document.getElementById('name') !== null")
            return shown as? Bool == true && !page.live.isLoading
        }
        let tab: [String: AgentJSON] = ["tab": .string(tabID.uuidString)]
        let outline = try await fixture.message("take_snapshot", tab)
        let field = try XCTUnwrap(Self.uid(of: "Name", in: outline))
        let button = try XCTUnwrap(Self.uid(of: "Apply", in: outline))

        _ = try await fixture.message("hover", tab.merging(["uid": .string(field)]) { $1 })
        XCTAssertNil(fixture.link.lastInput[tabID], "Hover must not trigger load grace.")
        _ = try await fixture.message("scroll", tab.merging(["uid": .string(field), "dy": .number(40)]) { $1 })
        XCTAssertNil(fixture.link.lastInput[tabID], "Scroll must not trigger load grace.")
        _ = try await fixture.message(
            "fill", tab.merging(["uid": .string(field), "value": .string("hello")]) { $1 })
        XCTAssertNil(fixture.link.lastInput[tabID], "Filling without a newline must not trigger load grace.")
        _ = try await fixture.message("type_text", tab.merging(["text": .string(" world")]) { $1 })
        XCTAssertNil(fixture.link.lastInput[tabID], "Typing without a newline must not trigger load grace.")

        _ = try await fixture.message("type_text", tab.merging(["text": .string("submit\n")]) { $1 })
        XCTAssertNotNil(fixture.link.lastInput[tabID], "Typing a newline must record lastInput for load grace.")
        fixture.link.lastInput[tabID] = nil

        _ = try await fixture.message("click", tab.merging(["uid": .string(button)]) { $1 })
        XCTAssertNotNil(fixture.link.lastInput[tabID], "Click must record lastInput for load grace.")
        fixture.link.lastInput[tabID] = nil

        _ = try await fixture.message("press_key", tab.merging(["key": .string("Enter")]) { $1 })
        XCTAssertNotNil(fixture.link.lastInput[tabID], "Key press must record lastInput for load grace.")
    }

    // MARK: - Mutators

    /// The uid the agent's outline gives the element named `name`.
    private static func uid(of name: String, in outline: String) -> String? {
        let marker = "\"\(name)\" [uid="
        guard let start = outline.range(of: marker)?.upperBound,
            let end = outline[start...].firstIndex(of: "]")
        else { return nil }
        return String(outline[start..<end])
    }
}
