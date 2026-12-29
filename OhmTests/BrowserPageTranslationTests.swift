import WebKit
import XCTest

@testable import Ohm

@MainActor
final class BrowserPageTranslationTests: XCTestCase {
    func testTranslationNoticesRespectPrivateSessionsSpacesAndWindows() {
        let page = BrowserPageTranslation()
        let window = UUID()
        page.noticeSpaceID = UUID()
        let url = URL(string: "https://translation.example")
        page.documentURLDidChange(from: url, to: url)
        var privateSites = Set<String>()
        func notices(in id: UUID) -> Bool {
            BrowserPageTranslationHost.notesSite(page, in: id, privateSites: &privateSites)
        }
        XCTAssertTrue(notices(in: window))
        XCTAssertFalse(notices(in: window))
        privateSites.removeAll()
        XCTAssertTrue(notices(in: window))
        page.isPrivateBrowsing = false
        XCTAssertTrue(notices(in: window))
        XCTAssertFalse(notices(in: window))
        XCTAssertTrue(notices(in: UUID()))
        page.noticeSpaceID = UUID()
        XCTAssertTrue(notices(in: window))
    }

    func testTranslationPreservesEditableContentAndWebsiteChangesOnRestore() async throws {
        let web = try await fixture()
        let document = BrowserTranslationDocument(webView: web)
        let begun = try await document.begin(token: "first")
        XCTAssertTrue(begun)
        let batch = try await document.next(100, token: "first")
        let passages = try XCTUnwrap(batch).passages
        let texts = passages.flatMap(\.pieces).map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        XCTAssertTrue(texts.contains("Hola mundo"))
        XCTAssertTrue(texts.contains("Enviar"))
        XCTAssertFalse(texts.contains("secret"))
        XCTAssertFalse(texts.contains("no traducir"))
        let translated = passages.reversed().map { passage in
            BrowserTranslationDocument.Update(
                index: passage.index,
                runs: passage.pieces.enumerated().map { .init(piece: $0.offset, text: "Translated " + $0.element.text) }
            )
        }
        try await document.apply(translated, token: "first")
        let heading = try await web.evaluateJavaScript("document.querySelector('h1').textContent") as? String
        XCTAssertEqual(heading, "Translated Hola mundo", "Streamed responses can arrive out of document order.")
        _ = try await web.evaluateJavaScript(
            "document.querySelector('input').value='edited'; document.querySelector('#live').firstChild.data='Site update';"
        )
        try await document.restore(token: "first")
        let values =
            try await web.evaluateJavaScript(
                "[document.querySelector('h1').textContent,document.querySelector('input').value,document.querySelector('#live').textContent,document.querySelector('a').getAttribute('href')]"
            ) as? [String]
        XCTAssertEqual(values, ["Hola mundo", "edited", "Site update", "#next"])
    }

    func testASentenceIsTranslatedWholeAroundItsLinksAndCode() async throws {
        let web = try await fixture(
            """
            <p id="s">Son <a href="#a">mamíferos</a> <a href="#b">omnívoros</a>, y <code>oso()</code> los
            <b>cuenta</b>.<sup>[1]</sup></p><p>Leer</p><p>Leer</p>
            """)
        let document = BrowserTranslationDocument(webView: web)
        _ = try await document.begin(token: "whole")
        let batch = try await document.next(100, token: "whole")
        let passages = try XCTUnwrap(batch).passages
        XCTAssertEqual(passages.count, 2, "Repeated words are translated once.")
        let sentence = try XCTUnwrap(passages.first { $0.pieces.count > 1 })
        XCTAssertEqual(
            sentence.pieces.map(\.text),
            ["Son ", "mamíferos", " ", "omnívoros", ", y ", "oso()", " los ", "cuenta", ".", "[1]"])
        XCTAssertEqual(sentence.pieces.filter(\.isKept).map(\.text), ["oso()", "[1]"])

        let applied = try await document.apply(
            [
                .init(
                    index: sentence.index,
                    runs: [
                        .init(piece: 0, text: "They are "), .init(piece: 3, text: "omnivorous "),
                        .init(piece: 1, text: "mammals"), .init(piece: 4, text: ", and "),
                        .init(piece: 5, text: "oso()"), .init(piece: nil, text: " "), .init(piece: 7, text: "counts "),
                        .init(piece: 6, text: "them"), .init(piece: 8, text: "."),
                    ])
            ], token: "whole")
        XCTAssertEqual(applied, 1)
        let translated = try await text(of: "#s", in: web)
        XCTAssertEqual(translated, "They are omnivorous mammals, and oso() counts them.[1]")
        let code = try await text(of: "code", in: web)
        XCTAssertEqual(code, "oso()")
        let links = "[...document.links].map(a => a.textContent)"
        let translatedLinks = try await web.evaluateJavaScript(links) as? [String]
        XCTAssertEqual(translatedLinks, ["", "omnivorous"], "A link never takes in words that aren't its own.")

        try await document.restore(token: "whole")
        let originalLinks = try await web.evaluateJavaScript(links) as? [String]
        XCTAssertEqual(originalLinks, ["mamíferos", "omnívoros"])
    }

