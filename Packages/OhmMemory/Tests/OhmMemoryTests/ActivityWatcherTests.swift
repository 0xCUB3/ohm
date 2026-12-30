import Darwin
import Foundation
import Synchronization
import Testing

@testable import OhmMemory

// MARK: - Fixtures

private final class ActivitySpy: MemorySearchIndexSpy, @unchecked Sendable {
    private let log = Mutex<[String]>([])

    var events: [String] { log.withLock { $0 } }
    func reset() { log.withLock { $0.removeAll() } }
    func recordIndexOperation(_ operation: String) { log.withLock { $0.append(operation) } }
}

private func makeTempDirectory(_ prefix: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
        "\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

// MARK: - ActivityWatcherGate

@Suite("ActivityWatcher: gate laws and exclusions")
struct ActivityWatcherGateTests {
    @Test("Gate defaults to OFF and enforces every privacy and lifecycle invariant across reachable transitions")
    func gateInvariantsHoldAcrossTransitions() {
        let initial = ActivityWatcherGate()
        #expect(!initial.enabled)
        #expect(!initial.paused)
        #expect(!initial.lastCaptureAllowed)
        #expect(!initial.lastScreenTextAllowed)

        var checkGate = initial
        let initialAllowed = checkGate.evaluateCapture(
            secureInputActive: false, excluded: false, screenRecordingGranted: true, accessibilityGranted: true)
        #expect(!initialAllowed)
        #expect(!checkGate.lastCaptureAllowed)

        func verifyLaws(_ gate: ActivityWatcherGate) -> Bool {
            let disabledBlocks = gate.enabled || !gate.lastCaptureAllowed
            let pausedBlocks = !gate.paused || !gate.lastCaptureAllowed
            let screenBlocks = !(gate.screenLocked || gate.screenAsleep) || !gate.lastCaptureAllowed
            let spaceBlocks = !(gate.isPrivateSpace || gate.isLockedSpace) || !gate.lastCaptureAllowed
            let secureBlocks = !gate.secureInputActive || !gate.lastCaptureAllowed
            let excludedBlocks = !gate.lastExcluded || !gate.lastCaptureAllowed
            let screenTextRequiresAll =
                !gate.lastScreenTextAllowed
                || (gate.lastCaptureAllowed && gate.screenTextEnabled && gate.screenRecordingGranted)
            let accessibilityTextRequiresAll =
                !gate.lastAccessibilityTextAllowed
                || (gate.lastCaptureAllowed && gate.screenTextEnabled && gate.accessibilityGranted)
            return disabledBlocks && pausedBlocks && screenBlocks && spaceBlocks && secureBlocks && excludedBlocks
                && screenTextRequiresAll && accessibilityTextRequiresAll
        }

        // Sweep all meaningful configuration, environment, capture, and query combinations.
        var transitions = 0
        for enabled in [false, true] {
            for paused in [false, true] {
                for screenText in [false, true] {
                    for locked in [false, true] {
                        for asleep in [false, true] {
                            for isPrivate in [false, true] {
                                for isLocked in [false, true] {
                                    var gate = ActivityWatcherGate()
                                    gate.configure(enabled: enabled, paused: paused, screenTextEnabled: screenText)
                                    #expect(verifyLaws(gate))
                                    gate.updateEnvironment(
                                        screenLocked: locked, screenAsleep: asleep,
                                        isPrivateSpace: isPrivate, isLockedSpace: isLocked)
                                    #expect(verifyLaws(gate))
                                    for secure in [false, true] {
                                        for excluded in [false, true] {
                                            for (granted, trusted) in [
                                                (false, false), (false, true), (true, false), (true, true),
                                            ] {
                                                let allowed = gate.evaluateCapture(
                                                    secureInputActive: secure, excluded: excluded,
                                                    screenRecordingGranted: granted, accessibilityGranted: trusted)
                                                let expected =
                                                    enabled && !paused && !locked && !asleep && !isPrivate
                                                    && !isLocked && !secure && !excluded
                                                #expect(allowed == expected)
                                                #expect(
                                                    gate.lastScreenTextAllowed == (expected && screenText && granted))
                                                #expect(
                                                    gate.lastAccessibilityTextAllowed
                                                        == (expected && screenText && trusted))
                                                // Every refusal has a reason to show, and only a refusal does.
                                                let reason = gate.skipReason(excludedBy: excluded ? .app : nil)
                                                #expect((reason == nil) == allowed)
                                                #expect(verifyLaws(gate))
                                                transitions += 1
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        #expect(transitions == 2_048)
    }

    @Test("Private browser windows and all of Tor Browser are always protected")
    func privateBrowserWindows() {
        #expect(ActivityWatcherExclusion.builtInProtectedLabels.contains("Private and incognito windows"))
        #expect(ActivityWatcherExclusion.isExcluded(bundleID: "org.torproject.torbrowser", appName: nil))
        #expect(ActivityWatcherExclusion.isExcluded(bundleID: nil, appName: " Tor Browser "))
        for (bundle, title) in [
            ("com.google.Chrome", "Example - Google Chrome (Incognito)"),
            ("com.google.Chrome.beta", "Example (INCOGNITO) "),
            ("com.google.Chrome", "Smile :( - Google Chrome (Incognito)"),
            ("com.google.Chrome", "Draft [1 - Google Chrome (Incognito)"),
            ("com.brave.Browser", "Example - Brave (Private)"),
            ("com.brave.Browser", "Example - Brave (Private Window with Tor)"),
            ("com.brave.Browser.nightly", "Example — Private"),
            ("com.microsoft.edgemac", "Example - Microsoft Edge (InPrivate)"),
            ("com.microsoft.edgemac", "Example [InPrivate] - Microsoft Edge"),
            ("com.microsoft.edgemac.dev", "Example - InPrivate"),
            ("com.microsoft.edgemac", "Example - InPrivate - Microsoft Edge"),
            ("com.microsoft.edgemac", "Example - [InPrivate]\u{200B} - Microsoft Edge"),
            ("com.microsoft.edgemac", "Example - In\u{200C}Private\u{200D} - Microsoft Edge\u{FEFF}"),
            ("com.apple.Safari", "Start Page, Private Browsing"),
            ("com.apple.Safari", "Private Browsing — Example"),
            ("com.apple.SafariTechnologyPreview", "Start Page — Private Browsing"),
            ("org.mozilla.firefox", "Example — Mozilla Firefox Private Browsing"),
            ("org.mozilla.firefox", "Private Browsing"),
            ("company.thebrowser.Browser", "Example — Incognito"),
            ("company.thebrowser.dia", "Example (Private)"),
            ("app.zen-browser.zen", "Example (Private Browsing)"),
            ("app.zen-browser.zen", "Example — Zen Browser Private Browsing"),
            ("org.mozilla.nightly", "Example — Firefox Nightly Private Browsing"),
            ("io.gitlab.librewolf-community", "Example — LibreWolf Private Browsing"),
            ("com.duckduckgo.macos.browser", "Example — Fire Window"),
            ("com.apple.Safari", "Startseite, Privates Surfen"),
            ("com.apple.Safari", "Example, „Privates Surfen“"),
            ("com.apple.Safari", "Example，「私密瀏覽」"),
            ("com.apple.Safari", "Example, Privémodus"),
            ("com.apple.Safari", "Example, 개인정보 보호 브라우징"),
            ("com.apple.Safari", "Example، التصفح الخاص"),
            ("com.apple.Safari", "ท่องเว็บแบบส่วนตัวเรื่องExample"),
            ("com.google.Chrome", "Example - Google Chrome (Inkognito)"),
            ("org.mozilla.firefox", "Exemple — Navigation privée"),
            ("org.mozilla.firefox", "Beispiel — Mozilla Firefox Privater Modus"),
            ("com.google.Chrome", "Ejemplo (Incógnito)"),
            ("com.google.Chrome", "Esempio (In incognito)"),
            ("com.google.Chrome", "Exemplo (Anônima)"),
            ("com.apple.Safari", "Voorbeeld — Privénavigatie"),
            ("org.mozilla.firefox", "Przykład — Prywatne przeglądanie"),
            ("com.apple.Safari", "スタートページ、プライベートブラウズ"),
            ("com.google.Chrome", "示例 - Google Chrome（无痕）"),
            ("com.google.Chrome", "예시 (시크릿)"),
            ("org.chromium.Chromium", "Example - Incognito"),
            ("com.kagi.kagimacOS", "Private Window"),
        ] {
            #expect(
                ActivityWatcherExclusion.match(bundleID: bundle, appName: nil, windowTitle: title) == .privateWindow)
        }
        #expect(
            ActivityWatcherExclusion.isExcluded(
                bundleID: "example.registered-browser", appName: nil, windowTitle: "Example (Private)",
                isWebBrowser: true))
    }

    @Test("Ordinary windows can discuss private browsing without being excluded")
    func ordinaryWindows() {
        for (bundle, title) in [
            ("com.google.Chrome", "How Incognito Mode Works - Example"),
            ("com.google.Chrome", "Incognito Mode Explained - Wikipedia"),
            ("com.google.Chrome", "Private browsing - Wikipedia - Google Chrome"),
            ("com.google.Chrome", "Incognito - Wikipedia"),
            ("com.google.Chrome", "[Private] Q3 plan - Google Docs - Google Chrome"),
            ("com.microsoft.edgemac", "How to use InPrivate - Microsoft Edge"),
            ("com.google.Chrome.app.notes", "Notes (Private)"),
            ("com.google.ChromeHelper", "Example (Incognito)"),
            ("com.apple.SafariServices", "Private Browsing"),
            ("com.apple.Safari", "Private Browsing tips"),
            ("com.duckduckgo.macos.browser", "Example"),
            ("com.apple.Terminal", "Private notes"),
            ("com.apple.Notes", "Notes (Private)"),
            ("com.apple.Notes", "Private Browsing"),
        ] {
            #expect(!ActivityWatcherExclusion.isExcluded(bundleID: bundle, appName: nil, windowTitle: title))
        }
    }

    @Test("Built-in password managers and user exclusions are always blocked")
    func passwordManagersAndUserExclusions() {
        let protectedApps: [(String, String)] = [
            ("com.1password.1password", "1Password"),
            ("com.bitwarden.desktop", "Bitwarden"),
            ("com.apple.Passwords", "Passwords"),
            ("com.apple.keychainaccess", "Keychain Access"),
            ("org.keepassxc.keepassxc", "KeePassXC"),
            ("com.dashlane.Dashlane", "Dashlane"),
            ("com.lastpass.LastPass", "LastPass"),
            ("com.apple.SecurityAgent", "SecurityAgent"),
        ]
        for (bundleID, appName) in protectedApps {
            #expect(ActivityWatcherExclusion.isExcluded(bundleID: bundleID, appName: appName))
            #expect(ActivityWatcherExclusion.isExcluded(bundleID: nil, appName: appName))
        }
        #expect(
            ActivityWatcherExclusion.isExcluded(
                bundleID: "app.ohm.browser", appName: "Ohm", url: "https://vault.bitwarden.com/#/vault"))
        #expect(
            ActivityWatcherExclusion.isExcluded(
                bundleID: "app.ohm.browser", appName: "Ohm", url: "https://my.1password.com/signin"))

        // Ordinary apps pass unless user-excluded.
        #expect(!ActivityWatcherExclusion.isExcluded(bundleID: "com.apple.dt.Xcode", appName: "Xcode"))
        #expect(
            ActivityWatcherExclusion.isExcluded(
                bundleID: "com.tinyspeck.slackmacgap", appName: "Slack",
                userExcludedBundleIDs: ["Slack"]))
        #expect(
            ActivityWatcherExclusion.isExcluded(
                bundleID: "app.ohm.browser", appName: "Ohm", url: "https://mail.bank.example/inbox",
                userExcludedDomains: ["bank.example"]))
    }
}

// MARK: - ActivityWatcherPreferences

@Suite("ActivityWatcher: preferences and pauses")
struct ActivityWatcherPreferencesTests {
    @Test("A pause outlasts a relaunch and ends on time, and settings from before pauses were kept still load")
    func pausePersistence() throws {
        let suite = "ohm-activity-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "ohm.activityWatcher.enabled")
        defaults.set(["Slack"], forKey: "ohm.activityWatcher.excludedApps")

        var preferences = ActivityWatcherPreferences.load(from: defaults)
        #expect(preferences.isEnabled && preferences.excludedApps == ["Slack"])
        #expect(preferences.pauseEnd() == nil)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        preferences.pausedUntil = ActivityPause.thirtyMinutes.end(from: now)
        preferences.save(to: defaults, notify: false)
        let relaunched = ActivityWatcherPreferences.load(from: defaults)
        #expect(relaunched.pauseEnd(at: now.addingTimeInterval(29 * 60)) == now.addingTimeInterval(30 * 60))
        #expect(relaunched.pauseEnd(at: now.addingTimeInterval(30 * 60)) == nil)
    }

    @Test("Until Tomorrow ends at the next 6 in the morning, across midnight and a clock change")
    func untilTomorrow() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        func date(_ month: Int, _ day: Int, _ hour: Int) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: 2027, month: month, day: day, hour: hour)))
        }
        let pause = ActivityPause.untilTomorrow
        #expect(try pause.end(from: date(1, 5, 15), calendar: calendar) == date(1, 6, 6))
        #expect(try pause.end(from: date(1, 6, 1), calendar: calendar) == date(1, 6, 6))
        #expect(try pause.end(from: date(3, 13, 22), calendar: calendar) == date(3, 14, 6))
    }
}

