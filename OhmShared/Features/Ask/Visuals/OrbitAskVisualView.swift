import SwiftUI

/// A visual in a reply: a calm placeholder while it is written, then the
/// visual itself, with no box around it.
struct OrbitAskVisualView: View {
    // MARK: - Variables

    let block: OrbitAskVisualBlock
    /// The size of the reply's text.
    var fontSize: CGFloat = 14

    @Environment(\.self) private var environment
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL
    @Environment(\.orbitAskVisualHost) private var host
    @Environment(\.orbitAskPlaces) private var places
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1
    @State private var model = OrbitAskVisualModel()
    @State private var width: CGFloat = 0
    @State private var sheet: OrbitAskVisualSheet.Page?

    private var theme: OrbitAskVisualTheme {
        OrbitAskVisualTheme(colorScheme: colorScheme, environment: environment, fontSize: fontSize * textScale)
    }
    /// Show complete pieces of the reply as it arrives. A program can only
    /// start once the entire answer has been checked.
    private var preview: OrbitAskVisualBlock? {
        guard block.kind == .html, host.isStreaming,
            !block.source.contains("data-steps"), !block.isComplete || block.needsPreflight
        else { return nil }
        let text = block.source.prefix(
            upTo: block.source.range(of: "<script", options: .caseInsensitive)?.lowerBound ?? block.source.endIndex)
        guard let end = text.matches(of: /<\/(?:div|section|article|p|h[1-6]|figure|tr|table|output|label|ul|ol)>/).last
        else {
            return nil
        }
        return OrbitAskVisualBlock(kind: .html, source: String(text[..<end.range.upperBound]), isComplete: true)
    }

    private var chart: OrbitAskChartSpec? {
        block.kind == .chart && block.isComplete ? OrbitAskChartSpec.parse(json: block.source) : nil
    }
    private var reservedHeight: CGFloat {
        guard block.kind == .chart else { return block.reservedHeight }
        return OrbitAskChartView.height(
            width: width, fontSize: theme.fontSize, hasSubtitle: block.source.contains("\"subtitle\""))
    }

    // MARK: - Body

