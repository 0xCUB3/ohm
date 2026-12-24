public struct HarnessModel: Sendable, Hashable, Identifiable, Codable {
    public let id: String
    public let name: String
    public let efforts: [HarnessReasoningEffort]
    public let defaultEffort: HarnessReasoningEffort
    public let supportsFast: Bool
    public let fastTierID: String?
    public let isDefault: Bool

    public init(
        id: String,
        name: String,
        efforts: [HarnessReasoningEffort],
        defaultEffort: HarnessReasoningEffort,
        supportsFast: Bool = false,
        fastTierID: String? = nil,
        isDefault: Bool = false
    ) {
        self.id = id
        self.name = name
        self.efforts = efforts
        self.defaultEffort = defaultEffort
        self.supportsFast = supportsFast
        self.fastTierID = fastTierID ?? (supportsFast ? "priority" : nil)
        self.isDefault = isDefault
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        efforts = try c.decode([HarnessReasoningEffort].self, forKey: .efforts)
        defaultEffort = try c.decode(HarnessReasoningEffort.self, forKey: .defaultEffort)
        supportsFast = try c.decodeIfPresent(Bool.self, forKey: .supportsFast) ?? false
        fastTierID = try c.decodeIfPresent(String.self, forKey: .fastTierID) ?? (supportsFast ? "priority" : nil)
        isDefault = try c.decodeIfPresent(Bool.self, forKey: .isDefault) ?? false
    }
}