// MARK: - Upgraded MemoryRouter & Search Ranking

@Suite("Memory v2: upgraded ranking, identifier search, and compact envelope")
struct MemoryRouterUpgradeTests {
    @Test("Composite ranking combines recency decay and hit-count boost while keeping specificity and pin order")
    func compositeRankingAndHitBoost() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let stamp = MemoryFileStamp(device: 1, inode: 1, size: 1, modifiedNanoseconds: 1, changedNanoseconds: 1)

        func candidate(
            id: String,
            reason: MemoryDeliveryReceipt.MatchReason = .spaceRule,
            pin: Bool = false,
            lexicalRank: Double = 0,
            ageDays: Double,
            hitCount: Int
        ) -> MemoryRouteCandidate {
            MemoryRouteCandidate(
                id: id, owner: .space("a"), file: "\(id).md", title: id, scopeLabel: "This Space",
                kind: "rule", excerpt: id, tokenCost: 4, pin: pin,
                updatedAt: now.timeIntervalSince1970 - ageDays * 86_400,
                hitCount: hitCount, stamp: stamp, reason: reason, lexicalRank: lexicalRank
            )
        }

        let ranked = MemoryRouter.rank(
            [
                candidate(id: "stale-unused", ageDays: 180, hitCount: 0),
                candidate(id: "fresh-unused", ageDays: 1, hitCount: 0),
                candidate(id: "recent-popular", ageDays: 3, hitCount: 20),
                candidate(id: "pinned-old", pin: true, ageDays: 90, hitCount: 0),
                candidate(id: "exact-origin", reason: .exactOrigin, ageDays: 120, hitCount: 0),
            ],
            now: now
        )

