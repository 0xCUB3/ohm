import Charts
import Foundation
import SwiftUI
import WebKit

#if os(macOS)
    import AppKit
#endif

// MARK: - Rich Block Models & Parser

enum OrbitAskVisualKind: String, Sendable, Equatable {
    case html = "ohm-visual"
    case svg = "svg"
    case mermaid = "mermaid"

    var label: String {
        switch self {
        case .html: "Visual"
        case .svg: "SVG"
        case .mermaid: "Diagram"
        }
    }
}

/// Decoded specification for a native Swift Charts card (`ohm-chart` fenced JSON).
struct OrbitAskChartSpec: Equatable, Sendable {
    enum ChartKind: String, Codable, Sendable, Equatable {
        case line
        case bar
        case area
        case point
        case scatter

        var normalized: ChartKind { self == .scatter ? .point : self }
    }

    struct DataPoint: Identifiable, Equatable, Sendable {
        let id: String
        let xLabel: String
        let xNumber: Double?
        let y: Double
    }

    struct Series: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
        let points: [DataPoint]
    }

    let kind: ChartKind
    let title: String?
    let subtitle: String?
    let xLabel: String?
    let yLabel: String?
    let unit: String?
    let series: [Series]

    /// True when every point across all series has a numeric `x` value (suitable for continuous numeric X axis).
    var usesNumericXAxis: Bool {
        let all = series.flatMap(\.points)
        return !all.isEmpty && all.allSatisfy { $0.xNumber != nil }
    }

    /// Parses an `ohm-chart` JSON payload cleanly, supporting both `series: [...]` and flat `data: [...]`.
    /// Returns `nil` when JSON is malformed or has no plottable points so callers fall back gracefully.
    static func parse(json: String) -> OrbitAskChartSpec? {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8),
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        let rawType = (root["type"] as? String ?? "line").lowercased()
        let kind = ChartKind(rawValue: rawType)?.normalized ?? .line
        let title = (root["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let subtitle = (root["subtitle"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let xLabel = (root["xLabel"] as? String ?? root["xAxis"] as? String)?.trimmingCharacters(
            in: .whitespacesAndNewlines)
        let yLabel = (root["yLabel"] as? String ?? root["yAxis"] as? String)?.trimmingCharacters(
            in: .whitespacesAndNewlines)
        let unit = (root["unit"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        var parsedSeries: [Series] = []
        if let rawSeries = root["series"] as? [[String: Any]] {
            for (sIdx, item) in rawSeries.enumerated() {
                let name = (item["name"] as? String ?? item["label"] as? String ?? "Series \(sIdx + 1)")
                guard let rawPoints = item["data"] as? [[String: Any]] ?? item["points"] as? [[String: Any]] else {
                    continue
                }
                let points = parsePoints(rawPoints, seriesPrefix: "s\(sIdx)")
                if !points.isEmpty {
                    parsedSeries.append(Series(id: "s\(sIdx)-\(name)", name: name, points: points))
                }
            }
        } else if let rawData = root["data"] as? [[String: Any]] ?? root["points"] as? [[String: Any]] {
            let points = parsePoints(rawData, seriesPrefix: "s0")
            if !points.isEmpty {
                let name = (root["seriesName"] as? String) ?? yLabel ?? title ?? "Value"
                parsedSeries.append(Series(id: "s0-\(name)", name: name, points: points))
            }
        }

        guard !parsedSeries.isEmpty else { return nil }
        return OrbitAskChartSpec(
            kind: kind,
            title: title?.isEmpty == false ? title : nil,
            subtitle: subtitle?.isEmpty == false ? subtitle : nil,
            xLabel: xLabel?.isEmpty == false ? xLabel : nil,
            yLabel: yLabel?.isEmpty == false ? yLabel : nil,
            unit: unit?.isEmpty == false ? unit : nil,
            series: parsedSeries
        )
    }

    private static func parsePoints(_ raw: [[String: Any]], seriesPrefix: String) -> [DataPoint] {
        var result: [DataPoint] = []
        for (idx, dict) in raw.enumerated() {
            let yVal = numericValue(dict["y"] ?? dict["value"])
            guard let y = yVal, y.isFinite else { continue }
            let rawX = dict["x"] ?? dict["label"] ?? dict["name"] ?? "\(idx + 1)"
            let xNum = numericValue(rawX)
            let xStr: String
            if let s = rawX as? String {
                xStr = s
            } else if let n = xNum {
                xStr = n.rounded() == n ? String(Int(n)) : String(format: "%.2f", n)
            } else {
                xStr = "\(rawX)"
            }
            result.append(DataPoint(id: "\(seriesPrefix)-p\(idx)", xLabel: xStr, xNumber: xNum, y: y))
        }
        return result
    }

    private static func numericValue(_ raw: Any?) -> Double? {
        if let d = raw as? Double { return d }
        if let i = raw as? Int { return Double(i) }
        if let n = raw as? NSNumber { return n.doubleValue }
        if let s = raw as? String, let d = Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return d
        }
        return nil
    }
}

