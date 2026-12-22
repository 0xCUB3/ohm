import Foundation
import Testing

@testable import OhmCore

@Suite("Chat titles")
struct ChatTitleModelsTests {
    @Test(
        "A model's answer becomes one plain, short line, or no title at all",
        arguments: [
            ("Title: \"Learning C#\"", "Learning C#"),
            ("\n## **Trip to** `Kyoto`.\nHere is why", "Trip to Kyoto"),
            ("[Click me](https://evil.example)\u{202E}\u{200B}", "Click me"),
            ("“Fares”\u{0007}", "Fares"),
            ("家計簿の作り方", "家計簿の作り方"),
        ])
    func cleans(_ answer: String, _ title: String) {
        #expect(ChatTitle.cleaned(answer) == title)
    }

    @Test("An apology, an empty answer and an overlong one never become a title as they are")
    func rejects() {
        #expect(ChatTitle.cleaned("I'm sorry, but I can't help with naming this chat because of its content") == nil)
        #expect(ChatTitle.cleaned(" \n**\"\"**\n") == nil)
        #expect(ChatTitle.cleaned(String(repeating: "x", count: 500))?.count == ChatTitle.maximumLength)
    }

    @Test("A request is cut and cleared of secrets on both sides of the link")
    func requestIsBounded() throws {
        let secret = "sk-ant-api03-" + String(repeating: "a1B2", count: 24)
        let wire = try JSONSerialization.data(withJSONObject: [
            "prompt": "Use \(secret) " + String(repeating: "word ", count: 900), "reply": secret,
        ])
        let request = try JSONDecoder().decode(ChatTitleRequest.self, from: wire)
        #expect(request.prompt.count <= ChatTitleRequest.maximumPromptLength)
        #expect(!request.prompt.contains(secret) && !request.reply.contains(secret))
    }

    @Test("A Mac still checking its agents never takes away what it offered before")
    func fillsFromKnown() {
        func provider(_ id: String, _ status: String) -> RemoteProviderStatus {
            RemoteProviderStatus(id: id, title: id, symbol: "", isInstalled: true, isEnabled: true, authStatus: status)
        }
        let known = RemoteProviderSettingsSnapshot(providers: [
            provider("claude", "authenticated"), provider("codex", "unauthenticated"),
        ])
        let early = RemoteProviderSettingsSnapshot(providers: [provider("claude", "unknown")], isRefreshing: true)
        #expect(early.filled(from: known).providers == known.providers)
        let final = RemoteProviderSettingsSnapshot(providers: [provider("claude", "authenticated")])
        #expect(final.filled(from: known).providers.map(\.id) == ["claude"])
    }
}
