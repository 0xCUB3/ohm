import Foundation
import Testing
@testable import OhmCore

@MainActor
@Suite("Fresh install, Space roster, and Space themes")
struct SpaceCustomizationTests {
    private static func withStorage(_ body: (OhmStorage) throws -> Void) throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-roster-\(UUID().uuidString).sqlite").path
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }
        try body(try OhmStorage(path: path))
    }

    // MARK: - Fresh install

    @Test("A fresh install starts with one Personal Space holding a blank tab and nothing else")
    func freshInstallSeed() throws {
        let store = BrowserStore()
        #expect(store.profiles.map(\.name) == ["Default"])
        let space = try #require(store.spaces.first)
        #expect(store.spaces.count == 1)
        #expect(space.name == "Personal" && space.symbolName == "person" && space.kind == .everyday && !space.isLocked)
        #expect(space.theme?.preset == .mist)
        #expect(space.profileID == store.profiles[0].id)
        #expect(store.activeSpaceID == space.id)
        #expect(store.tabs.map(\.urlString) == ["about:blank"])
        #expect(store.activeTab?.title == "New Tab")
        #expect(store.folders.isEmpty && store.laterItems.isEmpty && store.history.isEmpty)
        #expect(store.sitePolicies.isEmpty && store.routeRules.isEmpty && store.remoteDevices.isEmpty)
        #expect(!store.privateSpaceGate.isPrivate)
        #expect(store.switcherSpaces.map(\.id) == [space.id])
        #expect(store.neighborSpaceID(step: 1) == nil)
    }

    @Test("A fresh install round-trips through storage as one Space")
    func freshInstallRoundTrip() throws {
        try Self.withStorage { storage in
            let writer = BrowserStore(storage: storage)
            try writer.saveState()
            let reader = BrowserStore(storage: storage)
            #expect(try reader.loadState())
            #expect(reader.spaces == writer.spaces)
            #expect(reader.tabs == writer.tabs)
        }
    }

    @Test("A Private window starts in one unlocked Private Space on the opener's profile")
    func privateWindowSeed() throws {
        let opener = BrowserProfile(name: "Default")
        let store = BrowserStore(profile: opener, privateWindow: true)
        let space = try #require(store.spaces.first)
        #expect(store.spaces.count == 1 && space.kind == .private && !space.isLocked)
        #expect(store.profiles == [opener])
        #expect(store.privateSpaceGate.isPrivate && store.privateSpaceGate.exposed)
    }

    @Test("The demo sample still seeds Personal, Work, and a locked Private Space")
    func sampleSeed() {
        let store = BrowserStore.sample()
        #expect(store.spaces.map(\.name) == ["Personal", "Work", "Private"])
        #expect(store.spaces[2].kind == .private && store.spaces[2].isLocked)
        #expect(store.spaces.allSatisfy { $0.theme == nil })
        #expect(store.folders.map(\.name) == ["Reading"])
        #expect(store.activeSpaceID == store.spaces[0].id)
        #expect(store.activeTab?.title == "Hacker News")
    }

    // MARK: - Roster

    @Test("addSpace inserts before Private, selects it, shares the profile, and suggests an unused icon and preset")
    func addSpace() throws {
        let store = BrowserStore.sample()
        let added = store.addSpace(name: "  Research  ")
        #expect(store.spaces.map(\.name) == ["Personal", "Work", "Research", "Private"])
        #expect(added.name == "Research" && added.profileID == store.profiles[0].id)
        #expect(added.symbolName == "star")
        #expect(added.theme?.preset == .mist && added.tint == SpaceTheme.Preset.mist.legacyTint)
        #expect(store.activeSpaceID == added.id)
        #expect(store.addSpace(name: " \n ").name == "Space 4")

        let isolated = store.addSpace(name: "Client", isolated: true)
        #expect(isolated.profileID != store.profiles[0].id)
        #expect(store.profiles.contains { $0.id == isolated.profileID && $0.name == "Client" })

        // Deleting a Space and adding a new one must pick an unused "Space N" name (L9).
        let baseStore = BrowserStore() // ["Personal"]
        let s2 = baseStore.addSpace()   // "Space 2"
        let s3 = baseStore.addSpace()   // "Space 3"
        #expect(s2.name == "Space 2" && s3.name == "Space 3")
        #expect(baseStore.deleteSpace(s2.id))
        let s4 = baseStore.addSpace()
        #expect(s4.name != s3.name && Set(baseStore.spaces.map(\.name)).count == baseStore.spaces.count)
    }

    @Test("ensurePrivateSpace creates one unlocked Private Space last, once, and routing never picks it")
    func ensurePrivateSpace() throws {
        let store = BrowserStore()
        let personal = store.spaces[0].id
        let made = store.ensurePrivateSpace()
        #expect(made.kind == .private && !made.isLocked)
        #expect(store.spaces.map(\.id) == [personal, made.id])
        #expect(store.ensurePrivateSpace().id == made.id)
        #expect(store.spaces.count == 2)
        #expect(store.addSpace(name: "Work").id == store.spaces[1].id)
        #expect(store.spaces.last?.id == made.id)

        store.selectSpace(made.id)
        let opened = store.openExternal(url: URL(string: "https://example.com/a")!, sourceBundleID: nil)
        #expect(opened.spaceID != made.id)
        #expect(!store.deleteSpace(made.id))
    }

    @Test("The switcher hides an empty, inactive Private Space and shows it while active or holding tabs")
    func switcherSpaces() {
        let store = BrowserStore()
        let personal = store.spaces[0].id
        let privateSpace = store.ensurePrivateSpace()
        #expect(store.switcherSpaces.map(\.id) == [personal])
        store.selectSpace(privateSpace.id)
        #expect(store.switcherSpaces.map(\.id) == [personal, privateSpace.id])
        let tab = store.openTab(url: URL(string: "https://secret.example")!, space: privateSpace.id)
        store.selectSpace(personal)
        #expect(store.switcherSpaces.count == 2)
        #expect(store.neighborSpaceID(step: 1) == privateSpace.id)
        #expect(store.neighborSpaceID(step: -1) == privateSpace.id)
        store.closeTab(tab.id)
        #expect(store.switcherSpaces.map(\.id) == [personal])
    }

    @Test("reorderSpace moves regular Spaces and never moves a Private Space or puts one before it")
    func reorder() {
        let store = BrowserStore.sample()
        let (personal, work, privateID) = (store.spaces[0].id, store.spaces[1].id, store.spaces[2].id)
        #expect(store.reorderSpace(work, before: personal))
        #expect(store.spaces.map(\.id) == [work, personal, privateID])
        #expect(store.reorderSpace(work, before: nil))
        #expect(store.spaces.map(\.id) == [personal, work, privateID])
        #expect(!store.reorderSpace(work, before: nil))
        #expect(!store.reorderSpace(privateID, before: personal))
        #expect(!store.reorderSpace(personal, before: privateID))
        #expect(!store.reorderSpace(UUID(), before: nil))
    }

    @Test("Separate profiles are minted per Space and pruned with their site settings when unused")
    func separateProfiles() throws {
        let store = BrowserStore.sample()
        let work = store.spaces[1].id
        #expect(!store.hasSeparateProfile(work))
        #expect(store.setSeparateProfile(true, for: work).isEmpty)
        let separate = try #require(store.space(work)?.profileID)
        #expect(store.hasSeparateProfile(work) && store.profiles.count == 2)
        store.sitePolicies.append(SitePolicy(profileID: separate, etld1: "work.example"))

        #expect(store.setSeparateProfile(false, for: work) == [separate])
        #expect(store.space(work)?.profileID == store.profiles[0].id)
        #expect(store.profiles.count == 1 && !store.sitePolicies.contains { $0.profileID == separate })

        let client = store.addSpace(name: "Client", isolated: true)
        #expect(store.deleteSpace(client.id))
        #expect(store.pruneUnusedProfiles() == [client.profileID])
        #expect(store.setSeparateProfile(true, for: store.spaces[2].id).isEmpty)  // Private never gets a profile
    }

    // MARK: - Themes

    @Test("Presets that match a classic tint reproduce its exact light and calm dark stops")
    func presetParity() {
        for tint in SpaceTint.allCases {
            guard let preset = SpaceTheme.Preset(legacy: tint) else { continue }
            let theme = SpaceTheme(preset: preset)
            #expect(theme.backdrop(isDark: false) == tint.backdrop(isDark: false))
            #expect(theme.backdrop(isDark: true) == tint.backdrop(isDark: true))
            #expect(preset.legacyTint == tint)
        }
        #expect(SpaceTint.cobalt.backdrop(isDark: false) == [0xEBF2FB, 0xF7F5EE])
        #expect(SpaceTint.graphite.backdrop(isDark: true) == [0x1E1E1E, 0x161616])
    }

    @Test("Custom themes stay calm: light stops near paper, dark stops dim, intensity monotonic")
    func customBackdrop() {
        func luminance(_ hex: UInt32) -> Double {
            let c = SpaceColor.components(hex)
            return 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
        }
        let theme = SpaceTheme(custom: [0xFF3B30, 0x34C759, 0x0A84FF], angle: 135)
        #expect(theme.backdrop(isDark: false).count == 3)
        #expect(theme.backdrop(isDark: false).allSatisfy { luminance($0) > 0.8 })
        #expect(theme.backdrop(isDark: true).allSatisfy { SpaceColor.hsb($0).brightness <= 0.22 })  // Mac calibrated calm range
        let soft = SpaceTheme(custom: [0x0A84FF], intensity: 0.2).backdrop(isDark: false)[0]
        let vivid = SpaceTheme(custom: [0x0A84FF], intensity: 0.9).backdrop(isDark: false)[0]
        #expect(luminance(vivid) < luminance(soft))
        #expect(SpaceTheme(custom: [0x0A84FF]).backdrop(isDark: false).count == 2)
    }

    @Test("Themes sanitize stops, intensity, and angle, and map to the nearest classic tint")
    func sanitize() {
        let theme = SpaceTheme(custom: [0x1FF0000, 2, 3, 4], angle: -90, intensity: 7)
        #expect(theme.stops == [0xFF0000, 2, 3])
        #expect(theme.intensity == 1 && theme.angle == 270)
        #expect(SpaceTheme(custom: []).stops == [SpaceTheme.Preset.mist.accentHex])
        #expect(SpaceTheme(custom: [0x0A84FF]).legacyTint == .cobalt)
        #expect(SpaceTheme(custom: [0x2A2A2E]).legacyTint == .graphite)
        let points = SpaceTheme.gradientPoints(angle: 90)
        #expect(abs(points.start.x) < 1e-9 && abs(points.end.x - 1) < 1e-9 && abs(points.start.y - 0.5) < 1e-9)
    }

    // MARK: - Compatibility

    @Test("A Space saved before themes decodes with no theme; a damaged theme falls back instead of failing")
    func legacyAndDamagedThemeDecode() throws {
        let legacy = #"{"id":"\#(UUID())","profileID":"\#(UUID())","name":"Work","symbolName":"briefcase","tint":2,"kind":"project","isLocked":false}"#
        let space = try JSONDecoder().decode(BrowserSpace.self, from: Data(legacy.utf8))
        #expect(space.theme == nil && space.tint == .sage)

        let damaged = #"{"id":"\#(UUID())","profileID":"\#(UUID())","name":"X","symbolName":"star","tint":1,"kind":"everyday","isLocked":false,"theme":{"preset":"aurora","stops":"oops","intensity":"x"}}"#
        let tolerant = try JSONDecoder().decode(BrowserSpace.self, from: Data(damaged.utf8))
        #expect(tolerant.theme?.preset == nil && tolerant.theme?.stops == [SpaceTheme.Preset.mist.accentHex])

        let wrongType = #"{"id":"\#(UUID())","profileID":"\#(UUID())","name":"X","symbolName":"star","tint":1,"kind":"everyday","isLocked":false,"theme":42}"#
        #expect(try JSONDecoder().decode(BrowserSpace.self, from: Data(wrongType.utf8)).theme == nil)
    }

    @Test("A themed Space still writes a classic tint so older builds can read the session")
    func forwardCompatibleEncoding() throws {
        let store = BrowserStore()
        let space = store.addSpace(name: "Studio", theme: SpaceTheme(custom: [0xAF52DE, 0xFF9F0A]))
        let json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(store.space(space.id))) as? [String: Any])
        #expect(json["tint"] as? Int == SpaceTint.violet.rawValue)
        #expect(json["theme"] != nil)
    }
}

