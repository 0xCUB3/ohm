import Foundation
import Testing
@testable import OhmCore

@Suite("Quick-search bangs and address parsing")
@MainActor
struct QuickSearchTests {
    private func store() -> BrowserStore { BrowserStore.sample(includeSampleRemoteDevices: false) }

    @Test("A bang with a query ranks its site search first, then the web search")
    func bangRanksFirst() throws {
        let results = store().rankCommandBar(query: "  !gh swift-evolution ")
        #expect(results.count == 2)
        let top = try #require(results.first)
        #expect(top.kind == .navigate("https://github.com/search?q=swift-evolution"))
        #expect(top.title == "Search GitHub for \u{201C}swift-evolution\u{201D}")
        #expect(top.subtitle == "github.com")
        #expect(top.shortcutHint == "!gh")
        if case .search = results.last?.kind {} else { Issue.record("web search should stay last") }
    }

    @Test("Bang queries percent-encode spaces, reserved characters, and Unicode")
    func bangEncoding() {
        func url(_ input: String) -> String? { QuickSearchBang.parse(input).map { $0.bang.url(for: $0.query) } }
        #expect(url("!mdn AbortController signal") == "https://developer.mozilla.org/en-US/search?q=AbortController%20signal")
        #expect(url("!g c++ & co #1") == "https://www.google.com/search?q=c%2B%2B%20%26%20co%20%231")
        #expect(url("!w café/über?") == "https://en.wikipedia.org/w/index.php?search=caf%C3%A9%2F%C3%BCber%3F")
        #expect(url("!arxiv diffusion") == "https://arxiv.org/search/?query=diffusion&searchtype=all")
        #expect(url("!yt a=b") == "https://www.youtube.com/results?search_query=a%3Db")
    }

    @Test("Triggers are case-insensitive; empty queries, unknown triggers, and mid-text bangs do not fire")
    func bangParsing() {
        #expect(QuickSearchBang.parse("!GH tokio")?.bang.trigger == "gh")
        #expect(QuickSearchBang.parse("!Swift\tvapor")?.query == "vapor")
        #expect(QuickSearchBang.parse("!gh") == nil)
        #expect(QuickSearchBang.parse("!gh    ") == nil)
        #expect(QuickSearchBang.parse("!nope query") == nil)
        #expect(QuickSearchBang.parse("swift !gh tokio") == nil)
        #expect(QuickSearchBang.parse("!ghx tokio") == nil)
        #expect(Set(QuickSearchBang.all.map(\.trigger)).count == QuickSearchBang.all.count)
        for bang in QuickSearchBang.all {
            #expect(URL(string: bang.url(for: "a b&c")) != nil, "\(bang.trigger)")
            #expect(URL(string: bang.homeURL)?.host != nil, "\(bang.trigger)")
        }
    }

    @Test("A lone trigger lists matching sites, exact trigger first, and Return opens the site")
    func bangHints() {
        let store = store()
        let hints = store.rankCommandBar(query: "!g").filter { $0.id.hasPrefix("bang-") }
        #expect(hints.map(\.shortcutHint) == ["!g", "!gh"])
        #expect(hints.first?.kind == .navigate("https://www.google.com"))
        #expect(store.rankCommandBar(query: "!").filter { $0.id.hasPrefix("bang-") }.count == min(QuickSearchBang.all.count, 12))
        if case .search = store.rankCommandBar(query: "!g").last?.kind {} else { Issue.record("web search should stay last") }
    }

    @Test("Bangs only act in the all scope and never touch normal queries")
    func bangsStayOutOfTheWay() {
        let store = store()
        #expect(!store.rankCommandBar(query: "!gh tokio", scope: .tabs).contains { $0.id.hasPrefix("bang-") })
        #expect(!store.rankCommandBar(query: "gh tokio").contains { $0.id.hasPrefix("bang-") })
        #expect(!store.rankCommandBar(query: "hello!").contains { $0.id.hasPrefix("bang-") })
        #expect(BrowserStore.navigationURL(for: "!mdn AbortController") == "https://developer.mozilla.org/en-US/search?q=AbortController")
        #expect(BrowserStore.navigationURL(for: "rust async book") == nil)
    }

