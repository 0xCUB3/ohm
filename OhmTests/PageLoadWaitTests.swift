import Foundation
import Testing

@testable import Ohm

@Suite("What a page says of a load that hangs")
@MainActor
struct PageLoadWaitTests {
    @Test("EnginePageReporter keeps waiting duration across redirects and clears on commit, finish, or failure")
    func reporterWaitingDurationLifecycle() async throws {
        let reporter = EnginePageReporter(
            pageID: UUID(),
            snapshot: { pending in
                PageSnapshot(
                    url: nil, pendingURL: pending, title: "", isLoading: pending != nil, security: .unknown, media: [])
            },
            history: { nil },
            report: { _, _ in })

        #expect(reporter.waitingDuration == nil)

        reporter.started(URL(string: "https://mail.example.com/")!)
        try await Task.sleep(for: .milliseconds(40))
        let beforeRedirect = try #require(reporter.waitingDuration)
        #expect(beforeRedirect >= .milliseconds(30))

        reporter.redirected(to: URL(string: "https://accounts.example.com/login")!)
        let afterRedirect = try #require(reporter.waitingDuration)
        #expect(afterRedirect >= beforeRedirect)
        #expect(reporter.pendingURL?.host() == "accounts.example.com")

        reporter.committed(URL(string: "https://accounts.example.com/login")!)
        #expect(reporter.waitingDuration == nil)

        reporter.started(URL(string: "https://accounts.example.com/slow")!)
        #expect(reporter.waitingDuration != nil)
        let timedOut = try #require(
            PageFailure(
                error: URLError(.timedOut), replacedDocument: false,
                fallbackURL: URL(string: "https://accounts.example.com/slow")))
        #expect(timedOut.error == .timedOut)
        reporter.failed(timedOut)
        #expect(reporter.waitingDuration == nil)

        reporter.heading(to: URL(string: "https://accounts.example.com/retry")!)
        #expect(reporter.waitingDuration != nil)
        reporter.interrupted()
        #expect(reporter.waitingDuration == nil)
    }
}
