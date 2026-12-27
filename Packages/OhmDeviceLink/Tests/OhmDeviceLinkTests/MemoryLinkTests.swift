import Foundation
import OhmCore
import Testing

@testable import OhmDeviceLink

struct MemoryLinkTests {
    @Test(arguments: [DeviceLinkScope.tabsOnly, .approve])
    func authenticatedMemoryCalls(scope: DeviceLinkScope) async throws {
        let (a, b) = await InMemoryLinkPipe.makePair()
        async let first = SecureChannel.establish(
            over: a, localIdentity: DeviceIdentity(name: "Host", kind: .macDesktop), isInitiator: false)
        async let second = SecureChannel.establish(
            over: b, localIdentity: DeviceIdentity(name: "Client", kind: .macDesktop), isInitiator: true)
        let (server, client) = try await (first, second)
        let host = LinkSession(channel: server, grantedScope: scope)
        let link = LinkSession(channel: client, grantedScope: scope)
        await host.register(MemoryLinkCapability { request, _ in try DeviceLinkCodec.encode(request) })
        await host.start()
        await link.start()
        let space = UUID()
        let actions: [MemoryLinkRequest.Action] = [
            .summary, .blocks(query: "preferences", shared: nil), .remember(text: "Local", shared: false),
            .forget(id: "a"), .undo(transaction: "b"), .approve(id: "a", digest: "v1"),
            .reject(id: "b", digest: "v2"), .setProactive(false),
        ]
        for action in actions {
            let request = MemoryLinkRequest(spaceID: space, action: action)
            let reply: MemoryLinkRequest? = try? await DeviceLinkClient(session: link).memory(request)
            #expect(reply == (scope == .approve ? request : nil))
        }
        let forged = try await link.invoke(
            capability: "memory", method: "summary",
            payload: DeviceLinkCodec.encode(MemoryLinkRequest(spaceID: space, action: .forget(id: "a"))))
        #expect(!forged.ok)
        await link.close()
        await host.close()
    }
}