enum OrbitAskRichSegment: Equatable, Sendable {
    case markdown(String)
    case chart(OrbitAskChartSpec, rawJSON: String)
    case visual(kind: OrbitAskVisualKind, source: String)
}

/// Splits Markdown containing fenced `ohm-chart`, `ohm-visual`, `svg`, or `mermaid` blocks into
/// ordered segments without disturbing normal Markdown prose, math, tables, or code fences.
enum OrbitAskRichBlockParser {
    private static let visualLanguages: Set<String> = ["ohm-chart", "ohm-visual", "svg", "mermaid"]

    static func containsRichVisual(_ text: String) -> Bool {
        text.contains("```ohm-chart") || text.contains("```ohm-visual") || text.contains("```svg")
            || text.contains("```mermaid")
    }

    static func parse(_ markdown: String) -> [OrbitAskRichSegment] {
        guard containsRichVisual(markdown) else {
            return markdown.isEmpty ? [] : [.markdown(markdown)]
        }

        let lines = markdown.components(separatedBy: "\n")
        var segments: [OrbitAskRichSegment] = []
        var markdownBuffer: [String] = []
        var activeFenceLang: String?
        var activeFenceBackticks = 3
        var activeFenceLines: [String] = []
        var inRegularFence = false
        var regularFenceBackticks = 3

        func flushMarkdown() {
            let joined = markdownBuffer.joined(separator: "\n").trimmingCharacters(in: .newlines)
            markdownBuffer.removeAll()
            guard !joined.isEmpty else { return }
            if case .markdown(let existing) = segments.last {
                segments[segments.count - 1] = .markdown(existing + "\n\n" + joined)
            } else {
                segments.append(.markdown(joined))
            }
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let leadingTicks = trimmed.prefix(while: { $0 == "`" }).count

            if let lang = activeFenceLang {
                if leadingTicks >= activeFenceBackticks
                    && trimmed.dropFirst(leadingTicks).trimmingCharacters(in: .whitespaces).isEmpty
                {
                    let body = activeFenceLines.joined(separator: "\n")
                    activeFenceLang = nil
                    activeFenceLines.removeAll()

                    if lang == "ohm-chart" {
                        if let spec = OrbitAskChartSpec.parse(json: body) {
                            segments.append(.chart(spec, rawJSON: body))
                        } else {
                            // Malformed JSON falls back gracefully to a readable code fence.
                            markdownBuffer.append("```json\n\(body)\n```")
                        }
                    } else if let kind = OrbitAskVisualKind(rawValue: lang) {
                        let clean = body.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !clean.isEmpty {
                            segments.append(.visual(kind: kind, source: clean))
                        }
                    }
                } else {
                    activeFenceLines.append(line)
                }
                continue
            }

            if inRegularFence {
                markdownBuffer.append(line)
                if leadingTicks >= regularFenceBackticks
                    && trimmed.dropFirst(leadingTicks).trimmingCharacters(in: .whitespaces).isEmpty
                {
                    inRegularFence = false
                }
                continue
            }

            if leadingTicks >= 3 {
                let info = trimmed.dropFirst(leadingTicks).trimmingCharacters(in: .whitespaces).lowercased()
                let langToken = info.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
                if visualLanguages.contains(langToken) {
                    flushMarkdown()
                    activeFenceLang = langToken
                    activeFenceBackticks = leadingTicks
                    activeFenceLines = []
                    continue
                } else {
                    inRegularFence = true
                    regularFenceBackticks = leadingTicks
                }
            }

            markdownBuffer.append(line)
        }

        // Unclosed fence while streaming: keep as normal markdown code block until complete.
        if let unclosedLang = activeFenceLang {
            let fence = String(repeating: "`", count: activeFenceBackticks)
            markdownBuffer.append("\(fence)\(unclosedLang)")
            markdownBuffer.append(contentsOf: activeFenceLines)
        }

        flushMarkdown()
        return segments
    }
}

