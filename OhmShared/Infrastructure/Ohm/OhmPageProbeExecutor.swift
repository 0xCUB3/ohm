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

/// Ohm's page probes: the outline with element refs, acting on a ref, reading
/// the page, and waiting for a selector, over any page that runs scripts.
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

    /// What one part of a page reads as.
    struct ReadPart {
        let title: String
        let blocks: [String]
        let links: [(text: String, url: String)]
        let nextOffset: Int?
        let startsAtFragment: Bool
        let media: [PageMediaItem]
        let metadata: [String: String]
    }

    /// The page's readable text from `offset` on, with its links and media,
    /// read without moving it.
    func read(offset: Int = 0, maxChars: Int? = nil, includesHidden: Bool = false, fromTop: Bool = false) async throws
        -> ReadPart
    {
        let script =
            maxChars.map {
                ProbeScript.readableContentScript(
                    maxChars: $0, offset: offset, includesHidden: includesHidden, fromTop: fromTop)
            } ?? ProbeScript.readableContentScript(offset: offset, includesHidden: includesHidden, fromTop: fromTop)
        let answer = try await run(script) as? [String: Any]
        let links = (answer?["links"] as? [[String: Any]] ?? []).compactMap { link -> (String, String)? in
            guard let text = link["text"] as? String, let url = link["url"] as? String, !url.isEmpty else { return nil }
            return (text, url.lowercased().contains("otpauth") ? ProbeScript.redactedPlaceholder : url)
        }
        let media = (answer?["media"] as? [Any])
            .flatMap { try? JSONSerialization.data(withJSONObject: $0) }
            .flatMap { try? JSONDecoder().decode([PageMediaItem].self, from: $0) }
        return ReadPart(
            title: answer?["title"] as? String ?? "", blocks: answer?["blocks"] as? [String] ?? [], links: links,
            nextOffset: answer?["nextOffset"] as? Int, startsAtFragment: answer?["startsAtFragment"] as? Bool ?? false,
            media: media ?? [],
            metadata: (answer?["metadata"] as? [String: Any] ?? [:]).compactMapValues { $0 as? String })
    }

    /// The captions of the page's main media, from the tracks it offers.
    func transcript(language: String?, offset: Int, maxChars: Int) async throws -> PageTranscript {
        let answer = try await run(
            PageMediaScript.transcriptScript(language: language, offset: offset, maxChars: maxChars))
        guard let transcript = PageTranscript(decoding: answer) else {
            throw OhmPageScriptFailure(message: "The page gave no transcript.")
        }
        return transcript
    }

    /// Glides the element `ref` names into view when it isn't there already.
    func reveal(_ ref: String) async throws -> PageShowOutcome {
        PageShowOutcome(decoding: try await run(ProbeScript.revealScript(ref: ref)))
    }

    /// Takes the person to `place` in the page.
    func show(_ place: PagePlace) async throws -> PageShowOutcome {
        PageShowOutcome(decoding: try await run(PageShowScript.script(for: place)))
    }

    func waitForSelector(_ selector: String, timeoutMs: Int) async throws -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(max(0, timeoutMs))
        repeat {
            if try await run(ProbeScript.waitForSelectorScript(selector)) as? Bool == true { return true }
            try await Task.sleep(for: .milliseconds(150))
        } while ContinuousClock.now < deadline
        return false
    }

    func detectChallenge() async throws -> ChallengeDescriptor? {
        ProbeScript.decodeChallenge(from: try await run(ProbeScript.challengeDetectionScript))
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
