import Charts
import SwiftUI

/// An `ohm-chart` drawn with Swift Charts, straight on the chat.
struct OrbitAskChartView: View {
    // MARK: - Variables

    let spec: OrbitAskChartSpec
    let theme: OrbitAskVisualTheme
    /// Whether it takes the height it is given, as in a sheet.
    var fills = false

    @Environment(\.orbitAskWidth) private var contentWidth
    @State private var hoveredLabel: String?
    @State private var hoveredNumber: Double?
    @State private var hoveredAngle: Double?

    private var width: CGFloat { contentWidth ?? 0 }

    /// Numbers get an even scale; a bar stands for its own category.
    private var isContinuous: Bool { spec.usesNumericXAxis && spec.kind != .bar }
    private var colors: [Color] {
        // One series is the chat's accent; several need hues that stay apart.
        spec.kind != .pie && spec.series.count == 1 ? [theme.accentColor] : theme.chartColors
    }
    private var readout: String? {
        guard let label = hoveredPointLabel else { return nil }
        let values = spec.series.compactMap { series in
            series.points.first { $0.xLabel == label }.map { point in
                spec.series.count > 1 ? "\(series.name) \(format(point.y))" : format(point.y)
            }
        }
        return values.isEmpty ? nil : ([label] + values).joined(separator: "\n")
    }
    private var hoveredPointLabel: String? {
        guard isContinuous else { return hoveredLabel }
        guard let hoveredNumber else { return nil }
        return spec.series.flatMap(\.points)
            .min { abs(($0.xNumber ?? 0) - hoveredNumber) < abs(($1.xNumber ?? 0) - hoveredNumber) }?.xLabel
    }
    private var hoveredSlice: OrbitAskChartSpec.DataPoint? {
        guard let hoveredAngle else { return nil }
        var turned = 0.0
        return spec.series[0].points.first { point in
            turned += max(0, point.y)
            return hoveredAngle <= turned
        }
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if spec.title != nil || spec.subtitle != nil { header }
            plot
                .chartForegroundStyleScale(domain: domain, range: domain.indices.map { colors[$0 % colors.count] })
                .chartLegend(position: .bottom, alignment: spec.kind == .pie ? .center : .leading)
                .chartLegend(domain.count > 1 ? .visible : .hidden)
                .frame(height: fills ? nil : Self.plotHeight(width: width))
        }
        .accessibilityElement(children: .contain)
    }

    private var domain: [String] {
        spec.kind == .pie ? spec.series[0].points.map(\.xLabel) : spec.series.map(\.name)
    }

    // MARK: - Actions - Subviews

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let title = spec.title {
                Text(verbatim: title).font(.system(size: theme.fontSize, weight: .semibold))
            }
            if let subtitle = spec.subtitle {
                Text(verbatim: subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        // Room for the controls over the corner.
        .padding(.trailing, 60)
    }

    @ViewBuilder private var plot: some View {
        if spec.kind == .pie {
            Chart(spec.series[0].points) { point in
                SectorMark(angle: .value(point.xLabel, max(0, point.y)), innerRadius: .ratio(0.6), angularInset: 1.2)
                    .cornerRadius(3)
                    .foregroundStyle(by: .value("Category", point.xLabel))
                    .opacity(hoveredSlice == nil || hoveredSlice == point ? 1 : 0.45)
            }
            .chartAngleSelection(value: $hoveredAngle)
            .chartBackground { _ in
                if let slice = hoveredSlice {
                    VStack(spacing: 1) {
                        Text(verbatim: format(slice.y)).font(.system(size: 17, weight: .semibold)).monospacedDigit()
                        Text(verbatim: slice.xLabel).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
            }
        } else if isContinuous {
            axes(Chart { marks { .value(spec.xLabel ?? "X", $0.xNumber ?? 0) } })
                .chartXSelection(value: $hoveredNumber)
                .chartXScale(domain: numbers)
                .chartXAxis {
                    AxisMarks { value in
                        AxisValueLabel(anchor: value.index == 0 ? .topLeading : .top) {
                            // A year or an id reads wrong with a thousands mark.
                            if let number = value.as(Double.self) {
                                Text(number, format: .number.grouping(.never))
                            }
                        }
                    }
                }
        } else {
            axes(Chart { marks { .value(spec.xLabel ?? "Category", $0.xLabel) } })
                .chartXSelection(value: $hoveredLabel)
                .chartXAxis { AxisMarks(values: shownLabels) { _ in AxisValueLabel() } }
        }
    }

    private func axes(_ chart: some View) -> some View {
        chart
            .chartYAxis {
                AxisMarks { _ in
                    AxisGridLine().foregroundStyle(Color.primary.opacity(0.1))
                    AxisValueLabel()
                }
            }
            .modifier(OrbitAskChartAxisNames(x: spec.xLabel, y: spec.yLabel ?? spec.unit))
    }

    @ChartContentBuilder
    private func marks<X: Plottable>(
        _ x: @escaping (OrbitAskChartSpec.DataPoint) -> PlottableValue<X>
    ) -> some ChartContent {
        ForEach(spec.series) { series in
            ForEach(series.points) { point in
                mark(series, point, x(point))
            }
        }
        if let label = hoveredPointLabel,
            let point = spec.series.lazy.flatMap(\.points).first(where: { $0.xLabel == label }), let readout
        {
            RuleMark(x: x(point))
                .foregroundStyle(.secondary.opacity(spec.kind == .bar ? 0 : 0.5))
                .lineStyle(StrokeStyle(lineWidth: 1))
                .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                    Text(verbatim: readout)
                        .font(.system(size: 12)).monospacedDigit()
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
        }
    }

    @ChartContentBuilder
    private func mark<X: Plottable>(
        _ series: OrbitAskChartSpec.Series, _ point: OrbitAskChartSpec.DataPoint, _ x: PlottableValue<X>
    ) -> some ChartContent {
        let y = PlottableValue.value(spec.yLabel ?? "Value", point.y)
        let name = PlottableValue.value("Series", series.name)
        switch spec.kind {
        case .bar:
            let isDimmed = hoveredLabel != nil && hoveredLabel != point.xLabel
            if spec.isStacked {
                BarMark(x: x, y: y).foregroundStyle(by: name).cornerRadius(3).opacity(isDimmed ? 0.45 : 1)
            } else {
                BarMark(x: x, y: y, width: .ratio(0.86)).foregroundStyle(by: name)
                    .position(by: name, span: .ratio(0.62)).cornerRadius(4)
                    .opacity(isDimmed ? 0.45 : 1)
            }
        case .area:
            AreaMark(x: x, y: y, stacking: .unstacked)
                .foregroundStyle(by: name).opacity(0.14).interpolationMethod(.monotone)
            LineMark(x: x, y: y).foregroundStyle(by: name).interpolationMethod(.monotone)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        case .line:
            LineMark(x: x, y: y).foregroundStyle(by: name).interpolationMethod(.monotone)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            if hoveredPointLabel == point.xLabel || series.points.count == 1 {
                PointMark(x: x, y: y).foregroundStyle(by: name).symbolSize(56)
            }
        case .point, .scatter, .pie, .donut:
            PointMark(x: x, y: y).foregroundStyle(by: name).symbolSize(52)
        }
    }

    // MARK: - Actions

    private static func plotHeight(width: CGFloat) -> CGFloat { width > 480 ? 260 : 210 }

    /// The height of a chart with a title, which one still being written takes.
    static func height(width: CGFloat, fontSize: CGFloat, hasSubtitle: Bool) -> CGFloat {
        plotHeight(width: width) + 10 + (fontSize * 1.2).rounded(.up) + (hasSubtitle ? 17 : 0)
    }

    /// The numbers the points span, with no empty scale on either side.
    private var numbers: ClosedRange<Double> {
        let numbers = spec.series.flatMap(\.points).compactMap(\.xNumber)
        let low = numbers.min() ?? 0
        let high = numbers.max() ?? 1
        return low < high ? low...high : (low - 1)...(high + 1)
    }

    /// The category labels there is room for.
    private var shownLabels: [String] {
        var seen = Set<String>()
        let labels = spec.series.flatMap(\.points).map(\.xLabel).filter { seen.insert($0).inserted }
        let longest = CGFloat(labels.map(\.count).max() ?? 1) * 6 + 10
        let room = max(1, Int(max(width - 40, 240) / longest))
        let step = max(1, Int((Double(labels.count) / Double(room)).rounded(.up)))
        return labels.enumerated().filter { $0.offset % step == 0 }.map(\.element)
    }

    private func format(_ value: Double) -> String {
        let number = value.formatted(.number.precision(.fractionLength(0...2)))
        guard let unit = spec.unit, !unit.isEmpty else { return number }
        if ["$", "€", "£", "¥"].contains(unit) { return unit + number }
        return unit == "%" ? number + unit : "\(number) \(unit)"
    }

    /// The chart as a picture, for the pasteboard or a file.
    static func picture(of spec: OrbitAskChartSpec, theme: OrbitAskVisualTheme) -> CGImage? {
        let renderer = ImageRenderer(
            content: OrbitAskChartView(spec: spec, theme: theme).frame(width: 680)
                .environment(\.orbitAskWidth, 680)
                .environment(\.colorScheme, theme.isDark ? .dark : .light))
        renderer.scale = 2
        return renderer.cgImage
    }
}

/// Names the axes that have a name, so the others take no room.
private struct OrbitAskChartAxisNames: ViewModifier {
    let x: String?
    let y: String?

    func body(content: Content) -> some View {
        if let x, let y {
            content.chartXAxisLabel(x, alignment: .center).chartYAxisLabel(y, alignment: .leading)
        } else if let x {
            content.chartXAxisLabel(x, alignment: .center)
        } else if let y {
            content.chartYAxisLabel(y, alignment: .leading)
        } else {
            content
        }
    }
}