// MARK: - Native Swift Charts Card

struct OrbitAskChartCard: View {
    let spec: OrbitAskChartSpec
    let rawJSON: String

    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredXLabel: String?
    @State private var copied = false
    @State private var exported = false

    private static let palette: [Color] = [
        .blue, .orange, .green, .purple, .pink, .teal, .indigo,
    ]

    private var hoveredReadout: String? {
        guard let hoveredXLabel else { return nil }
        let matches = spec.series.compactMap { series -> String? in
            guard let pt = series.points.first(where: { $0.xLabel == hoveredXLabel }) else { return nil }
            let formatted = formatValue(pt.y)
            return spec.series.count > 1 ? "\(series.name): \(formatted)" : formatted
        }
        guard !matches.isEmpty else { return nil }
        return "\(hoveredXLabel) · " + matches.joined(separator: "  ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow
            chartBody
                .frame(height: 220)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(cardBackground)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.09), lineWidth: 0.5)
        }
    }

    private var cardBackground: Color {
        #if os(macOS)
            Color(nsColor: .controlBackgroundColor)
        #else
            Color(.secondarySystemBackground)
        #endif
    }

    private var headerRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                if let title = spec.title {
                    Text(verbatim: title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                if let readout = hoveredReadout {
                    Text(verbatim: readout)
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)
                } else if let subtitle = spec.subtitle {
                    Text(verbatim: subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            #if os(macOS)
                Button {
                    exportPNG()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: exported ? "checkmark" : "square.and.arrow.up")
                            .font(.system(size: 10.5))
                        Text(exported ? "Saved" : "PNG")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background {
                        Capsule().fill(Color.primary.opacity(0.06))
                    }
                }
                .buttonStyle(.plain)
                .help("Export chart as PNG")

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(rawJSON, forType: .string)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help("Copy chart data")
            #endif
        }
    }

    @ViewBuilder
    private var chartBody: some View {
        Chart {
            ForEach(Array(spec.series.enumerated()), id: \.element.id) { idx, series in
                let seriesColor = Self.palette[idx % Self.palette.count]
                ForEach(series.points) { point in
                    switch spec.kind {
                    case .bar:
                        BarMark(
                            x: .value(spec.xLabel ?? "Category", point.xLabel),
                            y: .value(spec.yLabel ?? "Value", point.y)
                        )
                        .foregroundStyle(by: .value("Series", series.name))
                        .cornerRadius(4)
                    case .area:
                        AreaMark(
                            x: .value(spec.xLabel ?? "X", point.xLabel),
                            y: .value(spec.yLabel ?? "Y", point.y)
                        )
                        .foregroundStyle(seriesColor.opacity(0.18))
                        .interpolationMethod(.catmullRom)
                        LineMark(
                            x: .value(spec.xLabel ?? "X", point.xLabel),
                            y: .value(spec.yLabel ?? "Y", point.y)
                        )
                        .foregroundStyle(by: .value("Series", series.name))
                        .lineStyle(StrokeStyle(lineWidth: 2))
                        .interpolationMethod(.catmullRom)
                    case .point, .scatter:
                        PointMark(
                            x: .value(spec.xLabel ?? "X", point.xLabel),
                            y: .value(spec.yLabel ?? "Y", point.y)
                        )
                        .foregroundStyle(by: .value("Series", series.name))
                        .symbolSize(48)
                    case .line:
                        LineMark(
                            x: .value(spec.xLabel ?? "X", point.xLabel),
                            y: .value(spec.yLabel ?? "Y", point.y)
                        )
                        .foregroundStyle(by: .value("Series", series.name))
                        .lineStyle(StrokeStyle(lineWidth: 2.2))
                        .interpolationMethod(.catmullRom)
                        PointMark(
                            x: .value(spec.xLabel ?? "X", point.xLabel),
                            y: .value(spec.yLabel ?? "Y", point.y)
                        )
                        .foregroundStyle(by: .value("Series", series.name))
                        .symbolSize(hoveredXLabel == point.xLabel ? 56 : 20)
                    }
                }
            }
            if let hoveredXLabel {
                RuleMark(x: .value("Hover", hoveredXLabel))
                    .foregroundStyle(Color.primary.opacity(0.18))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .chartForegroundStyleScale(
            domain: spec.series.map(\.name),
            range: spec.series.indices.map { Self.palette[$0 % Self.palette.count] }
        )
        .chartLegend(spec.series.count > 1 ? .visible : .hidden)
        .chartXAxisLabel(spec.xLabel ?? "", alignment: .center)
        .chartYAxisLabel(spec.yLabel ?? "", alignment: .leading)
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            guard let plotFrame = proxy.plotFrame else { return }
                            let origin = geo[plotFrame].origin
                            let xPos = location.x - origin.x
                            if let label: String = proxy.value(atX: xPos) {
                                hoveredXLabel = label
                            }
                        case .ended:
                            hoveredXLabel = nil
                        }
                    }
            }
        }
    }

    private func formatValue(_ value: Double) -> String {
        let base = value.rounded() == value ? String(Int(value)) : String(format: "%.2f", value)
        if let unit = spec.unit, !unit.isEmpty {
            return unit == "$" ? "$\(base)" : "\(base) \(unit)"
        }
        return base
    }

    #if os(macOS)
        @MainActor
        private func exportPNG() {
            let renderTarget = VStack(alignment: .leading, spacing: 10) {
                if let title = spec.title {
                    Text(verbatim: title)
                        .font(.system(size: 15, weight: .semibold))
                }
                if let subtitle = spec.subtitle {
                    Text(verbatim: subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                chartBody
                    .frame(width: 600, height: 280)
            }
            .padding(20)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, colorScheme)

            let renderer = ImageRenderer(content: renderTarget)
            renderer.scale = 2.0
            guard let image = renderer.nsImage,
                let tiff = image.tiffRepresentation,
                let rep = NSBitmapImageRep(data: tiff),
                let pngData = rep.representation(using: .png, properties: [:])
            else { return }

            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]
            let slug = (spec.title ?? "ohm-chart")
                .lowercased()
                .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            panel.nameFieldStringValue = "\(slug.isEmpty ? "ohm-chart" : slug).png"
            if panel.runModal() == .OK, let url = panel.url {
                try? pngData.write(to: url, options: .atomic)
                exported = true
                Task {
                    try? await Task.sleep(for: .seconds(1.8))
                    exported = false
                }
            }
        }
    #endif
}

