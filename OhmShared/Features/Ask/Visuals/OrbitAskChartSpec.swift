import Foundation

/// Decoded specification for a native Swift Charts card (`ohm-chart` fenced JSON).
struct OrbitAskChartSpec: Equatable, Sendable {
    enum ChartKind: String, Codable, Sendable, Equatable {
        case line
        case bar
        case area
        case point
        case scatter
        case pie
        case donut

        var normalized: ChartKind {
            switch self {
            case .scatter: .point
            case .donut: .pie
            case .line, .bar, .area, .point, .pie: self
            }
        }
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
    /// Whether bars of several series pile up rather than stand side by side.
    let isStacked: Bool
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
            isStacked: root["stacked"] as? Bool ?? false,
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