    // MARK: - The page's translation

    func testOffersOnlyLanguagesThePersonDoesNotRead() async throws {
        let web = try await fixture()
        let document = BrowserTranslationDocument(webView: web)
        let english = translation(reading: ["en-US"])
        await english.look(at: document)
        XCTAssertEqual(english.phase, .offered)
        XCTAssertEqual(english.sourceID, "es")
        XCTAssertEqual(english.targetID, "en-US")

        let both = translation(reading: ["en-US", "es-MX"])
        await both.look(at: document)
        XCTAssertEqual(both.phase, .none, "A second language the person reads needs no translation.")

        let unsupported = translation(reading: ["en-US"], support: .unsupported)
        await unsupported.look(at: document)
        XCTAssertEqual(unsupported.phase, .unavailable)
        XCTAssertNil(unsupported.problem)
        unsupported.act()
        XCTAssertNotNil(unsupported.problem, "Asking for one Apple doesn't have says so.")
        XCTAssertEqual(unsupported.phase, .unavailable)
    }

    func testEveryLanguageThePersonReadsIsOfferedAndTranslatesThePagesOwnWords() async throws {
        let web = try await fixture()
        let translation = BrowserPageTranslation(
            preferredLanguages: { ["en-US", "en-GB", "tlh", "fr-FR"] },
            support: { _, target in target == "tlh" ? .unsupported : .installed(isFast: false) })
        await translation.look(at: BrowserTranslationDocument(webView: web))
        XCTAssertEqual(translation.choices, ["en-US", "fr-FR"])
        await translation.start()
        let first = Task { await translation.run(using: StandInTranslator()) }
        try await waitUntil("the page to translate") { translation.phase == .translated }
        XCTAssertEqual(translation.choices, ["fr-FR"])

        translation.translate(to: "fr-FR")
        await first.value
        try await waitUntil("the next session") { translation.configuration?.target?.languageCode == .french }
        let second = Task { await translation.run(using: StandInTranslator()) }
        try await waitUntil("the page to translate again") { translation.phase == .translated }
        let heading = try await text(of: "h1", in: web)
        XCTAssertEqual(heading, "en:Hola mundo", "The second translation reads the original, not the first one.")
        XCTAssertEqual(translation.choices, ["en-US"])
        translation.showOriginal()
        await second.value
    }

    func testATranslationThatLeavingThePageInterruptedGoesOnWhenItReturns() async throws {
        let web = try await fixture()
        let translation = translation(reading: ["en-US"])
        await translation.look(at: BrowserTranslationDocument(webView: web))
        await translation.start()
        translation.suspend()
        XCTAssertEqual(translation.phase, .offered)
        translation.resume()
        try await waitUntil("the translation to go on") { translation.configuration != nil }
        XCTAssertTrue(translation.isWorking)

        translation.act()
        translation.resume()
        XCTAssertEqual(translation.phase, .offered, "One the person stopped stays stopped.")
    }

