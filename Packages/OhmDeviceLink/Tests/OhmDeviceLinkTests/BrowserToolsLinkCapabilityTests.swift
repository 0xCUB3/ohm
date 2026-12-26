import Foundation
import OhmAgentRuntime
import OhmDeviceLinkHost
import Synchronization
import Testing

@testable import OhmDeviceLink

@Suite("BrowserToolsLinkCapability allowlist, scope gates, and Private/locked rejection")
struct BrowserToolsLinkCapabilityTests {
    private static func makeSessionPair(
        hostScope: DeviceLinkScope,
        capability: BrowserToolsLinkCapability?
    ) async throws -> (host: LinkSession, client: LinkSession) {
        let hostID = DeviceIdentity(name: "m4mbp", kind: .macDesktop)
        let clientID = DeviceIdentity(name: "mini", kind: .macDesktop)
        let (cPipe, sPipe) = await InMemoryLinkPipe.makePair()
        async let sChTask = SecureChannel.establish(over: sPipe, localIdentity: hostID, isInitiator: false)
        async let cChTask = SecureChannel.establish(over: cPipe, localIdentity: clientID, isInitiator: true)
        let (sCh, cCh) = try await (sChTask, cChTask)

        let hostSession = LinkSession(channel: sCh, grantedScope: hostScope)
        let clientSession = LinkSession(channel: cCh, grantedScope: hostScope)
        if let capability { await hostSession.register(capability) }
        await hostSession.start()
        await clientSession.start()
        return (hostSession, clientSession)
    }

    @Test("Allowlists exactly the 10 CLI browser tools and rejects all others")
    func allowlistAndDisallowedTools() async throws {
        let expectedReadOnly: Set<String> = [
            "browser_tabs", "browser_snapshot", "browser_read", "browser_screenshot",
            "browser_console", "browser_network", "browser_inspect",
        ]
        let expectedMutating: Set<String> = ["browser_open", "browser_navigate", "browser_act"]
        #expect(BrowserToolsLinkCapability.readOnlyTools == expectedReadOnly)
        #expect(BrowserToolsLinkCapability.mutatingTools == expectedMutating)
        #expect(BrowserToolsLinkCapability.allowedTools.count == 10)

        let invoked = Mutex<[String]>([])
        let cap = BrowserToolsLinkCapability { req, _ in
            invoked.withLock { $0.append(req.tool) }
            return BrowserToolReply(isError: false, contentJSON: "{\"ok\":true}")
        }
        let (host, client) = try await Self.makeSessionPair(hostScope: .approve, capability: cap)

        for disallowed in ["browser_evaluate", "browser_close", "browser_repl", "computer", "workspace_shell"] {
            let payload = try DeviceLinkCodec.encode(BrowserToolRequest(tool: disallowed))
            let reply = try await client.invoke(
                capability: BrowserToolsLinkCapability.capabilityID, method: disallowed, payload: payload)
            #expect(!reply.ok, "Expected \(disallowed) to be rejected")
            #expect(reply.errorMessage?.contains("not allowed") == true)
        }
        #expect(invoked.withLock { $0 }.isEmpty)

        // Mismatched method vs request.tool must be rejected even at .approve scope.
        let spoofedPayload = try DeviceLinkCodec.encode(BrowserToolRequest(tool: "browser_open"))
        let spoofedReply = try await client.invoke(
            capability: BrowserToolsLinkCapability.capabilityID, method: "browser_tabs", payload: spoofedPayload)
        #expect(!spoofedReply.ok)
        #expect(spoofedReply.errorMessage?.contains("mismatch") == true)
        #expect(invoked.withLock { $0 }.isEmpty)

        await client.close()
        await host.close()
    }

    @Test("Lists tabs at .tabsOnly and does everything else at .approve")
    func scopeGating() async throws {
        let invoked = Mutex<[String]>([])
        let cap = BrowserToolsLinkCapability { req, _ in
            invoked.withLock { $0.append(req.tool) }
            return BrowserToolReply(isError: false, contentJSON: "{\"tool\":\"\(req.tool)\"}")
        }

        // 1. .tabsOnly peer: only the tab list is served, and the rest is blocked before onInvoke.
        let (roHost, roClient) = try await Self.makeSessionPair(hostScope: .tabsOnly, capability: cap)
        for tool in BrowserToolsLinkCapability.allowedTools.sorted() {
            let payload = try DeviceLinkCodec.encode(BrowserToolRequest(tool: tool))
            let reply = try await roClient.invoke(
                capability: BrowserToolsLinkCapability.capabilityID, method: tool, payload: payload)
            #expect(reply.ok == (tool == "browser_tabs"), "\(tool) at .tabsOnly")
        }
        #expect(invoked.withLock { $0 } == ["browser_tabs"])
        await roClient.close()
        await roHost.close()

        // 2. .approve peer: every allowed tool succeeds.
        invoked.withLock { $0.removeAll() }
        let (rwHost, rwClient) = try await Self.makeSessionPair(hostScope: .approve, capability: cap)
        for tool in BrowserToolsLinkCapability.allowedTools.sorted() {
            let payload = try DeviceLinkCodec.encode(
                BrowserToolRequest(tool: tool, arguments: ["url": .string("https://example.com")]))
            let reply = try await rwClient.invoke(
                capability: BrowserToolsLinkCapability.capabilityID, method: tool, payload: payload)
            #expect(reply.ok, "Expected \(tool) to succeed at .approve")
        }
        #expect(Set(invoked.withLock { $0 }) == BrowserToolsLinkCapability.allowedTools)
        await rwClient.close()
        await rwHost.close()
    }