@MainActor
@Suite("Per-Space Ask defaults")
struct SpaceAskOverrideTests {
    @Test("A Space override routes reads and writes; other Spaces and the saved default keep the global value")
    func overrideRoutesReadsAndWrites() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-ask-\(UUID().uuidString).sqlite").path
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }
        let store = BrowserStore.sample(storage: try OhmStorage(path: path))
        let (personal, work, privateID) = (store.spaces[0].id, store.spaces[1].id, store.spaces[2].id)
        store.askModel = AskModelSelection(engine: .claudeCode)
        #expect(store.setAskOverrides(model: AskModelSelection(engine: .codex), trust: .look, for: work))
        #expect(!store.setAskOverrides(model: .auto, trust: nil, for: privateID))

        store.selectSpace(work)
        #expect(store.askModel.engine == .codex && store.trustDialMode == .look)
        store.askModel.effort = .high
        #expect(store.space(work)?.askModel?.effort == .high)
        #expect(store.defaultAskModel.effort == nil)

        store.selectSpace(personal)
        #expect(store.askModel.engine == .claudeCode && store.trustDialMode == .ask)
        store.trustDialMode = .handsFree
        #expect(store.defaultTrustDialMode == .handsFree && store.space(work)?.trustDialMode == .look)

        try store.saveState()
        let reader = BrowserStore(storage: try OhmStorage(path: path))
        #expect(try reader.loadState())
        #expect(reader.defaultAskModel.engine == .claudeCode && reader.defaultTrustDialMode == .handsFree)
        #expect(reader.space(work)?.askModel?.engine == .codex && reader.space(work)?.askModel?.effort == .high)
        #expect(store.setAskOverrides(model: nil, trust: nil, for: work))
        store.selectSpace(work)
        #expect(store.askModel.engine == .claudeCode)
    }

    @Test("trustDialMode(forSpace:) and TrustDialMode.strictest do not flip with activeSpace (H1)")
    func trustDialModePerSpaceAndStrictest() {
        let store = BrowserStore.sample()
        let personal = store.spaces[0].id
        let work = store.spaces[1].id
        store.defaultTrustDialMode = .handsFree
        #expect(store.setAskOverrides(model: nil, trust: .look, for: work))

        store.selectSpace(personal)
        #expect(store.trustDialMode == .handsFree)
        #expect(store.trustDialMode(forSpace: work) == .look)
        #expect(store.trustDialMode(forSpace: personal) == .handsFree)
        #expect(store.trustDialMode(forSpace: nil) == .handsFree)

        #expect(TrustDialMode.strictest(.look, .handsFree) == .look)
        #expect(TrustDialMode.strictest(.handsFree, .look) == .look)
        #expect(TrustDialMode.strictest(.ask, .handsFree) == .ask)
        #expect(TrustDialMode.strictest(.ask, .look) == .look)
        #expect(TrustDialMode.strictest(.handsFree, .handsFree) == .handsFree)
    }
}

