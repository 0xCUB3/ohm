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
            let privateQueryBlocks = !gate.queryIsPrivateSpace || (!gate.lastQueryAllowed && !gate.storeOpened)
            return disabledBlocks && pausedBlocks && screenBlocks && spaceBlocks && secureBlocks && excludedBlocks
                && screenTextRequiresAll && accessibilityTextRequiresAll && privateQueryBlocks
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
                                    let privateAllowed = gate.evaluateQuery(isPrivateSpace: true)
                                    #expect(!privateAllowed)
                                    #expect(!gate.storeOpened && !gate.lastQueryAllowed)
                                    #expect(verifyLaws(gate))
                                    let ordinaryAllowed = gate.evaluateQuery(isPrivateSpace: false)
                                    #expect(ordinaryAllowed)
                                    #expect(gate.storeOpened && gate.lastQueryAllowed)
                                    #expect(verifyLaws(gate))
                                    gate.closeStore()
                                    #expect(!gate.storeOpened)
                                    #expect(verifyLaws(gate))
                                }
                            }
                        }
                    }
                }
            }
        }
        #expect(transitions == 2_048)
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

// MARK: - ActivityMemoryStore

@Suite("ActivityWatcher: SQLite FTS5 store, scrubbing, dedup, retention, and isolation")
struct ActivityMemoryStoreTests {
    @Test("Records scrub secrets before disk, enforce 0600 permissions, and skip password managers")
    func scrubbingPermissionsAndBuiltInProtection() async throws {
        let dir = try makeTempDirectory("ohm-activity-scrub")
        defer { try? FileManager.default.removeItem(at: dir) }

        let spy = ActivitySpy()
        let dbURL = dir.appendingPathComponent("activity.sqlite")
        let store = ActivityMemoryStore(databaseURL: dbURL, spy: spy)

        // Password managers are refused before opening SQLite.
        let skipped = try await store.record(
            ActivityObservation(
                bundleID: "com.1password.1password", appName: "1Password",
                windowTitle: "Personal Vault", summaryText: "Master key"))
        #expect(skipped == nil)
        #expect(spy.events.isEmpty)
        #expect(await !store.isOpen)

        let secretToken = "ghp_abcdefghijklmnopqrstuvwxyz0123456789"
        let recorded = try #require(
            try await store.record(
                ActivityObservation(
                    bundleID: "com.apple.Terminal",
                    appName: "Terminal",
                    windowTitle: "deploy token \(secretToken)",
                    url: "https://user:supersecret@api.example.com/v1?token=my_secret_query_val&ok=1",
                    summaryText: "Authorization: Bearer super_secret_bearer_token_987654\nBuilding OhmMemory"
                )))

        #expect(!recorded.windowTitle.contains(secretToken))
        #expect(recorded.windowTitle.contains("[REDACTED:github_token]"))
        #expect(recorded.url?.contains("supersecret") == false)
        #expect(recorded.url?.contains("my_secret_query_val") == false)
        #expect(!recorded.summaryText.contains("super_secret_bearer_token_987654"))
        #expect(recorded.summaryText.contains("Building OhmMemory"))

        // Verify 0600 file permissions on activity.sqlite.
        var st = stat()
        #expect(lstat(dbURL.path, &st) == 0)
        #expect((st.st_mode & 0o777) == 0o600)

