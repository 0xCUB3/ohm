import Foundation
import Testing

@testable import OhmCore

@Suite struct ChatQuoteTests {
    private let text = "Take the red pill.\n\nOr take the  blue pill. Then take the red pill."

    private func quote(_ words: String, last: Bool = false) throws -> ChatQuote {
        let units = ChatQuote.folded(text)
        let whole = String(decoding: units, as: UTF16.self)
        let place = try #require(whole.range(of: words, options: last ? .backwards : []))
        let range =
            whole.utf16.distance(
                from: whole.startIndex, to: place.lowerBound)..<whole.utf16.distance(
                from: whole.startIndex, to: place.upperBound)
        return try #require(
            ChatQuote(words, at: range, of: units, turnID: UUID(), place: .reply, prompt: "Which\npill?"))
    }

    @Test func findsTheRightOneOfTheSameWords() throws {
        let units = ChatQuote.folded(text)
        #expect(try quote("red pill").range(in: units)?.lowerBound == 9)
        #expect(try quote("red pill", last: true).range(in: units)?.lowerBound == 56)
    }

    @Test func staysFoundAsTheTextAroundItChanges() throws {
        #expect(try quote("blue pill").range(in: ChatQuote.folded("Only the blue\npill is left.")) == 9..<18)
    }

    @Test func isLostOnceItsWordsChangeOrCannotBeToldApart() throws {
        #expect(try quote("blue pill").range(in: ChatQuote.folded("Only the green pill.")) == nil)
        #expect(try quote("red pill").range(in: ChatQuote.folded("A red pill, a red pill.")) == nil)
    }

    @Test func tellsTheAgentWhereItIsFromAndWhatThePersonSays() throws {
        var first = try quote("blue pill")
        first.comment = "Why this one?"
        let context = ChatQuote.context(of: [first, try quote("red pill")])
        #expect(
            context.contains("[1] From your reply to “Which pill?”:\n> blue pill\nThe person's comment: Why this one?"))
        #expect(context.contains("[2] From your reply to “Which pill?”:\n> red pill"))
        #expect(first.label == "Why this one?")
    }
}