@MainActor
@Suite("Customizer starting points")
struct SpaceEditableThemeTests {
    @Test("Legacy Spaces open the customizer on their matching preset, teal as a one-color custom theme")
    func editableTheme() {
        let profile = UUID()
        #expect(BrowserSpace(profileID: profile, name: "A", tint: .cobalt).editableTheme.preset == .ocean)
        #expect(BrowserSpace(profileID: profile, name: "B", tint: .graphite).editableTheme.preset == .obsidian)
        let teal = BrowserSpace(profileID: profile, name: "C", tint: .teal).editableTheme
        #expect(teal.preset == nil && teal.stops == [SpaceTint.teal.hexRGB])
        #expect(SpaceIconCatalog.symbols.count == 32 && Set(SpaceIconCatalog.symbols).count == 32)
        #expect(!SpaceIconCatalog.symbols.contains { $0.hasPrefix("lock") || $0.hasPrefix("eye") })
        #expect(SpaceIconCatalog.symbols.allSatisfy { SpaceIconCatalog.spokenLabels[$0]?.isEmpty == false })
        #expect(SpaceIconCatalog.accessibilityLabel(for: "chevron.left.forwardslash.chevron.right") == "Code")
        #expect(SpaceTheme.neighbor(of: 0xFF0000) != 0xFF0000)
    }
}

