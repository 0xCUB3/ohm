import Foundation

// MARK: - Types

public enum MemoryDistillationModel: Codable, Hashable, Sendable {
    case automatic, onDevice
    case specific(String)
    case off
}

public enum MemoryLearningCadence: String, CaseIterable, Codable, Sendable {
    case whenQuiet, daily, manualOnly
}

public struct MemoryLearningPreferences: Codable, Equatable, Sendable {
    // MARK: - Static Variables

    private static let key = "OhmMemoryLearningPreferences"

    // MARK: - Variables

    public var learnFromChats: Bool
    public var learnFromActivity: Bool
    public var distillationModel: MemoryDistillationModel
    public var cadence: MemoryLearningCadence
    public var enabledCategories: Set<MemoryCategory>
    public var separateMemorySpaceIDs: Set<UUID>
    public var dailyTokenBudget: Int

    // MARK: - Initializers

    public init(
        learnFromChats: Bool = true, learnFromActivity: Bool = false,
        distillationModel: MemoryDistillationModel = .automatic, cadence: MemoryLearningCadence = .whenQuiet,
        enabledCategories: Set<MemoryCategory> = Set(MemoryCategory.allCases),
        separateMemorySpaceIDs: Set<UUID> = [], dailyTokenBudget: Int = 32_768
    ) {
        self.learnFromChats = learnFromChats
        self.learnFromActivity = learnFromActivity
        self.distillationModel = distillationModel
        self.cadence = cadence
        self.enabledCategories = enabledCategories
        self.separateMemorySpaceIDs = separateMemorySpaceIDs
        self.dailyTokenBudget = dailyTokenBudget
    }

    // MARK: - Actions - Persistence

    public static func load(from defaults: UserDefaults = ExternalMemoryPreferences.sharedDefaults) -> Self {
        guard let data = defaults.data(forKey: key) else { return Self() }
        return (try? JSONDecoder().decode(Self.self, from: data)) ?? Self()
    }

    public func save(to defaults: UserDefaults = ExternalMemoryPreferences.sharedDefaults) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }

    // MARK: - Actions - Learning

    public func defaultOwner(for category: MemoryCategory, spaceID: UUID?) -> MemoryOwner {
        guard let spaceID else { return .shared }
        return category.sharedByDefault && !separateMemorySpaceIDs.contains(spaceID) ? .shared : .space(spaceID)
    }

    public func allowsDistillation(isRemote: Bool, remoteAuthorized: Bool, isPrivateSpace: Bool, isLockedSpace: Bool)
        -> Bool
    {
        MemoryWriteGate().allowsDistillation(
            enabled: distillationModel != .off && dailyTokenBudget > 0, privateSpace: isPrivateSpace,
            locked: isLockedSpace, remote: isRemote, onDevice: distillationModel == .onDevice,
            remoteAuthorized: remoteAuthorized)
    }
}
