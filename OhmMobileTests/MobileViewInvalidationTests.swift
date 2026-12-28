import Foundation
import Observation
import SwiftUI
import WebKit
import XCTest

@testable import OhmMobile

/// Deterministic invalidation guards: counts observation callbacks and snapshot
/// changes directly instead of measuring elapsed time.
@MainActor
final class MobileViewInvalidationTests: XCTestCase {
    // MARK: - Tests

    func testChangingOneTabDoesNotInvalidateOtherTabs() throws {
        let tabs = (0..<5).map { index in
            TabState.Seed(
                id: UUID(fixed: 900 + index),
                title: "Tab \(index)",
                url: URL(string: "https://example.com/\(index)")!,
                placement: .current
            )
        }
        let space = SpaceState.Seed(
            id: UUID(fixed: 950),
            profileID: UUID(fixed: 951),
            name: "Personal",
            symbol: "circle",
            accent: .indigo,
            folders: [],
            tabs: tabs
        )
        let fixture = makeFixture(space: space)
        let model = fixture.model
        let spaceModel = try XCTUnwrap(fixture.browser.spaceModel(space.id))
        let tabModels = tabs.compactMap { spaceModel.shownTab($0.id) }
        XCTAssertEqual(tabModels.count, 5)

        let invalidations = InvalidationCounts(ids: tabModels.map(\.id))
        for tab in tabModels {
            let tabID = tab.id
            withObservationTracking {
                _ = tab.displayTitle
                _ = tab.url
                _ = tab.symbol
                _ = model.shellTabTitle(for: tab)
            } onChange: {
                invalidations.record(tabID)
            }
        }

        let targetID = tabs[0].id
        try fixture.browser.core.send(
            RenameTab(
                workspaceID: fixture.browser.family.workspaceID,
                spaceID: space.id,
                tabID: targetID,
                title: "Renamed Tab 0"))

        XCTAssertEqual(
            invalidations.count(of: targetID), 1,
            "Renaming the changed tab must invalidate its own row once.")
        for other in tabModels.dropFirst() {
            XCTAssertEqual(
                invalidations.count(of: other.id), 0,
                "Renaming tab 0 must not invalidate unrelated tab \(other.displayTitle).")
        }
    }

    func testStreamingIntoOneChatDoesNotInvalidateOtherChatsOrBrowserTabs() async throws {
        let tabs = (0..<3).map { index in
            TabState.Seed(
                id: UUID(fixed: 960 + index),
                title: "Article \(index)",
                url: URL(string: "https://example.com/article-\(index)")!,
                placement: .current
            )
        }
        let space = SpaceState.Seed(
            id: UUID(fixed: 970),
            profileID: UUID(fixed: 971),
            name: "Work",
            symbol: "briefcase",
            accent: .blue,
            folders: [],
            tabs: tabs
        )
        let fixture = makeFixture(space: space)
        let model = fixture.model
        let host = OhmIntelligenceHost { OhmIntelligence(local: { _, _ in nil }, hosting: { _, _ in nil }) }
        let ask = host.activate().ask
        ask.isSpaceLocked = { _ in false }
        let baseDate = Date(timeIntervalSince1970: 1_760_000_040)
        let chats = (0..<5).map { index -> BrowserAskThread in
            BrowserAskThread(
                id: UUID(fixed: 980 + index),
                title: "Chat \(index)",
                turns: [
                    BrowserAskTurn(
                        id: UUID(fixed: 990 + index),
                        prompt: "Prompt \(index)",
                        reply: "Reply \(index)",
                        state: index == 0 ? .running : .done,
                        startedAt: baseDate.addingTimeInterval(-Double((index + 1) * 120)),
                        finishedAt: index == 0 ? nil : baseDate.addingTimeInterval(-Double((index + 1) * 90)))
                ],
                updatedAt: baseDate.addingTimeInterval(-Double((index + 1) * 120)),
                spaceID: space.id
            )
        }
        ask.threads = chats
        model.ohm = host
        model.prepareBrowser()
        model.sceneDidChange(to: .active)

        let spaceModel = try XCTUnwrap(fixture.browser.spaceModel(space.id))
        let tabModels = tabs.compactMap { spaceModel.shownTab($0.id) }
        let tabInvalidations = InvalidationCounts(ids: tabModels.map(\.id))
        for tab in tabModels {
            let tabID = tab.id
            withObservationTracking {
                _ = model.shellTabTitle(for: tab)
            } onChange: {
                tabInvalidations.record(tabID)
            }
        }

        let bucketedNow = { (date: Date) in
            Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 60).rounded(.down) * 60)
        }
        let baselineSnapshots = Dictionary(
            uniqueKeysWithValues: chats.map { chat in
                (chat.id, OrbitAskSidebarRowSnapshot.from(thread: chat, ask: ask, now: bucketedNow(baseDate)))
            })

        // Simulate a streaming delta on chat 0 ten seconds later (same minute bucket).
        var updated = ask.threads
        updated[0].turns[0].reply += " streamed token"
        ask.threads = updated

        let afterDate = baseDate.addingTimeInterval(10)
        var changedOtherChats = 0
        for chat in ask.threads.dropFirst() {
            let after = OrbitAskSidebarRowSnapshot.from(thread: chat, ask: ask, now: bucketedNow(afterDate))
            if after != baselineSnapshots[chat.id] { changedOtherChats += 1 }
        }

        XCTAssertEqual(
            changedOtherChats, 0,
            "Streaming into chat 0 must not change other chats' sidebar row snapshots.")
        for tab in tabModels {
            XCTAssertEqual(
                tabInvalidations.count(of: tab.id), 0,
                "Streaming into chat 0 must not invalidate browser tab \(tab.displayTitle).")
        }
        await host.shutdown()
    }

    // MARK: - Helpers

    private func makeFixture(space: SpaceState.Seed) -> (browser: BrowserStore, model: MobileBrowserRootModel) {
        let browser = BrowserStore.hostingPages(
            SessionState.Seed(spaces: [space]),
            showing: space.id,
            tabs: space.tabs.first.map { [space.id: $0.id] } ?? [:],
            workspaceKind: .persistent,
            core: .hostingPages(contentRuleLists: EmptyInvalidationContentRuleListProvider())
        )
        let pages = MobileBrowserPageStore(
            browser: browser,
            workspaceKind: .persistent,
            usesEphemeralWebsiteDataStores: true
        )
        let spaceAccess = BrowserSpaceAccessController(
            core: browser.core, authenticator: InvalidationDeviceAuthenticator())
        let model = MobileBrowserRootModel(
            browser: browser,
            pages: pages,
            spaceAccess: spaceAccess,
            windowState: nil,
            startupBehavior: .lastActiveTab
        )
        return (browser, model)
    }
}

@MainActor
private final class EmptyInvalidationContentRuleListProvider: BrowserContentRuleListProviding {
    func balancedRuleLists() async throws -> [WKContentRuleList] { [] }
}

@MainActor
private final class InvalidationDeviceAuthenticator: BrowserDeviceAuthenticating {
    func authenticate(reason: String) async throws -> Bool { true }
}

private final class InvalidationCounts: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [UUID: Int]

    init(ids: [UUID]) {
        counts = Dictionary(uniqueKeysWithValues: ids.map { ($0, 0) })
    }

    func record(_ id: UUID) {
        lock.withLock { counts[id, default: 0] += 1 }
    }

    func count(of id: UUID) -> Int {
        lock.withLock { counts[id, default: 0] }
    }
}