        #expect(
            ranked.map(\.id) == [
                "exact-origin",
                "pinned-old",
                "recent-popular",
                "fresh-unused",
                "stale-unused",
            ])
    }

    @Test("CamelCase, kebab-case, and prefix queries match notes cleanly with tighter token envelope")
    func identifierMatchingAndTokenEfficiency() async throws {
        let dir = try makeTempDirectory("ohm-memory-rank")
        defer { try? FileManager.default.removeItem(at: dir) }

        let index = MemorySearchIndex(databaseURL: dir.appendingPathComponent(".index/memory.sqlite"))
        let vault = MemoryVault(rootDirectory: dir, searchIndex: index)
        let router = MemoryRouter(vault: vault)
        let ctx = MemoryAccessContext(spaceID: "space-a", isPrivateSpace: false)

        _ = try await vault.rememberNote(
            "# Memory router notes\nUse kebab-case identifiers and prefix queries for CodeMirror blocks.",
            kind: .note, scope: .space(id: "space-a"), context: ctx, id: "router-guide")

        // CamelCase query `MemoryRouter` finds `"Memory router"`.
        let camelHits = try await vault.recall(query: "MemoryRouter", context: ctx)
        #expect(camelHits.map(\.id) == ["memory:router-guide"])

        // Partial kebab-case prefix query finds `kebab-case`.
        let kebabHits = try await vault.recall(query: "kebab-cas", context: ctx)
        #expect(kebabHits.map(\.id) == ["memory:router-guide"])

        // Partial multi-word prefix query delivers inside compact `<ohm-memory>` envelope.
        let bundle = try await router.assembleContext(for: ctx, query: "codemir pref")
        #expect(bundle.receipts.map(\.blockID) == ["router-guide"])
        #expect(MemoryRouter.fixedCost <= 22)
    }

    @Test("External notes folders are recalled read-only, secret-scrubbed, symlink-safe, and skipped in Private Space")
    func externalNotesFolderRecall() async throws {
        let vaultDir = try makeTempDirectory("ohm-ext-vault")
        let notesDir = try makeTempDirectory("ohm-ext-notes")
        let outsideDir = try makeTempDirectory("ohm-ext-outside")
        defer {
            for url in [vaultDir, notesDir, outsideDir] { try? FileManager.default.removeItem(at: url) }
        }
        let secret = "ghp_abcdefghijklmnopqrstuvwxyz0123456789"
        let noteURL = notesDir.appendingPathComponent("architecture.md")
        try "# Project Architecture\nUse obsidian notes token \(secret) for recall."
            .write(to: noteURL, atomically: true, encoding: .utf8)
        let outsideFile = outsideDir.appendingPathComponent("secret.md")
        try "obsidian leak".write(to: outsideFile, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: notesDir.appendingPathComponent("linked.md"), withDestinationURL: outsideFile)

        let index = MemorySearchIndex(databaseURL: vaultDir.appendingPathComponent(".index/memory.sqlite"))
        let vault = MemoryVault(
            rootDirectory: vaultDir, searchIndex: index, externalFoldersProvider: { [notesDir.path] })
        let router = MemoryRouter(vault: vault)
        let ordinary = MemoryAccessContext(spaceID: "space-a", isPrivateSpace: false)
        let privateCtx = MemoryAccessContext(spaceID: "space-a", isPrivateSpace: true)

        let bundle = try await router.assembleContext(for: ordinary, query: "obsidian")
        #expect(bundle.receipts.count == 1)
        #expect(bundle.receipts[0].scopeLabel.hasPrefix("Notes · "))
        #expect(!bundle.renderedPrompt.contains(secret))
        #expect(bundle.renderedPrompt.contains("[REDACTED:github_token]"))
        #expect(!bundle.renderedPrompt.contains("obsidian leak"))
        #expect(try await router.assembleContext(for: privateCtx, query: "obsidian").isEmpty)

        // Recall, listings and whole reads see the same scrubbed note, and a Private Space none of it.
        let hit = try #require(try await vault.recall(query: "obsidian", context: ordinary).first)
        let listed = await vault.externalNoteSummaries(context: ordinary)
        #expect(listed.map { "memory:\($0.id)" } == [hit.id])
        let id = try #require(listed.first?.id)
        #expect(await vault.readExternalNote(id: id, context: ordinary)?.body.contains("REDACTED") == true)
        #expect(try await vault.recall(query: "obsidian", context: privateCtx).isEmpty)
        #expect(await vault.externalNoteSummaries(context: privateCtx).isEmpty)
        #expect(await vault.readExternalNote(id: id, context: privateCtx) == nil)
        #expect(try String(contentsOf: noteURL, encoding: .utf8).contains(secret))
    }
}