        // Verify raw secret bytes never touched disk.
        await store.relieveMemoryPressure()
        let rawDB = try Data(contentsOf: dbURL)
        #expect(!String(decoding: rawDB, as: UTF8.self).contains(secretToken))
        #expect(!String(decoding: rawDB, as: UTF8.self).contains("super_secret_bearer_token_987654"))
    }

    @Test(
        "Consecutive identical observations extend lastSeenAt; FTS5 matches prefixes and camelCase; Private Space reads nothing"
    )
    func dedupSearchAndPrivateSpaceIsolation() async throws {
        let dir = try makeTempDirectory("ohm-activity-search")
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let spy = ActivitySpy()
        let store = ActivityMemoryStore(
            databaseURL: dir.appendingPathComponent("activity.sqlite"), spy: spy, nowProvider: { now })
        let ordinary = MemoryAccessContext(spaceID: "space-a", isPrivateSpace: false)
        let privateCtx = MemoryAccessContext(spaceID: "space-a", isPrivateSpace: true)

        let first = try #require(
            try await store.record(
                ActivityObservation(
                    timestamp: now.addingTimeInterval(-120),
                    bundleID: "com.apple.dt.Xcode",
                    appName: "Xcode",
                    windowTitle: "MemoryRouter.swift — ohm-browser",
                    summaryText: "Upgrading memory router ranking and CodeMirror prefix search"
                )))
        let merged = try #require(
            try await store.record(
                ActivityObservation(
                    timestamp: now.addingTimeInterval(-60),
                    bundleID: "com.apple.dt.Xcode",
                    appName: "Xcode",
                    windowTitle: "MemoryRouter.swift — ohm-browser",
                    summaryText: "Upgrading memory router ranking and CodeMirror prefix search"
                )))
        #expect(merged.id == first.id)
        #expect(merged.seenCount == 2)
        #expect(merged.timestamp == first.timestamp)
        #expect(merged.lastSeenAt == now.addingTimeInterval(-60))

        _ = try await store.record(
            ActivityObservation(
                timestamp: now.addingTimeInterval(-30),
                bundleID: "app.ohm.browser",
                appName: "Ohm",
                windowTitle: "Pull Request #42",
                url: "https://github.com/ohm/browser/pull/42",
                summaryText: "Reviewing activity-watcher privacy gate"
            ))

        let stats = try await store.stats()
        #expect(stats.rowCount == 2)

        // Prefix, camelCase, kebab-case, and hostile FTS queries.
        #expect(try await store.search(query: "codemir", context: ordinary).map(\.id) == [first.id])
        #expect(try await store.search(query: "MemoryRouter", context: ordinary).map(\.id) == [first.id])
        #expect(try await store.search(query: "activity-watch", context: ordinary).count == 1)
        #expect(try await store.search(query: "\"unclosed OR NEAR(", context: ordinary).isEmpty)
        #expect(try await store.recent(limit: 10, app: "Xcode", context: ordinary).map(\.id) == [first.id])

        // Relieve memory pressure closes every SQLite file descriptor.
        await store.relieveMemoryPressure()
        #expect(await !store.isOpen)
        #expect(openDescriptors(under: dir) == 0)

        // Private Space queries return empty with ZERO SQLite opens.
        spy.reset()
        #expect(try await store.overview(context: privateCtx) == .empty)
        #expect(try await store.recent(limit: 10, before: now, context: privateCtx).isEmpty)
        #expect(try await store.search(query: "MemoryRouter", context: privateCtx).isEmpty)
        #expect(spy.events.isEmpty)
        #expect(await !store.isOpen)
    }

    @Test("Overview counts all matching rows and pages by last sighting, including merged observations")
    func overviewAndPagination() async throws {
        let dir = try makeTempDirectory("ohm-activity-overview")
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date(timeIntervalSince1970: 1_800_000_000.125)
        let store = ActivityMemoryStore(
            databaseURL: dir.appendingPathComponent("activity.sqlite"), nowProvider: { now })
        let context = MemoryAccessContext(spaceID: "space-a", isPrivateSpace: false)
        for index in 0...9 {
            let app = index.isMultiple(of: 3) ? "Editor" : "Chat"
            try await store.record(
                ActivityObservation(
                    timestamp: now.addingTimeInterval(Double(index) / 16), bundleID: "example.\(app)",
                    appName: app, windowTitle: "Window \(index)",
                    summaryText: index.isMultiple(of: 2) ? "" : String(repeating: "x", count: 500)))
        }
        let last = now.addingTimeInterval(1)
        try await store.record(
            ActivityObservation(
                timestamp: last, bundleID: "example.Editor", appName: "Editor", windowTitle: "Window 9",
                summaryText: String(repeating: "x", count: 500)))

        let overview = try await store.overview(context: context)
        #expect(overview.total == 10)
        #expect(overview.emptyTextCount == 5)
        #expect(overview.oldest == now && overview.newest == last)
        #expect(overview.appCount == 2)
        #expect(
            overview.apps == [
                .init(appName: "Chat", count: 6, emptyTextCount: 3),
                .init(appName: "Editor", count: 4, emptyTextCount: 2),
            ])
        #expect(overview.recent.first?.summaryText.count == 200)
        #expect(overview.recent.first?.lastSeenAt == last)

        let since = now.addingTimeInterval(3.0 / 16)
        let first = try await store.recent(limit: 1, since: since, app: "Editor", context: context)
        let cursor = try #require(first.last?.lastSeenAt)
        let next = try await store.recent(since: since, before: cursor, app: "Editor", context: context)
        #expect(next.map(\.windowTitle) == ["Window 6", "Window 3"])
        let filtered = try await store.overview(since: since, before: cursor, app: "example.editor", context: context)
        #expect(filtered.total == 2)
        #expect(filtered.apps == [.init(appName: "Editor", count: 2, emptyTextCount: 1)])
        #expect(filtered.recent.map(\.lastSeenAt) == next.map(\.lastSeenAt))
        #expect(try await store.overview(before: now, context: context) == .empty)
    }

    @Test("Retention pruning and maxRows cap keep the activity database strictly bounded")
    func retentionAndRowCapPruning() async throws {
        let dir = try makeTempDirectory("ohm-activity-prune")
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let store = ActivityMemoryStore(
            databaseURL: dir.appendingPathComponent("activity.sqlite"),
            retentionDays: 7,
            maxRows: 3,
            nowProvider: { now }
        )
        let ctx = MemoryAccessContext(spaceID: "space-a", isPrivateSpace: false)

        // An expired observation (10 days old) is pruned immediately.
        _ = try await store.record(
            ActivityObservation(
                timestamp: now.addingTimeInterval(-10 * 86_400),
                bundleID: "com.example.old", appName: "OldApp", windowTitle: "Expired"))
        #expect(try await store.stats().rowCount == 0)

        // Recording 5 distinct recent observations keeps only the newest 3 (maxRows == 3).
        for index in 1...5 {
            _ = try await store.record(
                ActivityObservation(
                    timestamp: now.addingTimeInterval(-Double(6 - index) * 60),
                    bundleID: "com.example.app\(index)",
                    appName: "App\(index)",
                    windowTitle: "Window \(index)",
                    summaryText: "Unique token item\(index)"
                ))
        }
        let recent = try await store.recent(limit: 10, context: ctx)
        #expect(recent.map(\.appName) == ["App5", "App4", "App3"])
        // The timeline pages back from the oldest row it has.
        let earlier = try await store.recent(limit: 10, before: recent[1].lastSeenAt, context: ctx)
        #expect(earlier.map(\.appName) == ["App3"])
        // FTS5 trigger also purged pruned rows.
        #expect(try await store.search(query: "item1", context: ctx).isEmpty)
        #expect(try await store.search(query: "item5", context: ctx).count == 1)

        // Deleting one row takes its search entry with it and leaves the rest.
        let newest = try #require(recent.first)
        #expect(try await store.delete(id: newest.id))
        #expect(try await !store.delete(id: newest.id))
        #expect(try await store.search(query: "item5", context: ctx).isEmpty)
        #expect(try await store.stats().rowCount == 2)
        _ = try await store.record(
            ActivityObservation(
                timestamp: newest.timestamp, bundleID: newest.bundleID, appName: newest.appName,
                windowTitle: newest.windowTitle, summaryText: newest.summaryText))

        // Clear olderThan removes selectively, clear(since:) purges a recent window, clear() empties completely.
        let removedOld = try await store.clear(olderThan: now.addingTimeInterval(-150))
        #expect(removedOld == 1)
        let removedRecent = try await store.clear(since: now.addingTimeInterval(-90))
        #expect(removedRecent == 1)
        let removedAll = try await store.clear()
        #expect(removedAll == 1)
        #expect(try await store.stats().rowCount == 0)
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