    @Test("Bounds the pages and the time of one call, and stops the work when either runs out")
    func batchAndDeadlineBounds() async throws {
        let invoked = Mutex(0)
        let stopped = Mutex(false)
        let cap = BrowserToolsLinkCapability(deadline: .milliseconds(50)) { _, _ in
            invoked.withLock { $0 += 1 }
            do { try await Task.sleep(for: .seconds(30)) } catch {
                stopped.withLock { $0 = true }
                throw error
            }
            return BrowserToolReply(isError: false, contentJSON: "{}")
        }
        let (host, client) = try await Self.makeSessionPair(hostScope: .approve, capability: cap)
        func call(_ tool: String, _ name: String, count: Int) async throws -> LinkReply {
            let items = (0..<count).map { _ in JSONValue.string(UUID().uuidString) }
            return try await client.invoke(
                capability: BrowserToolsLinkCapability.capabilityID, method: tool,
                payload: try DeviceLinkCodec.encode(BrowserToolRequest(tool: tool, arguments: [name: .array(items)])))
        }
        let tooMany = BrowserToolsLinkCapability.maxBatchItems + 1
        #expect(try await !call("browser_read", "tabIDs", count: tooMany).ok)
        #expect(try await !call("browser_open", "urls", count: tooMany).ok)
        #expect(invoked.withLock { $0 } == 0)

        let late = try await call("browser_read", "tabIDs", count: tooMany - 1)
        #expect(!late.ok)
        #expect(invoked.withLock { $0 } == 1)
        #expect(stopped.withLock { $0 })

        await client.close()
        await host.close()
    }

    @Test("Rejects Private and locked Space targets without invoking handler")
    func privateAndLockedRejection() async throws {
        let lockedTabID = UUID().uuidString
        let invoked = Mutex(0)
        let cap = BrowserToolsLinkCapability(
            isTargetRestricted: { req in
                req.targetTabIDs.contains(lockedTabID)
            },
            onInvoke: { _, _ in
                invoked.withLock { $0 += 1 }
                return BrowserToolReply(isError: false, contentJSON: "{\"ok\":true}")
            }
        )
        let (host, client) = try await Self.makeSessionPair(hostScope: .approve, capability: cap)
        for arguments: [String: JSONValue] in [
            ["tabID": .string(lockedTabID)], ["tabId": .string(lockedTabID)], ["tab_id": .string(lockedTabID)],
            ["tabIDs": .array([.string(UUID().uuidString), .string(lockedTabID)])],
        ] {
            let payload = try DeviceLinkCodec.encode(BrowserToolRequest(tool: "browser_read", arguments: arguments))
            let reply = try await client.invoke(
                capability: BrowserToolsLinkCapability.capabilityID, method: "browser_read", payload: payload)
            #expect(!reply.ok)
            #expect(reply.errorMessage == BrowserToolsLinkCapability.restrictedSpaceMessage)
        }
        #expect(invoked.withLock { $0 } == 0)

        await client.close()
        await host.close()
    }

    @Test("Remote browser_act upload is refused over Device Link")
    func remoteUploadIsRefused() async throws {
        let invoked = Mutex(0)
        let cap = BrowserToolsLinkCapability { _, _ in
            invoked.withLock { $0 += 1 }
            return BrowserToolReply(isError: false, contentJSON: "{\"ok\":true}")
        }
        let (host, client) = try await Self.makeSessionPair(hostScope: .fullControl, capability: cap)
        let payload = try DeviceLinkCodec.encode(
            BrowserToolRequest(
                tool: "browser_act",
                arguments: ["action": .string(" upload "), "ref": .string("e1"), "text": .string("/etc/passwd")]))
        let reply = try await client.invoke(
            capability: BrowserToolsLinkCapability.capabilityID, method: "browser_act", payload: payload)
        #expect(!reply.ok)
        #expect(reply.errorMessage?.contains("Uploading local files") == true)
        #expect(invoked.withLock { $0 } == 0)
        await client.close()
        await host.close()
    }

    @Test("Peer without browser capability (ohmd) returns unsupported capability error")
    func missingCapabilityReportsUnsupported() async throws {
        let (host, client) = try await Self.makeSessionPair(hostScope: .approve, capability: nil)
        let payload = try DeviceLinkCodec.encode(BrowserToolRequest(tool: "browser_tabs"))
        let reply = try await client.invoke(
            capability: BrowserToolsLinkCapability.capabilityID, method: "browser_tabs", payload: payload)
        #expect(!reply.ok)
        #expect(reply.errorMessage?.contains("Unsupported device capability: browser") == true)
        await client.close()
        await host.close()
    }
}
