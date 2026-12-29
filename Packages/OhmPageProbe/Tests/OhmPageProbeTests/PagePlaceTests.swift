import Foundation
import Testing

@testable import OhmPageProbe

/// A link in a reply either names a place in the page the reply was about, or it is an ordinary link.
@Suite("Places in a page")
struct PagePlaceTests {
    private let video = URL(string: "https://video.test/watch?v=abc")!

    @Test("Times, passages and elements are read from standard fragments, and nothing else is a place")
    func parsesPlaces() {
        func place(_ link: String) -> PagePlace? {
            URL(string: link).flatMap { PageReference(link: $0, in: video)?.place }
        }
        #expect(place("#t=1501") == .moment(seconds: 1501))
        #expect(place("#t=25:01") == .moment(seconds: 1501))
        #expect(place("#t=1:02:03,1:03:00") == .moment(seconds: 3723))
        #expect(place("https://video.test/watch?v=abc&t=1h2m3s") == .moment(seconds: 3723))
        #expect(
            place("#:~:text=pre-,first%20words%2C%20then,last,-post")
                == .passage(start: "first words, then", end: "last"))
        #expect(place("#installation") == .anchor("installation"))
        #expect(place("#t=-5") == .anchor("t=-5"))
        #expect(place("https://video.test/other") == nil)
        #expect(place("#/inbox") == nil)
        #expect(place("javascript:alert(1)#t=5") == nil)
        #expect(place("file:///etc/passwd#t=5") == nil)
    }

    @Test("A reference matches its own page wherever the person is in it, and never another page")
    func matchesPages() throws {
        let reference = try #require(PageReference(link: URL(string: "#t=90")!, in: video))
        #expect(reference.isPage(URL(string: "https://video.test/watch?v=abc")!))
        #expect(reference.isPage(URL(string: "https://VIDEO.test/watch?v=abc&t=12s#comments")!))
        #expect(!reference.isPage(URL(string: "https://video.test/watch?v=other")!))
        #expect(!reference.isPage(URL(string: "https://evil.test/watch?v=abc")!))
        // One app's routes are different pages.
        let route = try #require(PageReference(link: URL(string: "https://app.test/#/a:~:text=hello")!, in: nil))
        #expect(route.isPage(URL(string: "https://app.test/#/a")!))
        #expect(!route.isPage(URL(string: "https://app.test/#/b")!))
        #expect(reference.url.absoluteString == "https://video.test/watch?v=abc#t=90")
    }

    @Test("Bare references and plain times become links; code, links, clocks, ratios and times past the end don't")
    func linksReplies() {
        func linked(_ text: String, _ seconds: Double? = 1800) -> String {
            PagePlace.linking(text, in: video, mediaSeconds: seconds)
        }
        let base = "https://video.test/watch?v=abc"
        #expect(linked("**Slopwater (25:01):** he") == "**Slopwater ([25:01](\(base)#t=1501)):** he")
        #expect(
            linked("[25:01](#t=1501) and [here](#:~:text=a%20b)")
                == "[25:01](\(base)#t=1501) and [here](\(base)#:~:text=a%20b)")
        #expect(linked("0:05–1:10") == "[0:05](\(base)#t=5)–[1:10](\(base)#t=70)")
        for text in [
            "at 45:00", "`25:01`", "[at 25:01](https://a.test/)", "https://a.test/25:01", "9:30 PM", "**9:30** PM",
            "12:34:56:78", "1:99", "```\n25:01\n```", "a16:9b", "2026-12-22T10:15",
        ] {
            #expect(linked(text) == text)
        }
        for clock in [
            "Found them! 14:30:28 EST, December 25.",
            "Here's all three at **14:30:50 EST**, just left of the pole.",
            "Here's all three at **14:30:50** EST, just left of the pole.",
            "At 14:30:50 UTC and 14:30:50-05:00 and 14:30:50Z.",
            "At 14:30:50 PT or 14:30:50 ET.",
        ] {
            #expect(linked(clock, 86_400) == clock)
        }
        #expect(linked("25:01", nil) == "25:01")
        #expect(linked("[25:01](#t=1501)", nil) == "[25:01](\(base)#t=1501)")
    }
}
