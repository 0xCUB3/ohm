import WebKit
import XCTest

@testable import Ohm

/// Only the person's own input opens Ohm's password suggestions or answers
/// them. An agent's clicks and fills reach the page, never the popup, on
/// every engine, since the page cannot tell them from the person's.
@MainActor
final class BrowserAgentCredentialInputTests: XCTestCase {
    // MARK: - Static Variables

    private static let signInDocument = """
        <!doctype html>
        <style>input { display: block; width: 220px; height: 32px; margin: 12px; }</style>
        <form onsubmit="event.preventDefault()">
          <input id="email" aria-label="Email" autocomplete="username">
          <input id="password" aria-label="Password" type="password" autocomplete="current-password">
          <button>Sign In</button>
        </form>
        """

    // MARK: - Actions - Agents

    /// The agent's input closes the suggestions the person opened and opens
    /// none of its own; the person's next focus opens them again.
    func testAnAgentsInputNeverOpensPasswordSuggestionsButThePersonsStillDoes() async throws {
        let fixture = try BrowserAgentFixture()
        let address = try XCTUnwrap(URL(string: "https://login.ohm.test/"))
        let opening = try await fixture.invoke(
            "open_tab", ["space": .string(fixture.space.id.uuidString), "url": .string(address.absoluteString)])
        let tabID = try XCTUnwrap(opening["tab"]?["id"]?.string.flatMap(UUID.init(uuidString:)))
        let page = try fixture.page(for: tabID)
        page.webView.loadSimulatedRequest(URLRequest(url: address), responseHTML: Self.signInDocument)
        try await waitUntil("the sign-in page") {
            let shown = try? await page.webView.evaluateJavaScript("document.getElementById('email') !== null")
            return shown as? Bool == true && !page.live.isLoading
        }
        let tab: [String: AgentJSON] = ["tab": .string(tabID.uuidString)]
        let outline = try await fixture.message("take_snapshot", tab)
        let password = try XCTUnwrap(Self.uid(of: "Password", in: outline))
        let email = try XCTUnwrap(Self.uid(of: "Email", in: outline))

        try await focus("#email", in: page)
        try await waitUntil("the person's suggestions") { page.credentialFillRequest != nil }

        // Each is checked on its own: an agent's input closes the suggestions
        // on show, so a later one would hide an earlier one's.
        _ = try await fixture.message("click", tab.merging(["uid": .string(password)]) { $1 })
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNil(page.credentialFillRequest, "An agent's click must not open Ohm's suggestions.")
        _ = try await fixture.message(
            "fill", tab.merging(["uid": .string(email), "value": .string("agent@example.com")]) { $1 })
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNil(page.credentialFillRequest, "An agent's fill must not open Ohm's suggestions.")

        try await waitUntil("the person's suggestions after the agent's input") {
            try await focus("#password", in: page)
            return page.credentialFillRequest != nil
        }
    }

    // MARK: - Mutators

    /// Focuses the field `selector` names as the person's own click would,
    /// which the page counts as theirs.
    private func focus(_ selector: String, in page: BrowserPage) async throws {
        _ = try await page.webView.callAsyncJavaScript(
            "const input = document.querySelector(selector); input.blur(); input.focus();",
            arguments: ["selector": selector], in: nil, contentWorld: .page)
    }

    /// The uid the agent's outline gives the field named `name`.
    private static func uid(of name: String, in outline: String) -> String? {
        let marker = "\"\(name)\" [uid="
        guard let start = outline.range(of: marker)?.upperBound,
            let end = outline[start...].firstIndex(of: "]")
        else { return nil }
        return String(outline[start..<end])
    }
}
