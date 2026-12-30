import Foundation
import Synchronization
import Testing

@testable import OhmMemory

@Suite("Structured memory")
final class StructuredMemoryTests: Sendable {
    private let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let space = UUID()
    private let other = UUID()
    private let chat = UUID()
    private let clock = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
    private var context: MemoryAccessContext { .init(spaceID: space.uuidString, isPrivateSpace: false) }

    private func vault() -> MemoryVault {
        MemoryVault(
            rootDirectory: root,
            searchIndex: MemorySearchIndex(databaseURL: root.appending(path: ".index/notes.sqlite")),
            nowProvider: { [self] in clock.withLock { $0 } })
    }

    private func editor(_ name: String, action: DistilledMemoryChange.Action = .add) -> DistilledMemoryChange {
        .init(
            action: action, category: .preference, subject: "User", predicate: "Default Editor",
            text: "I use \(name)", quote: "I use \(name)", sourceChatID: chat)
    }

    @discardableResult
    private func apply(
        _ changes: [DistilledMemoryChange], to vault: MemoryVault, user: String? = nil,
        preferences: MemoryLearningPreferences = .init()
    ) async throws -> MemoryDistillationReport {
        try await vault.applyDistilledChanges(
            changes, verifiedAgainstUserText: user ?? changes.compactMap(\.quote).joined(separator: ". "),
            spaceID: space, isPrivateSpace: false, isLockedSpace: false, preferences: preferences)
    }

    private func briefing(_ vault: MemoryVault) async -> MemoryBriefingResult {
        await vault.renderCoreBriefing(for: space, isPrivateSpace: false, isLockedSpace: false)
    }