@MainActor
@Suite("Space looks and moves")
struct SpaceLookTests {
    @Test("moveSpace steps among regular Spaces, clamps at the ends, and never passes the Private Space")
    func moveSpace() {
        let store = BrowserStore.sample()
        let (personal, work, privateID) = (store.spaces[0].id, store.spaces[1].id, store.spaces[2].id)
        let third = store.addSpace(name: "Third").id
        #expect(store.spaces.map(\.id) == [personal, work, third, privateID])
        #expect(store.moveSpace(third, by: -1))
        #expect(store.spaces.map(\.id) == [personal, third, work, privateID])
        #expect(store.moveSpace(personal, by: 5))
        #expect(store.spaces.map(\.id) == [third, work, personal, privateID])
        #expect(!store.moveSpace(personal, by: 1))
        #expect(!store.moveSpace(third, by: -1))
        #expect(!store.moveSpace(privateID, by: -1))
    }

    @Test("Looks carry accent, neutrality, and stops; graphite and obsidian draw in label ink")
    func looks() {
        #expect(SpaceTint.graphite.look.isNeutralAccent)
        #expect(!SpaceTint.cobalt.look.isNeutralAccent)
        #expect(SpaceLook(theme: SpaceTheme(preset: .obsidian), tint: .graphite).isNeutralAccent)
        #expect(!SpaceLook(theme: SpaceTheme(preset: .mist), tint: .slate).isNeutralAccent)
        let space = BrowserStore().spaces[0]
        #expect(space.look.stops(isDark: false) == space.backdrop(isDark: false))
        #expect(space.accentHex == SpaceTheme.Preset.mist.accentHex)
    }
}

@MainActor
@Suite("Dark backdrop parity")
struct DarkBackdropParityTests {
    @Test("Calm dark stops match the Mac's calibrated look within 1/255 (cobalt and sage reference pixels)")
    func macParity() {
        func close(_ hex: UInt32, _ rgb: (Int, Int, Int)) -> Bool {
            let c = SpaceColor.components(hex)
            return [(c.r, rgb.0), (c.g, rgb.1), (c.b, rgb.2)].allSatisfy { abs(Int(($0.0 * 255).rounded()) - $0.1) <= 1 }
        }
        let cobalt = SpaceTint.cobalt.backdrop(isDark: true)
        #expect(close(cobalt[0], (43, 47, 54)) && close(cobalt[1], (31, 33, 37)))
        let sage = SpaceTint.sage.backdrop(isDark: true)
        #expect(close(sage[0], (43, 54, 50)) && close(sage[1], (30, 37, 35)))
    }
}