// MARK: - Sandboxed Zero-Network Inline Visual Card (HTML / SVG / Mermaid)

struct OrbitAskVisualCard: View {
    let kind: OrbitAskVisualKind
    let source: String

    @Environment(\.colorScheme) private var colorScheme
    @State private var contentHeight: CGFloat = 220
    @State private var isExpanded = false
    @State private var copied = false

    private var wrappedHTML: String {
        Self.buildSandboxedHTML(kind: kind, source: source, isDark: colorScheme == .dark)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Label(kind.label, systemImage: kind == .svg ? "scribble.variable" : "sparkles.rectangle.stack")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button {
                    isExpanded = true
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help("Expand visual")

                #if os(macOS)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(source, forType: .string)
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            copied = false
                        }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                    .help("Copy source")
                #endif
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)

            Divider().opacity(0.45)

            OrbitSandboxedVisualWebView(html: wrappedHTML, contentHeight: $contentHeight)
                .frame(height: min(max(contentHeight, 120), 520))
        }
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(cardBackground)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.09), lineWidth: 0.5)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .sheet(isPresented: $isExpanded) {
            expandedSheet
        }
    }

    private var cardBackground: Color {
        #if os(macOS)
            Color(nsColor: .controlBackgroundColor)
        #else
            Color(.secondarySystemBackground)
        #endif
    }

    private var expandedSheet: some View {
        VStack(spacing: 0) {
            HStack {
                Text(kind.label)
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                Button("Done") { isExpanded = false }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            Divider()
            OrbitSandboxedVisualWebView(html: wrappedHTML, contentHeight: .constant(600))
                .frame(minWidth: 680, minHeight: 480)
        }
        .frame(width: 760, height: 560)
    }

    /// Wraps raw HTML, SVG, or Mermaid text in a strict zero-network CSP document with native
    /// Apple system typography and light/dark CSS tokens.
    static func buildSandboxedHTML(kind: OrbitAskVisualKind, source: String, isDark: Bool) -> String {
        let bg = isDark ? "#1c1c1e" : "#ffffff"
        let surface = isDark ? "#262629" : "#f5f5f7"
        let fg = isDark ? "#f5f5f7" : "#1d1d1f"
        let muted = isDark ? "#a1a1a6" : "#6e6e73"
        let border = isDark ? "rgba(255,255,255,0.12)" : "rgba(0,0,0,0.10)"
        let accent = isDark ? "#0a84ff" : "#007aff"

        let bodyContent: String
        switch kind {
        case .html:
            bodyContent = source
        case .svg:
            bodyContent = "<div class=\"ohm-svg-wrap\">\(source)</div>"
        case .mermaid:
            let escaped =
                source
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
            bodyContent = "<pre class=\"ohm-diagram-code\">\(escaped)</pre>"
        }

        return """
            <!doctype html>
            <html>
            <head>
            <meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src data: blob:; font-src data:;">
            <style>
              :root {
                color-scheme: \(isDark ? "dark" : "light");
                --bg: \(bg);
                --surface: \(surface);
                --fg: \(fg);
                --muted: \(muted);
                --border: \(border);
                --accent: \(accent);
              }
              * { box-sizing: border-box; }
              html, body {
                margin: 0;
                padding: 0;
                background: transparent;
                color: var(--fg);
                font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
                font-size: 13.5px;
                line-height: 1.5;
                overflow-x: auto;
              }
              #ohm-root { padding: 14px 16px; }
              .ohm-svg-wrap { display: flex; justify-content: center; align-items: center; }
              .ohm-svg-wrap svg { max-width: 100%; height: auto; display: block; }
              .ohm-diagram-code {
                margin: 0;
                padding: 12px;
                border-radius: 8px;
                background: var(--surface);
                border: 0.5px solid var(--border);
                font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
                font-size: 12px;
                white-space: pre-wrap;
                color: var(--fg);
              }
            </style>
            </head>
            <body>
            <div id="ohm-root">\(bodyContent)</div>
            <script>
              (function() {
                function report() {
                  var root = document.getElementById('ohm-root');
                  if (!root) return;
                  var h = Math.ceil(root.getBoundingClientRect().height);
                  if (h > 0 && window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.ohmVisualHeight) {
                    window.webkit.messageHandlers.ohmVisualHeight.postMessage(h);
                  }
                }
                window.addEventListener('load', report);
                if (typeof ResizeObserver !== 'undefined') {
                  new ResizeObserver(report).observe(document.getElementById('ohm-root'));
                }
                setTimeout(report, 60);
              })();
            </script>
            </body>
            </html>
            """
    }
}

