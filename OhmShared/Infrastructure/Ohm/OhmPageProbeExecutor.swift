import Foundation
import OhmPageProbe

/// Runs a script in a page's agent world, away from the page's own scripts,
/// and answers its JSON result. The Mac runs it through `EnginePage`, the
/// same on WebKit and Chromium.
@MainActor
protocol OhmPageScriptRunning {
    /// Runs `body`, the body of an async function, and answers what it
    /// returned, decoded from JSON.
    func runProbe(_ body: String) async throws -> Any?
}

/// What a page script reported going wrong.
struct OhmPageScriptFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Ohm's page probes, the outline with element refs, acting on a ref, reading
/// the page, waiting for a selector, highlighting a quote and a site's WebMCP
/// tools, over any page that runs scripts.
@MainActor
struct OhmPageProbeExecutor {
    let page: any OhmPageScriptRunning

    func snapshot(
        generation: Int, interactiveOnly: Bool, showHidden: Bool, selector: String?, rootRef: String?,
        previousTree: String?
    ) async throws -> OhmPageProbe.PageSnapshot {
        let script = ProbeScript.snapshotScript(
            generation: generation, interactiveOnly: interactiveOnly, showHidden: showHidden, selector: selector,
            previousTree: previousTree, rootRef: rootRef)
        guard let snapshot = ProbeScript.decodeSnapshot(from: try await run(script), previousTree: previousTree) else {
            throw OhmPageScriptFailure(message: "The page gave no outline.")
        }
        return snapshot
    }

    /// Acts on `ref`, or with `prepareOnly` checks it, scrolls it into view,
    /// focuses a field and answers where it is, for trusted input to follow.
    func act(ref: String, action: PageActionKind, expectedOrigin: String?, prepareOnly: Bool = false) async throws
        -> PageActionResult
    {
        ProbeScript.decodeActionResult(
            from: try await run(
                ProbeScript.actOnRefScript(
                    ref: ref, action: action, expectedOrigin: expectedOrigin, prepareOnly: prepareOnly)))
    }

    /// The page's readable text: its title, blocks and links.
    func read() async throws -> (title: String, blocks: [String], links: [(text: String, url: String)]) {
        let answer = try await run(ProbeScript.readableContentScript()) as? [String: Any]
        let links = (answer?["links"] as? [[String: String]] ?? []).compactMap { link -> (String, String)? in
            guard let text = link["text"], let url = link["url"], !url.isEmpty else { return nil }
            return (text, url.lowercased().contains("otpauth") ? ProbeScript.redactedPlaceholder : url)
        }
        return (answer?["title"] as? String ?? "", answer?["blocks"] as? [String] ?? [], links)
    }

    func waitForSelector(_ selector: String, timeoutMs: Int) async throws -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(max(0, timeoutMs))
        repeat {
            if try await run(ProbeScript.waitForSelectorScript(selector)) as? Bool == true { return true }
            try await Task.sleep(for: .milliseconds(150))
        } while ContinuousClock.now < deadline
        return false
    }

    func highlight(quote: String) async throws {
        _ = try await run(ProbeScript.highlightQuoteScript(quote: quote))
    }

    func detectChallenge() async throws -> ChallengeDescriptor? {
        ProbeScript.decodeChallenge(from: try await run(ProbeScript.challengeDetectionScript))
    }

    func webMCPTools() async throws -> [WebMCPToolDescriptor] {
        ProbeScript.decodeWebMCPTools(from: try await run(ProbeScript.webMCPListScript))
    }

    func callWebMCPTool(name: String, argumentsJSON: String) async throws -> WebMCPCallResult {
        ProbeScript.decodeWebMCPCallResult(
            from: try await run(ProbeScript.webMCPCallScript(name: name, argumentsJSON: argumentsJSON)))
    }

    /// Runs `expression` and answers its value as text.
    func evaluate(_ expression: String) async throws -> String {
        let value = try await run(expression)
        switch value {
        case nil, is NSNull: return ""
        case let text as String: return text
        default:
            guard let value, JSONSerialization.isValidJSONObject(value),
                let data = try? JSONSerialization.data(withJSONObject: value)
            else { return String(describing: value ?? "") }
            return String(decoding: data, as: UTF8.self)
        }
    }

    /// Runs `expression` and answers its value decoded from JSON.
    func evaluateJSON(_ expression: String) async throws -> Any? {
        try await run(expression)
    }

    /// Runs `script`, an expression, as the body of an async function.
    private func run(_ script: String) async throws -> Any? {
        try await page.runProbe("return await (\(script));")
    }
}
