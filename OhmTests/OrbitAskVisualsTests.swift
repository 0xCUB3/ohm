import AppKit
import Foundation
import SwiftUI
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

    func testSandboxedVisualHTMLIncludesStrictZeroNetworkCSPAndThemeTokens() {
        let darkHTML = OrbitAskVisualCard.buildSandboxedHTML(
            kind: .html, source: "<div>Hello</div>", isDark: true)
        XCTAssertTrue(darkHTML.contains("default-src 'none'"))
        XCTAssertTrue(darkHTML.contains("color-scheme: dark"))
        XCTAssertTrue(darkHTML.contains("--accent: #0a84ff"))

        let lightSVG = OrbitAskVisualCard.buildSandboxedHTML(
            kind: .svg, source: "<svg></svg>", isDark: false)
        XCTAssertTrue(lightSVG.contains("color-scheme: light"))
        XCTAssertTrue(lightSVG.contains("ohm-svg-wrap"))
    }

    func testNativeSwiftChartCardRendersNonEmptyImage() throws {
        let json = #"{"type":"bar","title":"RAM","unit":"MB","data":[{"x":"Ohm","y":44},{"x":"Arc","y":420}]}"#
        let spec = try XCTUnwrap(OrbitAskChartSpec.parse(json: json))
        let view = OrbitAskChartCard(spec: spec, rawJSON: json)
            .frame(width: 560)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2.0
        let image = try XCTUnwrap(renderer.nsImage)
        XCTAssertGreaterThan(image.size.width, 100)
        XCTAssertGreaterThan(image.size.height, 100)
    }

    func testCommandBarAskDispatchDestinationResolution() {
        XCTAssertEqual(OrbitAskDispatchDestination.resolve(modifiers: []), .fullTab)
        XCTAssertEqual(OrbitAskDispatchDestination.resolve(modifiers: [.option]), .sidebar)
        XCTAssertEqual(OrbitAskDispatchDestination.resolve(modifiers: [.command]), .background)
        XCTAssertEqual(OrbitAskDispatchDestination.resolve(modifiers: [.command, .shift]), .background)
    }
}