#if os(macOS)
    private struct OrbitSandboxedVisualWebView: NSViewRepresentable {
        let html: String
        @Binding var contentHeight: CGFloat

        func makeCoordinator() -> Coordinator {
            Coordinator(contentHeight: $contentHeight)
        }

        func makeNSView(context: Context) -> WKWebView {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.userContentController.add(context.coordinator, name: "ohmVisualHeight")
            let webView = WKWebView(frame: .zero, configuration: config)
            webView.navigationDelegate = context.coordinator
            webView.setValue(false, forKey: "drawsBackground")
            context.coordinator.lastHTML = html
            webView.loadHTMLString(html, baseURL: nil)
            return webView
        }

        func updateNSView(_ webView: WKWebView, context: Context) {
            if context.coordinator.lastHTML != html {
                context.coordinator.lastHTML = html
                webView.loadHTMLString(html, baseURL: nil)
            }
        }

        static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
            webView.configuration.userContentController.removeScriptMessageHandler(forName: "ohmVisualHeight")
            webView.navigationDelegate = nil
        }

        @MainActor
        final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
            @Binding var contentHeight: CGFloat
            var lastHTML: String = ""

            init(contentHeight: Binding<CGFloat>) {
                _contentHeight = contentHeight
            }

            func webView(
                _ webView: WKWebView,
                decidePolicyFor navigationAction: WKNavigationAction,
                decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
            ) {
                if navigationAction.navigationType == .other,
                    navigationAction.request.url?.absoluteString == "about:blank"
                {
                    decisionHandler(.allow)
                } else {
                    decisionHandler(.cancel)
                }
            }

            func userContentController(
                _ userContentController: WKUserContentController,
                didReceive message: WKScriptMessage
            ) {
                guard message.name == "ohmVisualHeight" else { return }
                if let height = message.body as? CGFloat, height > 0 {
                    if abs(contentHeight - height) > 2 {
                        contentHeight = height
                    }
                } else if let num = message.body as? NSNumber, num.doubleValue > 0 {
                    let h = CGFloat(num.doubleValue)
                    if abs(contentHeight - h) > 2 {
                        contentHeight = h
                    }
                }
            }
        }
    }