    @Test("Loopback, local-network, and dev-server addresses open over http, never as a search")
    func localAddresses() {
        #expect(BrowserStore.addressURL(from: "localhost") == "http://localhost")
        #expect(BrowserStore.addressURL(from: "localhost:3000") == "http://localhost:3000")
        #expect(BrowserStore.addressURL(from: "localhost:5173/dashboard") == "http://localhost:5173/dashboard")
        #expect(BrowserStore.addressURL(from: "127.0.0.1:8080/health") == "http://127.0.0.1:8080/health")
        #expect(BrowserStore.addressURL(from: "127.0.0.1:8080/api") == "http://127.0.0.1:8080/api")
        #expect(BrowserStore.addressURL(from: "0.0.0.0:8000") == "http://0.0.0.0:8000")
        #expect(BrowserStore.addressURL(from: "[::1]:8000") == "http://[::1]:8000")
        #expect(BrowserStore.addressURL(from: "[::1]") == "http://[::1]")
        #expect(BrowserStore.addressURL(from: "api.localhost:4000") == "http://api.localhost:4000")
        #expect(BrowserStore.addressURL(from: "myapp.local") == "http://myapp.local")
        #expect(BrowserStore.addressURL(from: "foo.local/path") == "http://foo.local/path")
        #expect(store().rankCommandBar(query: "localhost:3000").first?.kind == .navigate("http://localhost:3000"))
    }

    @Test("Public hosts open over https and keep path case")
    func publicAddresses() {
        #expect(BrowserStore.addressURL(from: "example.dev") == "https://example.dev")
        #expect(BrowserStore.addressURL(from: "docs.rs/tokio") == "https://docs.rs/tokio")
        #expect(BrowserStore.addressURL(from: "swift.org/download") == "https://swift.org/download")
        #expect(BrowserStore.addressURL(from: "GitHub.com/Apple/Swift") == "https://github.com/Apple/Swift")
        #expect(BrowserStore.addressURL(from: "example.com:8443/x?q=A#B") == "https://example.com:8443/x?q=A#B")
        #expect(BrowserStore.addressURL(from: "192.168.1.10") == "https://192.168.1.10")
        #expect(BrowserStore.addressURL(from: "https://Example.com/A b") == nil)
        #expect(BrowserStore.addressURL(from: "HTTPS://example.com/A") == "HTTPS://example.com/A")
    }

    @Test("Pasted addresses lose surrounding whitespace, angle brackets, and quotes")
    func pastedAddresses() {
        #expect(BrowserStore.addressURL(from: "  <https://example.com/a>\n") == "https://example.com/a")
        #expect(BrowserStore.addressURL(from: "\"docs.rs/tokio\"") == "https://docs.rs/tokio")
        #expect(BrowserStore.addressURL(from: "'localhost:3000'") == "http://localhost:3000")
        #expect(BrowserStore.addressURL(from: "\u{201C}swift.org\u{201D}") == "https://swift.org")
    }

    @Test("Dotted text that is not an address stays a search")
    func notAddresses() {
        for text in ["3.14", "v1.2.3", "1.2.3", "error.message is nil", "foo..bar", ".com", "example.com.", "Node.js",
                     "main.swift", "package.json", "user@example.com", "localhost:abc", "localhost:0", "example.com:99999",
                     "a+b.com", "e.g.", "x.y", "[::1", "[zz]:80", "note:later", "!", ""] {
            #expect(BrowserStore.addressURL(from: text) == nil, "\(text)")
        }
        #expect(!store().rankCommandBar(query: "v1.2.3").contains { if case .navigate = $0.kind { true } else { false } })
    }
}
