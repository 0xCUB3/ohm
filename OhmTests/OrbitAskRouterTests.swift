import XCTest
@testable import Ohm

@MainActor
final class OrbitAskRouterTests: XCTestCase {
    private let sampleFolders: [OrbitAskRouter.IndexedFolder] = [
        OrbitAskRouter.IndexedFolder(
            path: "/Users/dev/projects/ohm-ohm",
            name: "ohm-ohm",
            remoteSlugs: ["alex/ohm-ohm"],
            fileStems: ["BrowserAskMathRenderer", "OrbitMacShellView", "project"]
        ),
        OrbitAskRouter.IndexedFolder(
            path: "/Users/dev/projects/reflex-notes",
            name: "reflex-notes",
            remoteSlugs: ["alex/reflex-notes"],
            fileStems: ["notes", "README"]
        ),
    ]

    func testRoutesGitHubRepoURLToMatchingLocalFolder() {
        let input = OrbitRouteInput(
            query: "fix the build error in BrowserAskMathRenderer",
            spaceID: nil,
            spaceName: "Work",
            activePageTitle: "Pull Request #42 · alex/ohm-ohm",
            activePageURL: "https://github.com/alex/ohm-ohm/pull/42",
            splitPaneTitles: [],
            openTabs: [],
            pastThreads: []
        )

        let result = OrbitAskRouter.shared.routeDeterministic(input, customFolders: sampleFolders)
        XCTAssertTrue(result.isConfident, "Git remote + file stem should route confidently")
        guard case .localFolder(let path, let name) = result.candidates.first?.target else {
            return XCTFail("Expected localFolder as top route, got \(String(describing: result.candidates.first))")
        }
        XCTAssertEqual(name, "ohm-ohm")
        XCTAssertEqual(path, "/Users/dev/projects/ohm-ohm")
    }

    func testRoutesSplitComparisonWhenTwoPanesVisible() {
        let input = OrbitRouteInput(
            query: "compare these two laptops for battery and price",
            spaceID: nil,
            spaceName: "Shopping",
            activePageTitle: "MacBook Pro 14",
            activePageURL: "https://example.com/mbp14",
            splitPaneTitles: ["MacBook Pro 14", "ThinkPad X1 Carbon"],
            openTabs: [],
            pastThreads: []
        )

        let result = OrbitAskRouter.shared.routeDeterministic(input, customFolders: sampleFolders)
        XCTAssertTrue(result.isConfident)
        guard case .splitComparison(let left, let right) = result.candidates.first?.target else {
            return XCTFail("Expected splitComparison, got \(String(describing: result.candidates.first))")
        }
        XCTAssertEqual(left, "MacBook Pro 14")
        XCTAssertEqual(right, "ThinkPad X1 Carbon")
    }

    func testRoutesDeicticQuestionToCurrentPage() {
        let input = OrbitRouteInput(
            query: "summarize this article and check the claim",
            spaceID: nil,
            spaceName: "Reading",
            activePageTitle: "Quantum Error Correction Breakthrough",
            activePageURL: "https://arxiv.org/abs/2501.00001",
            splitPaneTitles: [],
            openTabs: [],
            pastThreads: []
        )

        let result = OrbitAskRouter.shared.routeDeterministic(input, customFolders: sampleFolders)
        XCTAssertTrue(result.isConfident)
        guard case .currentPage(let title, _) = result.candidates.first?.target else {
            return XCTFail("Expected currentPage, got \(String(describing: result.candidates.first))")
        }
        XCTAssertEqual(title, "Quantum Error Correction Breakthrough")
    }

