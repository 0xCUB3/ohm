import Foundation
import OhmAgentRuntime
import Testing

@Suite("Local Control Socket & Sync CLI Routing")
struct LocalControlAndSyncCLITests {
    @Test("Dev tools route through both help forms and preserve command flags")
    func routesDevTools() {
        for command in ["console", "network", "inspect"] {
            #expect(OhmCLIArgParser.knownSubcommands.contains(command))
            #expect(OhmCLIArgParser.routeTopLevel(["help", command]) == .help(command))
            #expect(OhmCLIArgParser.routeTopLevel([command, "--help"]) == .help(command))
            #expect(OhmCLIArgParser.routeTopLevel([command, "--json"]) == .subcommand(command, ["--json"]))
        }
    }

    @Test("OhmCLIArgParser routes sync subcommand and --help cleanly")
    func routesSyncSubcommand() {
        #expect(
            OhmCLIArgParser.routeTopLevel(["sync", "status", "--json"])
                == .subcommand("sync", ["status", "--json"])
        )
        #expect(OhmCLIArgParser.routeTopLevel(["sync", "--help"]) == .help("sync"))
        #expect(
            OhmCLIArgParser.routeTopLevel(["sync", "pair", "ohm://pair?d=abc"])
                == .subcommand("sync", ["pair", "ohm://pair?d=abc"])
        )
    }

    @Test("OhmCLIArgParser extracts --device <name-or-id> from anywhere and flags missing values")
    func extractsDeviceLiveTarget() {
        let (before, restBefore) = OhmCLIArgParser.extractLiveTarget(["--device", "m4mbp", "tabs", "--json"])
        #expect(before == OhmLiveTarget(device: "m4mbp"))
        #expect(!before.isSpecified)
        #expect(restBefore == ["tabs", "--json"])

        let deviceID = UUID().uuidString
        let (after, restAfter) = OhmCLIArgParser.extractLiveTarget([
            "snapshot", "--tab", "1234", "--device", deviceID,
        ])
        #expect(after == OhmLiveTarget(device: deviceID))
        #expect(restAfter == ["snapshot", "--tab", "1234"])

        let (dangling, danglingRest) = OhmCLIArgParser.extractLiveTarget(["--device", "--json", "tabs"])
        #expect(dangling == OhmLiveTarget())
        #expect(OhmCLIArgParser.routeTopLevel(danglingRest) == .missingValue("--device"))
        #expect(
            OhmCLIArgParser.routeTopLevel(OhmCLIArgParser.extractLiveTarget(["tabs", "--device"]).rest)
                == .missingValue("--device"))
    }

    @Test("LocalUnixJSONControlServer enforces requiredNonce and serves OhmServiceManager.callAppControl")
    func controlServerEnforcesNonceAndRoundTrips() throws {
        let tempHome = URL(fileURLWithPath: "/tmp/ohm-ctl-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let service = OhmServiceManager(homeDirectory: tempHome)
        let secret = "test-session-nonce-0123456789abcdef"
        let server = LocalUnixJSONControlServer(
            socketURL: service.appControlSocketURL,
            requiredNonce: secret
        ) { action, rawJSON in
            let params = OhmJSON.parseObject(rawJSON) ?? [:]
            return OhmJSON.string([
                "ok": true,
                "echoAction": action,
                "enabled": (params["enabled"] as? Bool) ?? false,
            ])
        }
        try server.start()
        defer { server.stop() }

        // Missing or wrong nonce must be denied.
        let denied = try service.callAppControl(["action": "host", "enabled": true], nonce: "wrong", timeoutSeconds: 5)
        #expect(denied["ok"] as? Bool == false)

        // Matching nonce succeeds.
        let reply = try service.callAppControl(["action": "host", "enabled": true], nonce: secret, timeoutSeconds: 5)
        #expect(reply["ok"] as? Bool == true)
        #expect(reply["echoAction"] as? String == "host")
        #expect(reply["enabled"] as? Bool == true)

        // Auto-discovers `run/mcp.key` alongside `ohm-app.sock` when no explicit nonce is passed.
        let keyURL = service.appControlSocketURL.deletingLastPathComponent().appendingPathComponent("mcp.key")
        try Data((secret + "\n").utf8).write(to: keyURL, options: .atomic)
        let autoReply = try service.callAppControl(["action": "status"], timeoutSeconds: 5)
        #expect(autoReply["ok"] as? Bool == true)
        #expect(autoReply["echoAction"] as? String == "status")

        let fallbackReply = try service.callAppOrDaemonControl(
            ["action": "status"],
            timeoutSeconds: 5
        )
        #expect(fallbackReply["ok"] as? Bool == true)
        #expect(fallbackReply["echoAction"] as? String == "status")
    }
}
