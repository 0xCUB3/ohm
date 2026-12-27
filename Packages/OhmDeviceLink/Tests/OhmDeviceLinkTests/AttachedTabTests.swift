import Foundation
import OhmAgentRuntime
import OhmDeviceLinkHost
import Synchronization
import Testing

@testable import OhmDeviceLink

@Suite("Tabs attached to a message for a linked Mac")
struct AttachedTabTests {
    @Test("A message reads the same from and to an Ohm that knows no attached tabs")
    func staysCompatible() throws {
        let old = try DeviceLinkCodec.encode(RemoteChatSendRequest(prompt: "Hi", activeTabURL: "https://a.test/"))
        #expect(!String(decoding: old, as: UTF8.self).contains("attachedTabs"))
        #expect(try DeviceLinkCodec.decode(RemoteChatSendRequest.self, from: old).attachedTabs == nil)

        let tab = try #require(
            RemoteChatAttachedTab(tabID: UUID(), url: "https://a.test/", title: "A", excerpt: "Hello"))
        let sent = RemoteChatSendRequest(prompt: "Hi", attachedTabs: [tab])
        #expect(try DeviceLinkCodec.decode(RemoteChatSendRequest.self, from: DeviceLinkCodec.encode(sent)) == sent)
    }

    @Test("Only web pages go along, without credentials, and what they say is redacted and bounded together")
    func bounds() throws {
        for address in ["", "about:blank", "file:///etc/hosts", "ohm://start", "javascript:alert(1)"] {
            #expect(RemoteChatAttachedTab(tabID: UUID(), url: address, title: "") == nil, "\(address)")
        }
        let signed = RemoteChatAttachedTab(tabID: UUID(), url: "https://me:pw@a.test/x", title: "")
        #expect(signed?.url == "https://a.test/x")

        // The Mac that takes them goes by the same rules, whatever another build put on the wire.
        let secret = "ghp_" + String(repeating: "a1B2", count: 9)
        let long = String(repeating: "word ", count: 3_000)
        var wire = (0..<12).map { _ in
            ["tabID": UUID().uuidString, "url": "https://a.test/", "title": "A", "excerpt": "\(secret) \(long)"]
        }
        wire[1]["url"] = "file:///etc/hosts"
        wire[2]["tabID"] = wire[0]["tabID"]
        let tabs = try DeviceLinkCodec.decode(
            [RemoteChatAttachedTab].self, from: JSONSerialization.data(withJSONObject: wire))
        let taken = RemoteChatAttachedTab.bounded(tabs)
        #expect(taken.count == RemoteChatAttachedTab.maxTabs)
        #expect(Set(taken.map(\.tabID)).count == taken.count)
        #expect(taken.allSatisfy { $0.url == "https://a.test/" && $0.excerpt?.contains(secret) != true })
        #expect(
            taken.reduce(0) { $0 + ($1.excerpt?.utf8.count ?? 0) } <= RemoteChatAttachedTab.maxExcerptBytes)
    }

    @Test("A chat sends another Mac only the tools that Mac serves")
    func toolsAgree() {
        #expect(AgentPeerTabs.servedTools.union(["browser_tabs"]) == BrowserToolsLinkCapability.allowedTools)
    }

    @Test("A tool call reaches the sender's tab over the link, and a revoked access reaches nothing")
    func roundTrip() async throws {
        let tabID = UUID().uuidString
        let served = Mutex<[String]>([])
        let capability = BrowserToolsLinkCapability { request, peer in
            served.withLock { $0.append("\(request.tool) \(request.targetTabIDs.joined()) for \(peer.peerName)") }
            return BrowserToolReply(isError: false, contentJSON: #"{"title":"App Store Connect"}"#)
        }
        for scope in [DeviceLinkScope.approve, .tabsOnly] {
            let (book, mini) = (
                DeviceIdentity(name: "MacBook", kind: .macBook), DeviceIdentity(name: "Mini", kind: .macDesktop)
            )
            let (client, server) = await InMemoryLinkPipe.makePair()
            async let hosting = SecureChannel.establish(over: server, localIdentity: book, isInitiator: false)
            async let dialing = SecureChannel.establish(over: client, localIdentity: mini, isInitiator: true)
            let (hostChannel, miniChannel) = try await (hosting, dialing)
            let host = LinkSession(channel: hostChannel, grantedScope: scope)
            let session = LinkSession(channel: miniChannel, grantedScope: scope)
            await host.register(capability)
            await host.start()
            await session.start()
            let request = BrowserToolRequest(tool: "browser_read", arguments: ["tabID": .string(tabID)])
            if scope == .approve {
                let reply = try await DeviceLinkClient(session: session).runBrowserTool(request)
                #expect(reply.contentJSON.contains("App Store Connect"))
            } else {
                await #expect(throws: DeviceLinkError.self) {
                    try await DeviceLinkClient(session: session).runBrowserTool(request)
                }
            }
            await session.close()
            await host.close()
        }
        #expect(served.withLock { $0 } == ["browser_read \(tabID) for Mini"])
    }
}
