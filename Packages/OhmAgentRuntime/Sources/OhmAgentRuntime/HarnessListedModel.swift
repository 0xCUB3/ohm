import Foundation

/// A model as its provider's own live catalog lists it.
public struct HarnessListedModel: Codable, Sendable, Equatable {
    // MARK: - Variables

    public let id: String
    public let name: String
    public let resolvedID: String?
    public let isDefault: Bool?
    /// What the catalog says the model is for.
    public let summary: String
    /// US dollars for a million tokens read and a million written, when the catalog says.
    public let inputPrice: Double?
    public let outputPrice: Double?
    /// The release its full name carries, such as 5 and 5.
    public let version: [Int]
    /// How hard it can think, and whether it can answer faster, where the catalog says.
    public let efforts: [HarnessReasoningEffort]
    public let defaultEffort: HarnessReasoningEffort?
    public let supportsFast: Bool?
    /// The most tokens it can work in, where the catalog says.
    public let contextWindow: Int?

    /// The name with its release, which some lists leave out of it.
    var releaseName: String {
        guard let resolvedID, resolvedID != id, !version.isEmpty else { return name }
        // A context size is separate from the release, which can be part of a word like K3.
        let modelName = name.replacing(/(?i)\b\d+(?:\.\d+)?\s*[km]\s*context\b/, with: "")
        guard !modelName.contains(where: \.isNumber) else { return name }
        return "\(name) \(version.map(String.init).joined(separator: "."))"
    }

    /// What one small request, mostly read, costs next to another model's.
    var titleCost: Double? {
        guard let inputPrice, let outputPrice else { return nil }
        return inputPrice * 25 + outputPrice
    }

    // MARK: - Initializers

    /// `fullName` is the exact release `id` stands for, which its version is read from.
    public init(
        id: String, name: String, summary: String, fullName: String? = nil, efforts: [String] = [],
        defaultEffort: String? = nil, supportsFast: Bool? = nil, contextWindow: Int? = nil, isDefault: Bool? = nil
    ) {
        self.id = id
        self.name = name
        resolvedID = fullName
        self.isDefault = isDefault
        self.summary = summary
        var seen = Set<HarnessReasoningEffort>()
        self.efforts = efforts.compactMap(HarnessReasoningEffort.init(rawValue:)).filter { seen.insert($0).inserted }
        self.defaultEffort = defaultEffort.flatMap(HarnessReasoningEffort.init(rawValue:))
        self.supportsFast = supportsFast
        self.contextWindow = contextWindow
        let price = summary.firstMatch(of: /\$(\d+(?:\.\d+)?)\s*\/\s*\$(\d+(?:\.\d+)?)/)
        inputPrice = price.flatMap { Double($0.output.1) }
        outputPrice = price.flatMap { Double($0.output.2) }
        // A date, such as 20260401, is no part of the version.
        version =
            (fullName ?? id).firstMatch(of: /(?:^|[^\d])(\d{1,3}(?:[.\-]\d{1,3})*)(?!\d)/)
            .map { $0.output.1.split { $0 == "." || $0 == "-" }.compactMap { Int($0) } } ?? []
    }
}

/// How one provider's catalog says a model is small, which each adapter keeps
/// beside the code that reads that catalog. It names no model, so a new one
/// counts as soon as the catalog lists it.
struct HarnessSmallTier: Sendable {
    // MARK: - Variables

    /// Words a small model's summary has, the surest first.
    let signs: [String]
    /// Words that mark a model its maker has replaced.
    let agingSigns: [String]

    // MARK: - Actions

    /// `models` with the best to write a title first, and whether each is small enough to be picked by itself: the
    /// cheapest where the catalog has prices, else a current model over an aging one, the surest sign, then the
    /// newest.
    func ranked(_ models: [HarnessListedModel]) -> [(model: HarnessListedModel, isSmall: Bool)] {
        models.map { model in
            let summary = model.summary.lowercased()
            let sign = signs.firstIndex { summary.contains($0) }
            let isAging = agingSigns.contains { summary.contains($0) }
            return Ranked(
                model: model, isSmall: sign != nil || model.titleCost != nil,
                order: [
                    model.titleCost ?? .infinity, sign == nil ? 1 : 0, isAging ? 1 : 0, Double(sign ?? signs.count),
                ])
        }.sorted { first, second in
            if first.order != second.order { return first.order.lexicographicallyPrecedes(second.order) }
            return second.model.version.lexicographicallyPrecedes(first.model.version)
        }.map { ($0.model, $0.isSmall) }
    }

    private struct Ranked {
        let model: HarnessListedModel
        let isSmall: Bool
        /// Its cost and what its summary says, each lower for a better pick.
        let order: [Double]
    }
}
