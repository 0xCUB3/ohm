import Foundation
import WebKit
import XCTest

@testable import Ohm

@MainActor
final class OrbitAskVisualsTests: XCTestCase {
    func testChartSpecParsesSingleSeriesMultiSeriesAndFallsBackOnMalformedJSON() throws {
        let multiSeriesJSON = """
            {
              "type": "line",
              "title": "Idle Memory Comparison",
              "subtitle": "Lower is better",
              "xLabel": "Browser",
              "yLabel": "RAM",
              "unit": "MB",
              "series": [
                {
                  "name": "State 0",
                  "data": [
                    {"x": "Ohm", "y": 44},
                    {"x": "Arc", "y": 420},
                    {"x": "Chrome", "y": 510}
                  ]
                },
                {
                  "name": "5 Tabs",
                  "data": [
                    {"x": "Ohm", "y": 190},
                    {"x": "Arc", "y": 890},
                    {"x": "Chrome", "y": 980}
                  ]
                }
              ]
            }
            """
        let multi = try XCTUnwrap(OrbitAskChartSpec.parse(json: multiSeriesJSON))
        XCTAssertEqual(multi.kind, .line)
        XCTAssertEqual(multi.title, "Idle Memory Comparison")
        XCTAssertEqual(multi.unit, "MB")
        XCTAssertEqual(multi.series.count, 2)
        XCTAssertEqual(multi.series[0].points.map(\.xLabel), ["Ohm", "Arc", "Chrome"])
        XCTAssertEqual(multi.series[0].points.map(\.y), [44, 420, 510])

        let flatScatterJSON = """
            {"type":"scatter","title":"Latency","data":[{"x":1,"y":12.5},{"x":2,"y":9.2}]}
            """
        let scatter = try XCTUnwrap(OrbitAskChartSpec.parse(json: flatScatterJSON))
        XCTAssertEqual(scatter.kind, .point)
        XCTAssertTrue(scatter.usesNumericXAxis)
        XCTAssertEqual(scatter.series.count, 1)
        XCTAssertEqual(scatter.series[0].points.count, 2)

        // Malformed or empty JSON returns nil cleanly.
        XCTAssertNil(OrbitAskChartSpec.parse(json: "{ not valid json"))
        XCTAssertNil(OrbitAskChartSpec.parse(json: #"{"type":"bar","data":[]}"#))
    }

    func testRichBlockParserSplitsChartsVisualsAndGracefullyHandlesMalformedAndStreamingBlocks() {
        let markdown = """
            Here is the comparison:

            ```ohm-chart
            {"type":"bar","title":"Build Time","unit":"s","data":[{"x":"Debug","y":18},{"x":"Release","y":42}]}
            ```

            And a broken chart falls back cleanly:

            ```ohm-chart
            {broken
            ```

            And an inline SVG diagram:

            ```svg
            <svg viewBox="0 0 100 40"><rect width="100" height="40" rx="8"/></svg>
            ```

            Normal swift code stays untouched:

            ```swift
            let x = 1
            ```
            """

        let segments = OrbitAskRichBlockParser.parse(markdown)
        XCTAssertEqual(segments.count, 5)

        if case .markdown(let intro) = segments[0] {
            XCTAssertTrue(intro.contains("Here is the comparison:"))
        } else {
            XCTFail("Expected intro markdown")
        }

        if case .chart(let spec, _) = segments[1] {
            XCTAssertEqual(spec.kind, .bar)
            XCTAssertEqual(spec.title, "Build Time")
        } else {
            XCTFail("Expected parsed ohm-chart segment")
        }

        if case .markdown(let fallback) = segments[2] {
            XCTAssertTrue(fallback.contains("```json"))
            XCTAssertTrue(fallback.contains("{broken"))
        } else {
            XCTFail("Expected malformed ohm-chart to fall back to json code block")
        }

        if case .visual(let kind, let svg) = segments[3] {
            XCTAssertEqual(kind, .svg)
            XCTAssertTrue(svg.contains("<svg"))
        } else {
            XCTFail("Expected parsed svg visual segment")
        }

        if case .markdown(let trailing) = segments[4] {
            XCTAssertTrue(trailing.contains("```swift"))
        } else {
            XCTFail("Expected trailing markdown with regular swift fence")
        }

        // Unclosed streaming fence stays markdown until closed.
        let streaming = "Working...\n```ohm-chart\n{\"type\":\"line\""
        let streamingSegments = OrbitAskRichBlockParser.parse(streaming)
        XCTAssertEqual(streamingSegments.count, 1)
        if case .markdown(let chunk) = streamingSegments[0] {
            XCTAssertTrue(chunk.contains("```ohm-chart"))
        } else {
            XCTFail("Unclosed streaming fence must not emit partial chart")
        }
    }

    func testRichBlockParserHandlesTildeAndNestedFences() {
        let markdown = """
            Example inside tilde fence stays markdown:

            ~~~markdown
            ```ohm-visual
            <div>Not a live card</div>
            ```
            ~~~

            Tilde SVG renders as a visual card:

            ~~~svg
            <svg viewBox="0 0 10 10"><circle cx="5" cy="5" r="4"/></svg>
            ~~~

            Longer tilde visual ignores shorter or mismatched fences:

            ~~~~ohm-visual
            <div>Top</div>
            ~~~
            ````
            <div>Bottom</div>
            ~~~~

            Trailing text does not close a fence:

            ```svg
            <svg>
            ```not-closing
            </svg>
            ```
            """

        XCTAssertTrue(OrbitAskRichBlockParser.containsRichVisual("~~~svg\n<svg/>\n~~~"))
        XCTAssertTrue(OrbitAskRichBlockParser.containsRichVisual("~~~ohm-visual\n<div></div>\n~~~"))
        XCTAssertTrue(OrbitAskRichBlockParser.containsRichVisual("``` svg\n<svg/>\n```"))
        XCTAssertFalse(OrbitAskRichBlockParser.containsRichVisual("~~~text\nplain\n~~~"))

        let segments = OrbitAskRichBlockParser.parse(markdown)
        XCTAssertEqual(segments.count, 6)

        if case .markdown(let example) = segments[0] {
            XCTAssertTrue(example.contains("~~~markdown"))
            XCTAssertTrue(example.contains("```ohm-visual"))
            XCTAssertTrue(example.contains("<div>Not a live card</div>"))
        } else {
            XCTFail("Expected tilde-fenced example containing ```ohm-visual to stay markdown")
        }

        if case .visual(let kind, let svg) = segments[1] {
            XCTAssertEqual(kind, .svg)
            XCTAssertTrue(svg.contains("<circle"))
        } else {
            XCTFail("Expected ~~~svg to parse as an svg visual card")
        }

        if case .visual(let kind, let html) = segments[3] {
            XCTAssertEqual(kind, .html)
            XCTAssertTrue(html.contains("<div>Top</div>"))
            XCTAssertTrue(html.contains("~~~"))
            XCTAssertTrue(html.contains("````"))
            XCTAssertTrue(html.contains("<div>Bottom</div>"))
        } else {
            XCTFail("Expected ~~~~ohm-visual to ignore shorter and mismatched closing fences")
        }

        if case .visual(let kind, let svg) = segments[5] {
            XCTAssertEqual(kind, .svg)
            XCTAssertTrue(svg.contains("```not-closing"))
            XCTAssertTrue(svg.contains("</svg>"))
        } else {
            XCTFail("Expected fence with trailing non-whitespace text not to close ```svg")
        }

        let streamingTilde = "Streaming...\n~~~~ohm-visual\n<div>Partial</div>"
        let streamingSegments = OrbitAskRichBlockParser.parse(streamingTilde)
        XCTAssertEqual(streamingSegments.count, 1)
        if case .markdown(let chunk) = streamingSegments[0] {
            XCTAssertTrue(chunk.contains("~~~~ohm-visual"))
        } else {
            XCTFail("Unclosed streaming tilde fence must preserve its marker and stay markdown")
        }
    }

    func testSandboxedVisualHTMLIncludesStrictZeroNetworkCSP() throws {
        let darkHTML = OrbitAskVisualCard.buildSandboxedHTML(
            kind: .html, source: "<div>Hello</div>", isDark: true)
        XCTAssertTrue(darkHTML.contains("default-src 'none'"))
        XCTAssertTrue(darkHTML.contains("script-src 'none'"))
        XCTAssertFalse(darkHTML.contains("script-src 'unsafe-inline'"))
        XCTAssertFalse(darkHTML.contains("<script"))

        let prefetchMeta = #"<meta http-equiv="x-dns-prefetch-control" content="off">"#
        let prefetchRange = try XCTUnwrap(darkHTML.range(of: prefetchMeta))
        let bodyRange = try XCTUnwrap(darkHTML.range(of: "<body>"))
        XCTAssertLessThan(prefetchRange.lowerBound, bodyRange.lowerBound)

        let lightSVG = OrbitAskVisualCard.buildSandboxedHTML(
            kind: .svg, source: "<svg></svg>", isDark: false)
        XCTAssertTrue(lightSVG.contains("default-src 'none'"))
        XCTAssertTrue(lightSVG.contains("script-src 'none'"))
        XCTAssertTrue(lightSVG.contains(prefetchMeta))
    }

    func testSandboxedVisualWebViewBlocksPageJavaScriptAndReportsHeightFromDefaultClientWorld() async throws {
        let heightExpectation = expectation(description: "defaultClient height reporter fires")
        heightExpectation.assertForOverFulfill = false
        var reportedHeights: [CGFloat] = []

        let document = OrbitAskVisualDocument { height in
            reportedHeights.append(height)
            heightExpectation.fulfill()
        }

        let probeHTML = OrbitAskVisualCard.buildSandboxedHTML(
            kind: .html,
            source: """
                <div id="probe" style="height: 80px;">static</div>
                <script>
                  var probe = document.getElementById('probe');
                  if (probe) {
                    probe.textContent = 'mutated';
                    probe.style.height = '4000px';
                  }
                  if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.ohmVisualHeight) {
                    window.webkit.messageHandlers.ohmVisualHeight.postMessage(9999);
                  }
                </script>
                """,
            isDark: true
        )

        let webView = document.makeWebView(html: probeHTML)
        webView.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        defer { OrbitAskVisualDocument.dismantle(webView) }

        XCTAssertFalse(webView.configuration.defaultWebpagePreferences.allowsContentJavaScript)
        XCTAssertFalse(webView.configuration.websiteDataStore.isPersistent)
        XCTAssertEqual(webView.configuration.userContentController.userScripts.count, 1)
        let userScript = try XCTUnwrap(webView.configuration.userContentController.userScripts.first)
        XCTAssertEqual(userScript.injectionTime, .atDocumentEnd)
        XCTAssertTrue(userScript.isForMainFrameOnly)

        await fulfillment(of: [heightExpectation], timeout: 5.0)

        XCTAssertFalse(reportedHeights.isEmpty)
        XCTAssertFalse(reportedHeights.contains(9999))
        let lastHeight = try XCTUnwrap(reportedHeights.last)
        XCTAssertGreaterThan(lastHeight, 0)
        XCTAssertLessThan(lastHeight, 1000)

        let probeText = try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<String?, Error>) in
            webView.evaluateJavaScript(
                "document.getElementById('probe') ? document.getElementById('probe').textContent : null",
                in: nil,
                in: .defaultClient
            ) { result in
                switch result {
                case .success(let value):
                    continuation.resume(returning: value as? String)
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
        }
        XCTAssertEqual(probeText, "static")
    }

    func testCommandBarAskDispatchDestinationResolution() {
        XCTAssertEqual(OrbitAskDispatchDestination.resolve(modifiers: [], hasAttachedPage: true), .sidebar)
        XCTAssertEqual(OrbitAskDispatchDestination.resolve(modifiers: [.option], hasAttachedPage: true), .fullTab)
        XCTAssertEqual(OrbitAskDispatchDestination.resolve(modifiers: [.command], hasAttachedPage: true), .background)
        XCTAssertEqual(
            OrbitAskDispatchDestination.resolve(modifiers: [.command, .shift], hasAttachedPage: true), .background)

        XCTAssertEqual(OrbitAskDispatchDestination.resolve(modifiers: [], hasAttachedPage: false), .fullTab)
        XCTAssertEqual(OrbitAskDispatchDestination.resolve(modifiers: [.option], hasAttachedPage: false), .fullTab)
        XCTAssertEqual(OrbitAskDispatchDestination.resolve(modifiers: [.command], hasAttachedPage: false), .background)
    }
}