    func testConfidenceGateRequiresSixtyPercentAndFifteenPointMargin() {
        let tight = [
            OrbitRouteCandidate(id: "a", target: .currentPage(title: "A", host: ""), title: "A", subtitle: "", symbol: "doc", rawScore: 2.0, confidencePct: 0),
            OrbitRouteCandidate(id: "b", target: .localFolder(path: "/b", name: "B"), title: "B", subtitle: "", symbol: "folder", rawScore: 1.9, confidencePct: 0),
        ]
        let tightResult = OrbitAskRouter.finalize(tight, usedTieBreaker: false)
        XCTAssertFalse(tightResult.isConfident, "Near tie must never be marked confident")

        let clear = [
            OrbitRouteCandidate(id: "a", target: .currentPage(title: "A", host: ""), title: "A", subtitle: "", symbol: "doc", rawScore: 4.5, confidencePct: 0),
            OrbitRouteCandidate(id: "b", target: .localFolder(path: "/b", name: "B"), title: "B", subtitle: "", symbol: "folder", rawScore: 1.0, confidencePct: 0),
        ]
        let clearResult = OrbitAskRouter.finalize(clear, usedTieBreaker: false)
        XCTAssertTrue(clearResult.isConfident, "Clear winner >=60% and >=15pt margin should be confident")
    }

    func testLearnedUserPickMemoryOverridesAmbiguousRoute() {
        let spaceID = UUID()
        let folderID = "folder:/Users/dev/projects/reflex-notes"
        OrbitAskRouter.shared.recordUserPick(
            query: "sync quarterly roadmap",
            candidateID: folderID,
            spaceID: spaceID
        )

        let input = OrbitRouteInput(
            query: "update quarterly roadmap",
            spaceID: spaceID,
            spaceName: "Personal",
            activePageTitle: "Blank Page",
            activePageURL: "https://example.com",
            splitPaneTitles: [],
            openTabs: [],
            pastThreads: []
        )
        let result = OrbitAskRouter.shared.routeDeterministic(input, customFolders: sampleFolders)
        XCTAssertEqual(result.candidates.first?.id, folderID)
    }

    func testRoutableRequestHeuristicFiltersShortKeywordsAndURLs() {
        XCTAssertFalse(OrbitAskRouter.looksLikeRoutableRequest("github.com"))
        XCTAssertFalse(OrbitAskRouter.looksLikeRoutableRequest("https://apple.com"))
        XCTAssertFalse(OrbitAskRouter.looksLikeRoutableRequest("> sidebar"))
        XCTAssertFalse(OrbitAskRouter.looksLikeRoutableRequest("arc"))
        XCTAssertTrue(OrbitAskRouter.looksLikeRoutableRequest("summarize this"))
        XCTAssertTrue(OrbitAskRouter.looksLikeRoutableRequest("compare these two laptops"))
        XCTAssertTrue(OrbitAskRouter.looksLikeRoutableRequest("why?"))
    }

    func testKaTeXDetectorHandlesLaTeXAndIgnoresCurrency() {
        XCTAssertFalse(OrbitKaTeXDetector.containsMath("The MacBook costs $1,399 and the ThinkPad costs $1,819 ($420 cheaper)."))
        XCTAssertFalse(OrbitKaTeXDetector.containsMath("Plain text summary without formulas."))
        XCTAssertTrue(OrbitKaTeXDetector.containsMath(#"Spectral radius $\rho(G) = \frac{|bc|}{|ad|} < 1$."#))
        XCTAssertTrue(OrbitKaTeXDetector.containsMath(#"$$\begin{pmatrix} a & b \\ c & d \end{pmatrix}$$"#))
        XCTAssertTrue(OrbitKaTeXDetector.containsMath(#"Using \(x^2 + y^2 = r^2\) gives the radius."#))
    }

    func testRouteAwareReturnDefaults() {
        XCTAssertTrue(OrbitRouteCandidate.Target.localFolder(path: "/tmp/repo", name: "repo").defaultsToBackground)
        XCTAssertFalse(OrbitRouteCandidate.Target.currentPage(title: "Article", host: "example.com").defaultsToBackground)
        XCTAssertFalse(OrbitRouteCandidate.Target.splitComparison(leftTitle: "A", rightTitle: "B").defaultsToBackground)
        XCTAssertFalse(OrbitRouteCandidate.Target.pastThread(threadID: UUID(), title: "Prev").defaultsToBackground)
        XCTAssertFalse(OrbitRouteCandidate.Target.openTab(tabID: UUID(), title: "Tab", host: "example.com").defaultsToBackground)
    }
}
