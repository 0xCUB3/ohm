import Foundation
import OhmMemory

/// Words to write in place of others, such as a name's own spelling or a phrase for a shorthand.
struct OhmVoiceReplacement: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var spoken = ""
    var written = ""
}

/// When a dictation ends, by what the person does with the shortcut.
struct OhmVoiceActivation: Hashable, Identifiable, Sendable {
    // MARK: - Static Variables

    /// Shorter than this, a press is a tap.
    private static let shortestHold: TimeInterval = 0.35

    static let automatic = OhmVoiceActivation(
        id: "automatic", title: String(localized: "Hold or tap")
    ) { $0 > shortestHold }
    static let hold = OhmVoiceActivation(
        id: "hold", title: String(localized: "Hold to talk")
    ) { _ in true }
    static let toggle = OhmVoiceActivation(
        id: "toggle", title: String(localized: "Tap to start and stop")
    ) { _ in false }
    static let all = [automatic, hold, toggle]

    // MARK: - Variables

    let id: String
    let title: String
    /// Whether letting go ends the dictation that this press began that many seconds ago.
    let endsOnRelease: @Sendable (_ held: TimeInterval) -> Bool

    // MARK: - Actions - Finding

    static func named(_ id: String) -> OhmVoiceActivation { all.first { $0.id == id } ?? automatic }

    static func == (first: Self, second: Self) -> Bool { first.id == second.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// What the person chose for dictation and meetings. Dictation is off until they turn it on.
struct OhmVoicePreferences: Codable, Equatable, Sendable {
    // MARK: - Static Variables

    static let key = "ohm.voice.preferences"
    /// The most phrases the recognizer takes.
    private static let vocabularyLimit = 100

    // MARK: - Variables

    var isDictationEnabled = false
    var shortcut = OhmVoiceShortcut.optionSpace
    private var activationID = OhmVoiceActivation.automatic.id
    /// The mode used where no app or website chooses one.
    var modeID = OhmVoiceMode.clean.id
    var picksModeByPlace = true
    private var engineID = OhmVoiceEngine.fast.id
    var capturesSystemAudio = true
    var customModes: [OhmVoiceMode] = []
    /// The apps and websites of the built-in modes the person changed them for.
    var builtInTriggers: [OhmVoiceMode.ID: [String]] = [:]
    var vocabulary: [String] = []
    var replacements: [OhmVoiceReplacement] = []

    var activation: OhmVoiceActivation {
        get { .named(activationID) }
        set { activationID = newValue.id }
    }
    var engine: OhmVoiceEngine {
        get { .named(engineID) }
        set { engineID = newValue.id }
    }

    var modes: [OhmVoiceMode] {
        OhmVoiceMode.builtIn.map { mode in
            var mode = mode
            mode.triggers = builtInTriggers[mode.id] ?? mode.triggers
            return mode
        } + customModes
    }

    /// What the recognizer should expect to hear: the person's words, then the shorthands they say.
    var contextualStrings: [String] {
        var seen = Set<String>()
        let phrases = (vocabulary + replacements.map(\.spoken)).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return Array(
            phrases.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }.prefix(Self.vocabularyLimit))
    }

    // MARK: - Initializers

    init() {}

    /// Whatever is missing or no longer readable is as it is at first, so one bad value never loses the rest.
    init(from decoder: any Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        func read<Value: Decodable>(_ key: CodingKeys, into value: inout Value) {
            if let found = try? saved.decodeIfPresent(Value.self, forKey: key) { value = found }
        }
        read(.isDictationEnabled, into: &isDictationEnabled)
        read(.shortcut, into: &shortcut)
        read(.activationID, into: &activationID)
        read(.modeID, into: &modeID)
        read(.picksModeByPlace, into: &picksModeByPlace)
        read(.engineID, into: &engineID)
        read(.capturesSystemAudio, into: &capturesSystemAudio)
        read(.customModes, into: &customModes)
        read(.builtInTriggers, into: &builtInTriggers)
        read(.vocabulary, into: &vocabulary)
        read(.replacements, into: &replacements)
    }

    // MARK: - Actions - Modes

    func mode(_ id: OhmVoiceMode.ID) -> OhmVoiceMode { modes.first { $0.id == id } ?? .clean }

    /// The mode for `context`: the person's own that names its app or website, a built-in one that does, or the one
    /// they use elsewhere.
    func mode(for context: OhmVoiceContext) -> OhmVoiceMode {
        guard picksModeByPlace, !context.isClosed else { return mode(modeID) }
        return (customModes + modes).first { $0.isTriggered(by: context) } ?? mode(modeID)
    }

    mutating func save(_ mode: OhmVoiceMode) {
        if let index = customModes.firstIndex(where: { $0.id == mode.id }) {
            customModes[index] = mode
        } else {
            builtInTriggers[mode.id] = mode.triggers
        }
    }

    mutating func delete(_ mode: OhmVoiceMode) {
        customModes.removeAll { $0.id == mode.id }
        if modeID == mode.id { modeID = OhmVoiceMode.clean.id }
    }

    // MARK: - Actions - Persistence

    static func load(from defaults: UserDefaults = ExternalMemoryPreferences.sharedDefaults) -> OhmVoicePreferences {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? .init()
    }

    func save(to defaults: UserDefaults = ExternalMemoryPreferences.sharedDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}