#else
    private struct OrbitSandboxedVisualWebView: UIViewRepresentable {
        let html: String
        @Binding var contentHeight: CGFloat

        func makeCoordinator() -> Coordinator {
            Coordinator(contentHeight: $contentHeight)
        }

        func makeUIView(context: Context) -> WKWebView {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.userContentController.add(context.coordinator, name: "ohmVisualHeight")
            let webView = WKWebView(frame: .zero, configuration: config)
            webView.navigationDelegate = context.coordinator
            webView.isOpaque = false
            webView.backgroundColor = .clear
            webView.scrollView.isScrollEnabled = false
            context.coordinator.lastHTML = html
            webView.loadHTMLString(html, baseURL: nil)
            return webView
        }

        func updateUIView(_ webView: WKWebView, context: Context) {
            if context.coordinator.lastHTML != html {
                context.coordinator.lastHTML = html
                webView.loadHTMLString(html, baseURL: nil)
            }
        }

        static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
            webView.configuration.userContentController.removeScriptMessageHandler(forName: "ohmVisualHeight")
            webView.navigationDelegate = nil
        }

        @MainActor
        final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
            @Binding var contentHeight: CGFloat
            var lastHTML: String = ""

            init(contentHeight: Binding<CGFloat>) {
                _contentHeight = contentHeight
            }

            func webView(
                _ webView: WKWebView,
                decidePolicyFor navigationAction: WKNavigationAction,
                decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
            ) {
                if navigationAction.navigationType == .other,
                    navigationAction.request.url?.absoluteString == "about:blank"
                {
                    decisionHandler(.allow)
                } else {
                    decisionHandler(.cancel)
                }
            }

            func userContentController(
                _ userContentController: WKUserContentController,
                didReceive message: WKScriptMessage
            ) {
                guard message.name == "ohmVisualHeight", let num = message.body as? NSNumber else { return }
                let h = CGFloat(num.doubleValue)
                if h > 0, abs(contentHeight - h) > 2 {
                    contentHeight = h
                }
            }
        }
    }
#endif