    var body: some View {
        let chart = chart
        let preview = preview
        let failure = failureText(chart: chart)
        ZStack(alignment: .topLeading) {
            if let failure {
                failureRow(failure)
            } else if let chart {
                OrbitAskChartView(spec: chart, theme: theme)
                    .transition(.opacity)
                    .modifier(controls(chart: chart))
            } else if preview == nil
                && (block.kind == .chart || !block.isComplete
                    || (host.isStreaming && block.needsPreflight))
            {
                OrbitAskVisualBuildingView(block: block)
                    .frame(height: reservedHeight)
                    .transition(.opacity)
            } else {
                // The same native surface stays attached as each preview
                // becomes interactive. A fading copy could take its page back.
                drawn(preview ?? block)
                    .frame(minHeight: preview == nil ? nil : reservedHeight, alignment: .top)
                    .modifier(controls(chart: nil))
                    .allowsHitTesting(preview == nil)
                    .accessibilityHidden(preview != nil)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // A streaming preview becoming interactive keeps the same viewport.
        .onDisappear { model.moved(isNear: false, width: 0) }
        .onGeometryChange(for: Placement.self) { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            // Close enough to the screen that it is ready by the time it gets there.
            let window = proxy.bounds(of: .scrollView)
            return Placement(
                isNear: window?.insetBy(dx: 0, dy: -240).intersects(bounds) ?? true, isCut: (window?.minY ?? 0) > 0,
                width: proxy.size.width)
        } action: { placement in
            width = placement.width
            model.moved(isNear: placement.isNear, isCut: placement.isCut, width: placement.width)
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: block.isComplete)
        .sheet(item: $sheet) { page in
            OrbitAskVisualSheet(
                block: block, theme: theme, page: page, model: model, hasMoments: host.videoPage() != nil
            ) {
                perform($0)
            }
        }
    }

    // MARK: - Actions - Subviews

    private func drawn(_ shown: OrbitAskVisualBlock) -> some View {
        ZStack(alignment: .topLeading) {
            // One too far away to be drawn yet only keeps its room.
            Color.clear
            if let page = model.page {
                OrbitAskVisualSurface(webView: page.webView)
                    .opacity(model.isLive ? 1 : 0)
                    .accessibilityLabel(Text(verbatim: block.displayTitle))
            }
            if !model.isLive {
                if let picture = model.picture {
                    Image(decorative: picture, scale: 1).resizable()
                        .onHover { if $0 { model.wake() } }
                        .onTapGesture { model.wake() }
                } else if model.phase == .waiting, model.page != nil {
                    OrbitAskVisualBuildingView(block: block)
                        .transition(.opacity)
                }
            }
        }
        .animation(reduceMotion || model.phase == .waiting ? nil : .smooth(duration: 0.35), value: model.phase)
        // The model moves the height itself, outside the fade's animation.
        .frame(height: model.height ?? reservedHeight, alignment: .top)
        .clipped()
        .onChange(of: DrawingKey(block: shown, theme: theme, turnID: host.turnID), initial: true) {
            model.glides = !reduceMotion
            model.onGrowAbove = { [weak places] in places?.growsAbove(host.turnID) }
            model.onState = shown == block ? host.remember : nil
            model.onRequest = { perform($0) }
            model.set(
                OrbitAskVisualDrawing(
                    block: shown, theme: theme, state: host.states?[shown.key], turnID: host.turnID,
                    hasMoments: host.videoPage() != nil))
        }
    }

    private func controls(chart: OrbitAskChartSpec?) -> OrbitAskVisualControls {
        OrbitAskVisualControls(
            block: block, theme: theme, isDrawing: model.isDrawing,
            expand: { sheet = $0 },
            picture: {
                if let chart { return OrbitAskChartView.picture(of: chart, theme: theme) }
                return await model.currentPicture()
            },
            svg: { await model.svg() })
    }

    private func failureRow(_ text: String) -> some View {
        HStack(spacing: 8) {
            Label {
                Text(verbatim: text)
            } icon: {
                Image(systemName: "exclamationmark.triangle")
            }
            .foregroundStyle(.secondary)
            .lineLimit(1)
            Spacer(minLength: 0)
            // Drawing the same source again helps only when its page went away.
            if model.phase == .failed(.stopped) {
                Button("Try Again") { model.retry() }
            } else if let retry = host.retry() {
                Button("Try Again", action: retry)
            }
            Button("Source") { sheet = .source }
        }
        .buttonStyle(.borderless)
        .font(.callout)
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }

    // MARK: - Actions

    private func failureText(chart: OrbitAskChartSpec?) -> String? {
        if !block.isComplete { return host.isStreaming ? nil : String(localized: "Visual didn’t finish") }
        if block.kind == .chart { return chart == nil ? String(localized: "Chart can’t be read") : nil }
        return switch model.phase {
        case .failed(.empty): String(localized: "Visual is empty")
        case .failed(.diagram): String(localized: "Diagram can’t be drawn")
        case .failed(.stopped), .failed(.program): String(localized: "Visual stopped")
        case .waiting, .ready: nil
        }
    }

    private func perform(_ request: OrbitAskVisualRequest) {
        switch request {
        case .open(let url): openURL(url)
        case .ask(let prompt): host.ask?(prompt)
        case .seek(let seconds):
            if let page = host.videoPage() { openURL(OrbitAskVideoMoment(page: page, seconds: seconds).url) }
        }
    }
}

// MARK: - Types

private struct Placement: Equatable {
    let isNear: Bool
    /// Whether it starts above the window.
    let isCut: Bool
    let width: CGFloat
}

private struct DrawingKey: Equatable {
    let block: OrbitAskVisualBlock
    let theme: OrbitAskVisualTheme
    let turnID: UUID?
}