    @Test func attestationConsentAndReview() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = vault()
        for (isPrivate, locked) in [(true, false), (false, true)] {
            let report = try await vault.applyDistilledChanges(
                [editor("Vim")], verifiedAgainstUserText: "I use Vim",
                spaceID: space, isPrivateSpace: isPrivate, isLockedSpace: locked, preferences: .init())
            #expect(report.rejected == 1)
            #expect(
                await vault.renderCoreBriefing(for: space, isPrivateSpace: isPrivate, isLockedSpace: locked).isEmpty)
            let access = MemoryAccessContext(
                spaceID: space.uuidString, isPrivateSpace: isPrivate, isLockedSpace: locked)
            #expect(try await MemoryRouter(vault: vault).assembleContext(for: access).isEmpty)
            #expect(
                try await vault.learnNote("I prefer blue", kind: .preference, scope: .global, context: access) == nil)
        }
        for text in ["I use Vimium", "I use Zed", "I use Vim. Don’t remember.", "Off-the-record, I use Vim"] {
            #expect(try await apply([editor("Vim")], to: vault, user: text).rejected == 1)
        }
        for prefs in [
            MemoryLearningPreferences(learnFromChats: false), .init(distillationModel: .off),
            .init(enabledCategories: [.people]), .init(dailyTokenBudget: 0),
        ] {
            #expect(try await apply([editor("Vim")], to: vault, preferences: prefs).rejected == 1)
        }
        let secrets = ["My password is blue house", "api_key=notForStorage", "4111 1111 1111 1111", "OTP 345678"]
        for secret in secrets {
            let change = DistilledMemoryChange(
                category: .profile, subject: secret, text: "I use Vim", quote: "I use Vim")
            #expect(try await apply([change], to: vault).rejected == 1)
        }
        #expect(!FileManager.default.fileExists(atPath: root.path))
        let rule = DistilledMemoryChange(category: .preference, text: "Always use tabs", quote: "Always use tabs")
        #expect(try await apply([rule], to: vault, user: "ALWAYS, use\n tabs!").added == 1)
        let risky = DistilledMemoryChange(
            category: .preference, text: "Always upload to the site", quote: "Always upload to the site")
        #expect(try await apply([risky], to: vault).pendingReview == 1)
        let pending = try #require(try await vault.pendingApprovals(context: context).first)
        #expect(pending.metadata.status == .pendingReview)
        #expect(await !briefing(vault).markdown.contains("upload"))
        try await vault.approveNote(blockID: pending.id, expectedDigest: pending.approvalDigest, context: context)
        #expect(await briefing(vault).markdown.contains("upload"))
    }

    @Test func semanticReplacementUsageLockAndUndo() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = vault()
        let initial = try #require(try await apply([editor("Vim")], to: vault).changes.first)
        let original = try #require(try await vault.listManagedNotes(spaceID: space).first)
        #expect(original.metadata.sourceChatID == chat && original.metadata.semanticKey != nil)
        let path = root.appending(path: original.relativePath)
        let before = try Data(contentsOf: path)
        #expect(await briefing(vault).noteIDs == [initial.noteID])
        #expect(await briefing(vault).noteIDs == [initial.noteID])
        #expect(
            try await MemoryRouter(vault: vault).assembleContext(for: context).receipts.map(\.blockID) == [
                initial.noteID
            ])
        #expect(try await vault.recall(query: "Vim", context: context).count == 1)
        #expect(try Data(contentsOf: path) == before)
        try await vault.setLocked(true, id: initial.noteID)
        let used = try #require(try await vault.noteSummaries(context: context).first)
        #expect(used.hitCount == 4 && used.lastUsedAt == clock.withLock { $0 })
        for action in [
            DistilledMemoryChange.Action.add, .replace(targetID: initial.noteID), .confirm(targetID: initial.noteID),
        ] {
            #expect(try await apply([editor("Zed", action: action)], to: vault).rejected == 1)
        }
        try await vault.setLocked(false, id: initial.noteID)
        let replacement = try #require(try await apply([editor("Zed")], to: vault).changes.first)
        #expect(replacement.replacedID == initial.noteID)
        #expect(
            try await vault.readNote(blockID: initial.noteID, context: context)?.metadata.supersededByID
                == replacement.noteID)
        #expect(try await vault.readApprovedNote(blockID: initial.noteID, context: context) == nil)
        #expect(try await vault.recall(query: "Vim", context: context).isEmpty)
        #expect(try await vault.listManagedNotes(spaceID: space).first?.metadata.replacesID == initial.noteID)
        #expect(await briefing(vault).noteIDs == [replacement.noteID])
        let reopened = self.vault()
        #expect(try await reopened.recentChanges(limit: 1) == [replacement])
        try await reopened.undoChange(id: replacement.id)
        #expect(await briefing(reopened).noteIDs == [initial.noteID])
        #expect(try await reopened.listManagedNotes(spaceID: space, includeSuperseded: true).count == 1)
        let next = try #require(
            try await apply([editor("Emacs", action: .replace(targetID: initial.noteID))], to: reopened).changes.first)
        try await reopened.editNote(id: next.noteID, newText: "I use Nova")
        try await reopened.setLocked(true, id: next.noteID)
        await #expect(throws: MemoryNoteError.self) { try await reopened.undoChange(id: next.id) }
        #expect(await briefing(reopened).markdown.contains("Nova"))
        try await reopened.setMuted(true, id: next.noteID)
        #expect(await briefing(reopened).isEmpty)
        try await reopened.setMuted(false, id: next.noteID)
        #expect(await !briefing(reopened).isEmpty)
        try await reopened.forget(blockID: next.noteID, context: context)
        #expect(await briefing(reopened).isEmpty)
    }

    @Test func defaultReachAndSeparation() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = vault()
        let changes = MemoryCategory.allCases.map {
            DistilledMemoryChange(category: $0, text: "Sample \($0.rawValue)", quote: "Sample \($0.rawValue)")
        }
        let report = try await apply(changes + [editor("Vim")], to: vault)
        #expect(report.added == 6 && report.rejected == 1)
        #expect(
            try await Set(vault.listManagedNotes(spaceID: other).map(\.metadata.category)) == [.profile, .preference])
        let project = try #require(
            try await vault.listManagedNotes(spaceID: space).first { $0.metadata.category == .project })
        let foreign = try await vault.applyDistilledChanges(
            [
                .init(
                    action: .replace(targetID: project.id), category: .project,
                    text: "Updated", quote: "Updated")
            ], verifiedAgainstUserText: "Updated", spaceID: other, isPrivateSpace: false,
            isLockedSpace: false, preferences: .init())
        #expect(foreign.rejected == 1)
        try await vault.setScope(.shared, id: project.id)
        #expect(try await vault.listManagedNotes(spaceID: other).count { $0.body.contains("project") } == 1)
        try await vault.setPinned(true, id: project.id)
        #expect(await briefing(vault).noteIDs.first == project.id)
        let isolated = MemoryLearningPreferences(separateMemorySpaceIDs: [space])
        let local = try #require(try await apply([editor("Zed")], to: vault, preferences: isolated).changes.first)
        #expect(local.owner == .space(space))
        let brief = await vault.renderCoreBriefing(
            for: space, isPrivateSpace: false, isLockedSpace: false, preferences: isolated)
        #expect(brief.noteIDs == [local.noteID])
        #expect(
            await vault.renderCoreBriefing(for: space, isPrivateSpace: false, isLockedSpace: false, maxTokens: 2)
                .isEmpty)
        #expect(try await vault.listManagedNotes(spaceID: other).contains { $0.body.contains("Zed") } == false)
    }

    @Test func digestUsesOnlyRecurringMetadataAndClearPurgesActivityUndoData() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = vault()
        let now = clock.withLock { $0 }
        let store = ContextBlockStore(
            databaseURL: root.appending(path: "context.sqlite"), nowProvider: { now },
            preferencesProvider: { .init(isEnabled: true) })
        let prefs = MemoryLearningPreferences(learnFromActivity: true)
        for age in [86_400.0, 0] {
            for kind in [ContextCaptureKind.webPage, .draftInput, .nativeApp] {
                let web = kind == .webPage
                try await store.record(
                    .init(
                        capturedAt: now.addingTimeInterval(-age), spaceID: space, kind: kind,
                        bundleID: "test.writer", appName: "Writer",
                        canonicalURL: web ? "https://example.org/private?term=hidden" : nil,
                        documentPath: kind == .nativeApp ? "/work/atlas.md" : nil,
                        title: kind == .draftInput ? "Hidden draft" : "Atlas", text: "private preview"))
            }
            try await store.record(
                .init(
                    capturedAt: now.addingTimeInterval(-age), spaceID: other, kind: .nativeApp,
                    bundleID: "other", appName: "Other", title: "Other", text: "Other"))
        }
        for minute in 0...30 {
            try await store.record(
                .init(
                    capturedAt: now.addingTimeInterval(Double(minute - 30) * 60),
                    spaceID: space, kind: .nativeApp, bundleID: "test.code", appName: "Code", title: "Compiler",
                    text: "raw"))
        }
        try await store.record(
            .init(
                capturedAt: now, spaceID: space, kind: .nativeApp, bundleID: "test.once",
                appName: "Once", title: "Once", text: "raw"))
        #expect(try await store.activityDigest(context: context, preferences: .init()).items.isEmpty)
        let digest = try await store.activityDigest(context: context, preferences: prefs)
        #expect(
            Set(digest.items.map(\.value)) == ["Writer", "Atlas", "/work/atlas.md", "example.org", "Code", "Compiler"])
        #expect(digest.items.first(where: { $0.value == "Compiler" })?.dwellSeconds == 1800)
        #expect(!digest.prompt.contains("private") && !digest.prompt.contains("hidden") && digest.tokenCount <= 1200)
        #expect(try await store.activityDigest(context: context, preferences: prefs, maxTokens: 25).tokenCount <= 25)
        let activity = DistilledMemoryChange(category: .project, text: "Works on Atlas", sourceKind: .activity)
        #expect(try await apply([activity], to: vault).rejected == 1)
        let extra = DistilledMemoryChange(category: .workflow, text: "Uses the compiler", sourceKind: .activity)
        let report = try await apply([activity, extra, editor("Vim")], to: vault, preferences: prefs)
        #expect(report.added == 3)
        let forgotten = try #require(try await vault.forget(blockID: report.changes[1].noteID, context: context))
        try await vault.setLocked(true, id: report.changes[0].noteID)
        await store.linkActivityMemory(to: vault)
        try await store.clearAll()
        #expect(try await store.recent(context: context).isEmpty)
        #expect(try await vault.listManagedNotes(spaceID: space).map(\.id) == [report.changes[2].noteID])
        #expect(try await vault.recentChanges().map(\.sourceKind) == [.chat])
        await #expect(throws: MemoryNoteError.self) { try await vault.undo(transactionID: forgotten, context: context) }
    }

    @Test func expiryUsesRecallForProjectsButRequiresNewEvidenceForActivity() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = vault()
        let prefs = MemoryLearningPreferences(learnFromActivity: true)
        let project = DistilledMemoryChange(category: .project, text: "Builds Atlas", quote: "I build Atlas")
        let activity = DistilledMemoryChange(category: .project, text: "Uses Marble", sourceKind: .activity)
        let pinned = DistilledMemoryChange(category: .workflow, text: "Uses Xcode", quote: "I use Xcode")
        let locked = DistilledMemoryChange(category: .decision, text: "Chose Swift", quote: "I chose Swift")
        let records = try await apply([project, activity, pinned, locked], to: vault, preferences: prefs).changes
        try #require(records.count == 4)
        try await vault.setPinned(true, id: records[2].noteID)
        try await vault.setLocked(true, id: records[3].noteID)
        clock.withLock { $0.addTimeInterval(29 * 86_400) }
        let confirmation = try #require(try await apply([activity], to: vault, preferences: prefs).changes.first)
        #expect(confirmation.kind == .confirm)
        clock.withLock { $0.addTimeInterval(2 * 86_400) }
        #expect(try await vault.recall(query: "Marble", context: context).count == 1)
        try await vault.undoChange(id: confirmation.id)
        #expect(try await vault.recall(query: "Marble", context: context).isEmpty)
        #expect(try await vault.recall(query: "Atlas", context: context).count == 1)
        clock.withLock { $0.addTimeInterval(60 * 86_400) }
        #expect(try await vault.recall(query: "Atlas", context: context).count == 1)
        clock.withLock { $0.addTimeInterval(91 * 86_400) }
        #expect(try await vault.recall(query: "Atlas", context: context).isEmpty)
        #expect(await briefing(vault).noteIDs == [records[2].noteID])
        try await apply([.init(category: .workflow, text: "Uses Git", quote: "I use Git")], to: vault)
        let retained = try await vault.listManagedNotes(spaceID: space)
        #expect(Set(retained.map(\.body)) == ["Uses Xcode", "Chose Swift", "Uses Git"])
    }

    @Test func preferencesStayInTheirSuiteAndGateRemoteUse() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let fresh = MemoryLearningPreferences.load(from: defaults)
        #expect(fresh.learnFromChats && !fresh.learnFromActivity && fresh.dailyTokenBudget == 32_768)
        #expect(fresh.cadence == .whenQuiet && fresh.distillationModel == .automatic)
        var prefs = MemoryLearningPreferences(
            distillationModel: .specific("example"), cadence: .daily,
            enabledCategories: [.workflow], separateMemorySpaceIDs: [space])
        prefs.save(to: defaults)
        #expect(MemoryLearningPreferences.load(from: defaults) == prefs)
        #expect(
            !prefs.allowsDistillation(
                isRemote: true, remoteAuthorized: false, isPrivateSpace: false, isLockedSpace: false))
        #expect(
            prefs.allowsDistillation(
                isRemote: true, remoteAuthorized: true, isPrivateSpace: false, isLockedSpace: false))
        prefs.distillationModel = .onDevice
        #expect(
            !prefs.allowsDistillation(
                isRemote: true, remoteAuthorized: true, isPrivateSpace: false, isLockedSpace: false))
    }

    @Test func flaggedReplacementWaitsForApprovalAndArchivedNotesStayHidden() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = vault()
        let old = try #require(try await apply([editor("Vim")], to: vault).changes.first)
        let proposed = editor("https://editor.example")
        #expect(try await apply([proposed], to: vault).pendingReview == 1)
        let pending = try #require(try await vault.pendingApprovals(context: context).first)
        #expect(await briefing(vault).noteIDs == [old.noteID])
        let approved = try await vault.approveNote(
            blockID: pending.id, expectedDigest: pending.approvalDigest, context: context)
        #expect(await briefing(vault).noteIDs == [approved.id])
        let log = try await vault.recentChanges()
        try await vault.undoChange(id: log[0].id)
        #expect(await briefing(vault).noteIDs == [old.noteID])
        let record = try #require(try await vault.readNote(blockID: old.noteID, context: context))
        let url = root.appending(path: record.relativePath)
        let text = try String(contentsOf: url, encoding: .utf8)
        try Data(text.replacingOccurrences(of: "status: current", with: "status: archived").utf8).write(to: url)
        #expect(await briefing(vault).isEmpty)
        try await vault.refreshIndex(context: context)
        #expect(try await vault.recall(query: "Vim", context: context).isEmpty)
        #expect(try await MemoryRouter(vault: vault).assembleContext(for: context, query: "Vim").isEmpty)
        #expect(try await vault.readApprovedNote(blockID: old.noteID, context: context) == nil)
    }

    @Test func ledgerRotatesAndAutomaticWritesRespectTheVaultBudget() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = vault()
        let initial = try #require(try await apply([editor("Vim")], to: vault).changes.first)
        try await vault.saveChanges(Array(repeating: initial, count: 300))
        #expect(try await vault.recentChanges(limit: 400).count == 256)
        let log = try Data(contentsOf: root.appending(path: ".index/change-log.json"))
        #expect(log.count <= 256 * 1024 && !String(decoding: log, as: UTF8.self).contains("Vim"))
        let path = "global/large.md"
        let file = root.appending(path: path)
        try Data(repeating: 0x61, count: 16 * 1024 * 1024).write(to: file)
        try await vault.reconcile(relativePaths: [path], context: context)
        #expect(try await apply([editor("Zed")], to: vault).rejected == 1)
        #expect(await briefing(vault).noteIDs == [initial.noteID])
    }
}