    func testTranslatesWhatThePageHasAndGainsAndGivesTheOriginalBack() async throws {
        let web = try await fixture()
        let translation = translation(reading: ["en-US"])
        await translation.look(at: BrowserTranslationDocument(webView: web))
        await translation.start()
        XCTAssertTrue(translation.isWorking)
        XCTAssertNotNil(translation.configuration)
        let translator = StandInTranslator()
        let run = Task { await translation.run(using: translator) }

        try await waitUntil("the page to translate") { translation.phase == .translated }
        XCTAssertEqual(translator.prepared, 1)
        let heading = try await text(of: "h1", in: web)
        XCTAssertEqual(heading, "en:Hola mundo")
        _ = try await web.evaluateJavaScript(
            "const added = document.createElement('p'); added.id = 'added'; added.textContent = 'Más noticias'; document.body.append(added); 0"
        )
        try await waitUntil("added content to translate") {
            try await self.text(of: "#added", in: web) == "en:Más noticias"
        }
        XCTAssertEqual(translation.phase, .translated)

        translation.act()
        await run.value
        try await waitUntil("added content to restore") { try await self.text(of: "#added", in: web) == "Más noticias" }
        let original = try await text(of: "h1", in: web)
        XCTAssertEqual(original, "Hola mundo")
        XCTAssertEqual(translation.phase, .offered)
        XCTAssertNil(translation.configuration)
        XCTAssertNil(translation.problem)
    }

    func testAFailedTranslationLeavesTheOriginalAndSaysWhy() async throws {
        let web = try await fixture()
        let translation = translation(reading: ["en-US"])
        await translation.look(at: BrowserTranslationDocument(webView: web))
        await translation.start()
        await translation.run(using: StandInTranslator(failsAfter: 1))

        XCTAssertEqual(translation.phase, .offered)
        XCTAssertNotNil(translation.problem)
        try await waitUntil("the heading to restore") { try await self.text(of: "h1", in: web) == "Hola mundo" }
    }

    func testANewDocumentForgetsTheLastOnesTranslation() async throws {
        let web = try await fixture()
        let translation = translation(reading: ["en-US"])
        await translation.look(at: BrowserTranslationDocument(webView: web))
        await translation.start()
        let run = Task { await translation.run(using: StandInTranslator()) }
        try await waitUntil("the page to translate") { translation.phase == .translated }

        translation.reset()
        await run.value

        XCTAssertEqual(translation.phase, .none)
        XCTAssertNil(translation.configuration)
        XCTAssertNil(translation.problem)
    }

    // MARK: - Actions - Fixtures

    private func translation(
        reading languages: [String], support: BrowserTranslationPreference.Support = .installed(isFast: false)
    ) -> BrowserPageTranslation {
        BrowserPageTranslation(preferredLanguages: { languages }, support: { _, _ in support })
    }

    private func text(of selector: String, in web: WKWebView) async throws -> String? {
        try await web.evaluateJavaScript("document.querySelector('\(selector)')?.textContent") as? String
    }

    private static let news = """
        <h1>Hola mundo</h1><p id="live">Noticias nuevas</p>
        <p>Las noticias de hoy hablan del tiempo, de la ciudad y de la gente que vive en ella.</p>
        <a href="#next">Continuar</a><label>Nombre<input value="secret"></label>
        <textarea>secret</textarea><div contenteditable>secret</div><button>Enviar</button>
        <p translate="no">no traducir</p><p hidden>secret</p><script>const secret = 'secret';</script>
        """

    private func fixture(_ body: String = news) async throws -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        web.loadHTMLString(
            "<html lang=\"es\"><body>\(body)</body></html>", baseURL: URL(string: "https://translation.ohm.test"))
        try await waitForLoad(web)
        return web
    }

    private func waitForLoad(_ web: WKWebView) async throws {
        for _ in 0..<100 {
            if !web.isLoading, (try? await web.evaluateJavaScript("document.readyState")) as? String == "complete" {
                return
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTFail("Translation fixture did not load")
    }
}

/// Puts `en:` before each passage, the last one first.
@MainActor
private final class StandInTranslator: BrowserPageTranslator {
    private(set) var prepared = 0
    private let failsAfter: Int?

    init(failsAfter: Int? = nil) { self.failsAfter = failsAfter }

    func prepare() async throws { prepared += 1 }

    func translate(
        _ passages: [BrowserTranslationDocument.Passage],
        receive: @escaping @MainActor @Sendable ([BrowserTranslationDocument.Update]) async throws -> Void
    ) async throws {
        for (count, passage) in passages.reversed().enumerated() {
            if count == failsAfter { throw URLError(.unknown) }
            let runs = passage.pieces.enumerated().map { index, piece in
                BrowserTranslationDocument.Update.Run(piece: index, text: (index == 0 ? "en:" : "") + piece.text)
            }
            try await receive([.init(index: passage.index, runs: runs)])
        }
    }

    func cancel() {}
}
