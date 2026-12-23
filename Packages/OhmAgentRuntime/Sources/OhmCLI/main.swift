import Darwin
import Foundation
import OhmAgentRuntime
import OhmCore
import OhmMemory

@main
struct OhmCLI {
    static func main() async {
        let (target, args) = OhmCLIArgParser.extractLiveTarget(Array(CommandLine.arguments.dropFirst()))
        let route = OhmCLIArgParser.routeTopLevel(
            args,
            liveTargetGiven: target.isSpecified,
            stdinIsTTY: isatty(STDIN_FILENO) == 1
        )
        switch route {
        case .usage, .help(nil):
            print(usageText)
        case .help(let command?):
            print(usage(for: command))
        case .unknownOption(let flag):
            fail("ohm: unknown option '\(flag)'. Run `ohm --help` for usage.", code: 2)
        case .missingValue(let flag):
            fail("ohm: \(flag) requires a value. Run `ohm --help` for usage.", code: 2)
        case .openURL(let url):
            handleOpen(url: url, background: false, target: target)
        case .execPrompt(let execArgs):
            await handleExec(execArgs, target: target)
        case .subcommand(let subcommand, let rest):
            switch subcommand {
            case "guide": handleGuide(rest)
            case "skills": handleSkills(rest)
            case "memory": await handleMemory(rest)
            case "doctor": handleDoctor()
            case "session": await handleSession(rest)
            case "repl": await handleREPL(rest, target: target)
            case "status": handleStatus(rest, target: target)
            case "tabs": handleTabs(rest, target: target)
            case "space": handleSpace(rest, target: target)
            case "open": handleOpenCommand(rest, target: target)
            case "snapshot": handleSnapshot(rest, target: target)
            case "act": handleAct(rest, target: target)
            case "screenshot": handleScreenshot(rest, target: target)
            case "browse": handleBrowse(rest, target: target)
            case "devices": handleDevices(rest, target: target)
            case "sync": handleSync(rest, target: target)
            case "service": handleService(rest)
            case "computer": handleComputer(rest, target: target)
            case "vault": handleVault(rest, target: target)
            case "mcp": handleMCP(target: target)
            case "connect": handleConnect(rest)
            case "exec": await handleExec(rest, target: target)
            default: fail("ohm: unknown command '\(subcommand)'. Run `ohm --help` for usage.", code: 2)
            }
        }
    }

    /// Prints to stderr and exits; 2 for usage mistakes, 1 for everything that failed at runtime.
    private static func fail(_ message: String, code: Int32 = 1) -> Never {
        fputs(message + "\n", stderr)
        exit(code)
    }

    private static let usageText = """
        ohm — Ohm Browser Universal CLI

        USAGE:
          ohm tabs [--json]
          ohm open <url> [--background]
          ohm space [<name|id> [--name <new>] [--symbol <sf-symbol>] [--color indigo|orange|teal|rose]
                    [--pin <url|file>]... [--folder <name>] [--save <url|file>]... [--open <url|file>]...
                    [--chat] [--cwd <folder>] [--message <text>] [--note <text>]
                    [--instructions <text>] [--project-folder <folder>] [--tracker <file>] [--separate]]
          ohm snapshot [--tab <id>] [--all] [--selector <css>] [--ref <ref>] [--json]
          ohm act <ref> <click|fill|type|press|select|hover|focus|scroll|upload> [text] [--tab <id>] [--json]
          ohm repl <js-code>
          ohm browse script [-e <code> | --file <path>] [--close]
          ohm screenshot [--tab <id>] [--annotated] [--format jpeg|png] [--out <path>] [--json]
          ohm devices [list | host --on|--off | pair [<invite-url>] | access <device> tabs|ask | revoke <device> | tabs <device> | open <device> <url> | send <device> <prompt> [--cwd <path>] [--session <id>] | steer <device> <session-id> <prompt> | stop <device> <session-id>] [--json]
          ohm sync [status | host --on|--off | invite | pair <invite-url> [--no-enable] | allow <device> | deny <device> | enable | disable | now [<device>]] [--json]
          ohm service install [--binary <path>] | uninstall | status [--json]
          ohm skills install | list | show <name> | status [--json]
          ohm status [--json]
          ohm exec [--model <m>] [--harness auto|claude|codex|acp|pi]
                   [--effort low|medium|high|max] [--timeout <duration>]
                   [--permission ask|guard|full-access] [--cwd <path>]
                   [--space <name|id>] [--json] [--incognito] <prompt>
          ohm computer apps|windows|tree|click|type|key|open|screenshot
                       [--app <name>] [--bundle-id <id>] [--pid <n>] [--window-id <n>]
                       [--ref <ref>] [--x <n>] [--y <n>] [--text <text>] [--key <key>]
                       [--modifiers command,shift] [--depth <n>] [--max-nodes <n>]
          ohm vault list [--origin <url>] [--json]
          ohm vault fill [--tab <id>] --credential <id> [--json]
          ohm vault totp [--tab <id>] --credential <id> [--json]
          ohm vault passkey [--tab <id>] --credential <id> [--json]
          ohm mcp
          ohm connect [--install|--uninstall claude|codex|cursor|opencode|all]
                      [--scope user|project] [--binary <path>] [--json]
          ohm session list|resume|steer|queue|stop|archive|delete [args]
          ohm memory search|list|show|path [--space <id>] [--json] [--incognito] [args]
          ohm doctor
          ohm guide [repl]

        LIVE OHM APP:
          Auto-discovers your running Ohm socket and local 0600 key file with zero setup.
          Private Space tabs are structurally excluded. Optional overrides: --socket / --nonce
          or OHM_MCP_SOCKET / OHM_MCP_NONCE.
        """

    /// The usage lines for one command, so `ohm session --help` stays in sync with `ohm --help`.
    private static func usage(for command: String) -> String {
        var lines: [String] = []
        var inCommand = false
        for line in usageText.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("ohm ") {
                inCommand = trimmed.hasPrefix("ohm \(command)")
            } else if !line.hasPrefix("         ") {
                inCommand = false
            }
            if inCommand { lines.append(String(line)) }
        }
        return "USAGE:\n" + lines.joined(separator: "\n")
    }

    private static func handleGuide(_ args: [String]) {
        if args.first == "repl" {
            print(
                """
                # Ohm Sandboxed JS REPL (`ohm repl`)
                Persistent JavaScriptCore scope (120s timeout, no Node/network, strictly-jailed ./artifacts/ fs).
                Globals:
                  page                         tabs                        pwd
                  listBrowserTabs()            attachBrowserTab(targetId)  attachActiveBrowserTab()
                  getTabByTargetId(targetId)   openTab(url, bg?)           openBackgroundTab(url)
                  closeTab(tab)                snapshot(page?, opts?)      annotatedScreenshot(page?)
                  withTab(url, async p => …)   withTabs(urls, async (p, url, i) => …)
                                               own background tabs, loaded first and always closed; p adds text(), eval(js)
                  computer(action, opts)       Mac apps outside Ohm, when computer use is on
                  click(ref)                   type(ref, text)             press(ref, key)
                  hover(ref)                   focus(ref)                  scroll(ref, dir?)
                  read()
                  screenshot(annotated?)       memorySearch(query, limit?) skillsList() / skillsShow(name)
                  sleep(ms)                    console.log(...)
                  fs.{mkdir, writeFile, readFile, stat, readdir} (jailed strictly inside ./artifacts/)
                Page methods:
                  page.url()                   page.title()                page.snapshot(opts?)
                  page.read()                  page.screenshot(opts?)      page.annotatedScreenshot()
                  page.goto(url)               page.goBack()               page.goForward()
                  page.reload({ engine? })        page.close()
                  page.click(ref)              page.fill(ref, text)        page.press(ref, key)   page.hover(ref)
                  page.locator(ref).{click(), fill(text), type(text), press(key), selectOption(val), hover(), focus(),
                                     scroll(dir?), upload(content, { fileName?, mimeType? }), textContent(), innerText()}
                  Keys: "Enter", "Tab", "Escape", "ArrowDown ArrowDown", "Shift+Tab"; dir: down|up|top|bottom|pixels
                """)
        } else {
            print(
                """
                # Ohm CLI Guide (`ohm`)
                - Shorthand: `ohm https://example.com` opens a URL; `ohm "Summarize this page"` runs `ohm exec`.
                - `ohm doctor` inspects your login shell, discovery PATH, harnesses (`claude`, `codex`, `agy`, `opencode`, `gemini`), and MCP configs.
                - `ohm space "Interview Prep" --symbol book --pin https://leetcode.com --folder Reading --save notes.pdf --cwd . --note "Check STUDY.md first"` sets up a Space in one step, once the person allows it: its look, pinned (`--pin`), saved (`--save`, in the `--folder` before it) and open tabs of sites or local files, an Ask chat that works in `--cwd` (`--message` starts it), and a memory note for that project, or for the Space without one. `--project-folder` is where its new chats work, `--tracker` the Markdown or text file in it that tracks the work, `--separate` keeps a new Space's sign-ins to itself, and `--instructions` what every chat there follows, which the person always reads first. Asked to set something up in Ohm, run this instead of describing the steps. Run it again to check or add to it: nothing doubles, a page already there moves, and the reply gives each ID and what changed. `ohm space` lists Spaces.
                - `ohm exec` runs tasks through Claude Code, Codex, or ACP harnesses with `--effort`, `--timeout`, `--permission`, and `--space`.
                - `ohm session` manages persisted runs: `list`, `resume`, `steer`, `queue`, `stop`, `archive`, `delete --yes`.
                - `ohm status`, `ohm tabs`, `ohm open <url>`, `ohm snapshot`, `ohm act`, and `ohm screenshot` drive your running Ohm app directly (auto-discovers your local socket and 0600 key).
                - `ohm repl` executes persistent sandboxed Playwright-style JavaScript against Ohm tabs, memory, and jailed `./artifacts/`.
                - `ohm browse script -e 'await withTabs([a, b], p => p.title())'` runs JavaScript in the running Ohm app (or `--file`, or stdin). The result prints as one line of JSON; console output goes to stderr. `--close` closes every tab the script opens.
                - `ohm devices` lists paired Macs and drives remote tabs, pairing, or agent sessions via Ohm or `ohmd` (`list`, `host`, `pair`, `access`, `revoke`, `tabs`, `open`, `send`, `steer`, `stop`).
                - `ohm sync` sets up and runs direct peer sync (Spaces, folders, tabs, archived tabs, history) over LAN and Tailscale with zero iCloud (`status`, `host --on|--off`, `invite`, `pair <invite-url>`, `enable`, `disable`, `now [<device>]`).
                - `ohm computer` uses Mac apps outside Ohm when computer use is on: `apps`, `windows`, `tree`, `click`, `type`, `key`, `open`, `screenshot`.
                - `ohm memory` searches/lists/reads accepted Markdown vault cards (disabled in `--incognito`).
                - `ohm skills` prints pure-Markdown site skills (`youtube`, `github`, `gmail`, `slack`, `notion`, `linear`, `google-docs`, `google-sheets`, `google-search`, `linkedin`, `calendar`, `ohm`). `ohm skills install` adds the Ohm skill to `~/.agents/skills/ohm`, Claude Code, Codex, and Antigravity; `ohm skills status` shows where it stands.
                - `ohm mcp` serves MCP over stdio (NDJSON and Content-Length), answers setup requests even while Ohm is closed, starts Ohm in the background on the first tool call, and reconnects if Ohm restarts.
                - `ohm connect` shows which AI apps are installed and use Ohm; `ohm connect --install claude|codex|cursor|opencode|all` adds Ohm to them (no keys in their config).
                """)
        }
    }

    private static let ohmBundleID = OhmUnixMCPServer.appBundleIdentifier

    /// With a session key, opens through the live socket (which supports background tabs); otherwise asks
    /// Launch Services to hand the URL to Ohm, which also launches Ohm when it is closed. An explicit socket
    /// names one running Ohm, so when it is down the command fails instead of opening the URL somewhere else.
    private static func handleOpen(url: URL, background: Bool, target: OhmLiveTarget) {
        let client = OhmSocketClient(target: target)
        if client.isTargeted {
            do {
                _ = try client.callTool(
                    "browser_open",
                    arguments: [
                        "url": url.absoluteString, "background": background, "returnSnapshot": false,
                    ])
                print("Opened \(url.absoluteString) in Ohm\(background ? " (background tab)" : "").")
                return
            } catch OhmSocketClientError.notRunning where !client.socketIsExplicit {
                // Fall through: Launch Services starts Ohm and opens the URL.
            } catch {
                fail("ohm open: \(error)")
            }
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-b", ohmBundleID, url.absoluteString]
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            fail("ohm open: couldn't run /usr/bin/open (\(error.localizedDescription)).")
        }
        guard process.terminationStatus == 0 else {
            fail("ohm open: couldn't find the Ohm app. Install Ohm, then try again.")
        }
        print("Opened \(url.absoluteString) in Ohm.")
    }

    private static func handleOpenCommand(_ args: [String], target: OhmLiveTarget) {
        let positional = args.filter { $0 != "--background" }
        guard positional.count == 1, let url = OhmCLIArgParser.normalizedOpenURL(positional[0]) else {
            fail("Usage: ohm open <url> [--background]", code: 2)
        }
        handleOpen(url: url, background: args.contains("--background"), target: target)
    }

    private static func handleStatus(_ args: [String], target: OhmLiveTarget) {
        guard args.allSatisfy({ $0 == "--json" }) else { fail("Usage: ohm status [--json]", code: 2) }
        let client = OhmSocketClient(target: target, timeoutSeconds: 5)
        do {
            try client.ping()
        } catch {
            fail("ohm status: \(error)")
        }
        if args.contains("--json") {
            struct Status: Encodable {
                var connected = true
                var socketPath: String
            }
            printJSON(Status(socketPath: client.socketPath))
        } else {
            print("Ohm is running. Terminal tools are connected (\(client.socketPath)).")
        }
    }

    private static func handleTabs(_ args: [String], target: OhmLiveTarget) {
        guard args.allSatisfy({ $0 == "--json" }) else { fail("Usage: ohm tabs [--json]", code: 2) }
        let json: String
        do {
            json = try OhmSocketClient(target: target).callTool("browser_tabs")
        } catch {
            fail("ohm tabs: \(error)")
        }
        if args.contains("--json") {
            print(json)
            return
        }
        let tabs = (try? JSONDecoder().decode([AgentTabSummary].self, from: Data(json.utf8))) ?? []
        if tabs.isEmpty { print("No open tabs.") }
        for tab in tabs {
            let marker = tab.isActive ? "*" : " "
            print("\(marker) \(tab.id.uuidString)  \(tab.title.isEmpty ? "(untitled)" : tab.title)  \(tab.urlString)")
        }
    }

    /// Prints the app's reply, which an agent checks its setup by.
    private static func handleSpace(_ args: [String], target: OhmLiveTarget) {
        let arguments: [String: Any]
        do {
            arguments = try OhmCLIArgParser.parseSpace(args)
        } catch {
            fail("ohm space: \(OhmSocketClient.plainMessage("\(error)"))", code: 2)
        }
        do {
            print(try OhmSocketClient(target: target).callTool("browser_spaces", arguments: arguments))
        } catch {
            fail("ohm space: \(error)")
        }
    }

    /// The Space named `space` and what an agent working there is told, as the running app holds it. A Space that is
    /// locked, gone or one of several by that name is refused, never guessed.
    private static func openSpace(_ space: String, from live: OhmSocketClient) throws -> (id: UUID, context: String?) {
        struct Held: Decodable {
            let instructions: String?
            let projectFolder: String?
            let tracker: String?
            let keeps: [String]?
        }
        let open = try JSONDecoder().decode(
            [AgentSpaceSummary].self, from: Data(live.callTool("browser_spaces").utf8)
        ).filter { $0.id == UUID(uuidString: space) || $0.name.localizedCaseInsensitiveCompare(space) == .orderedSame }
        guard open.count == 1 else {
            throw AgentSessionRegistryError.invalidInput(
                open.isEmpty
                    ? "No open Space is named “\(space)”. It may be locked."
                    : "Several Spaces are named “\(space)”. Pass an ID.")
        }
        let held = try JSONDecoder().decode(
            Held.self,
            from: Data(live.callTool("browser_spaces", arguments: ["space": open[0].id.uuidString]).utf8))
        return (
            open[0].id,
            SpaceFolder.agentContext(
                instructions: held.instructions ?? "",
                folder: held.projectFolder.map { SpaceFolder(path: $0, note: held.tracker) }, pages: held.keeps ?? [])
        )
    }

    private static func handleSnapshot(_ args: [String], target: OhmLiveTarget) {
        let usage = "Usage: ohm snapshot [--tab <id>] [--all] [--selector <css>] [--ref <ref>] [--json]"
        var arguments: [String: Any] = ["interactiveOnly": true]
        var asJSON = false
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--tab" where i + 1 < args.count:
                arguments["tabID"] = args[i + 1]
                i += 2
            case "--selector" where i + 1 < args.count:
                arguments["selector"] = args[i + 1]
                i += 2
            case "--ref" where i + 1 < args.count:
                arguments["ref"] = args[i + 1]
                i += 2
            case "--all":
                arguments["interactiveOnly"] = false
                i += 1
            case "--json":
                asJSON = true
                i += 1
            default:
                fail(usage, code: 2)
            }
        }
        do {
            let json = try OhmSocketClient(target: target).callTool("browser_snapshot", arguments: arguments)
            if asJSON {
                print(json)
                return
            }
            if let snap = try? JSONDecoder().decode(AgentSnapshotResult.self, from: Data(json.utf8)) {
                print("# \(snap.title) (\(snap.url)) [refs: \(snap.refsCount)]")
                print(snap.tree)
            } else {
                print(json)
            }
        } catch {
            fail("ohm snapshot: \(error)")
        }
    }

    private static func handleAct(_ args: [String], target: OhmLiveTarget) {
        let usage =
            "Usage: ohm act <ref> <click|fill|type|press|select|hover|focus|scroll|upload> [text] [--tab <id>] [--json]"
        var positional: [String] = []
        var tabID: String?
        var asJSON = false
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--tab" where i + 1 < args.count:
                tabID = args[i + 1]
                i += 2
            case "--json":
                asJSON = true
                i += 1
            default:
                positional.append(args[i])
                i += 1
            }
        }
        guard positional.count >= 2 else { fail(usage, code: 2) }
        var arguments: [String: Any] = [
            "ref": positional[0],
            "action": positional[1],
            "returnSnapshot": true,
        ]
        if positional.count > 2 {
            arguments["text"] = positional.dropFirst(2).joined(separator: " ")
        }
        if let tabID { arguments["tabID"] = tabID }
        do {
            let reply = try OhmSocketClient(target: target).callTool("browser_act", arguments: arguments)
            let obj = OhmJSON.parseObject(reply)
            let ok = (obj?["ok"] as? Bool) ?? true
            if asJSON {
                print(reply)
                if !ok { exit(1) }
                return
            }
            if !ok {
                let reason = (obj?["error"] as? String) ?? (obj?["message"] as? String) ?? reply
                fail("ohm act: \(reason)")
            }
            if let obj {
                let diff = (obj["diff"] as? String) ?? ""
                let tree = (obj["tree"] as? String) ?? ""
                let title = (obj["title"] as? String) ?? ""
                let url = (obj["url"] as? String) ?? ""
                if !title.isEmpty || !url.isEmpty { print("# \(title) (\(url))") }
                if !diff.isEmpty { print(diff) } else if !tree.isEmpty { print(tree) } else { print(reply) }
            } else {
                print(reply)
            }
        } catch {
            fail("ohm act: \(error)")
        }
    }

    private static func handleScreenshot(_ args: [String], target: OhmLiveTarget) {
        let usage = "Usage: ohm screenshot [--tab <id>] [--annotated] [--format jpeg|png] [--out <path>] [--json]"
        var arguments: [String: Any] = ["annotated": false, "format": "png"]
        var outPath: String?
        var asJSON = false
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--tab" where i + 1 < args.count:
                arguments["tabID"] = args[i + 1]
                i += 2
            case "--format" where i + 1 < args.count:
                arguments["format"] = args[i + 1].lowercased()
                i += 2
            case "--out" where i + 1 < args.count:
                outPath = args[i + 1]
                i += 2
            case "--annotated":
                arguments["annotated"] = true
                i += 1
            case "--json":
                asJSON = true
                i += 1
            default:
                fail(usage, code: 2)
            }
        }
        do {
            let reply = try OhmSocketClient(target: target).callTool("browser_screenshot", arguments: arguments)
            guard let obj = OhmJSON.parseObject(reply) else {
                print(reply)
                return
            }
            let isPNG = obj["base64PNG"] is String
            let b64 = (obj["base64PNG"] as? String) ?? (obj["base64JPEG"] as? String)
            guard let b64, let data = Data(base64Encoded: b64) else {
                print(reply)
                return
            }
            let ext = isPNG ? "png" : "jpg"
            let destination =
                outPath
                ?? FileManager.default.temporaryDirectory
                .appendingPathComponent("ohm-screenshot-\(UUID().uuidString.prefix(8)).\(ext)").path
            try data.write(to: URL(fileURLWithPath: destination), options: .atomic)
            chmod(destination, 0o600)
            if asJSON {
                print(
                    OhmJSONPretty.string([
                        "path": destination,
                        "byteCount": data.count,
                        "mimeType": isPNG ? "image/png" : "image/jpeg",
                        "tabID": (obj["tabID"] as? String) ?? "",
                    ]))
            } else {
                print(destination)
            }
        } catch {
            fail("ohm screenshot: \(error)")
        }
    }

    private static func handleDevices(_ args: [String], target: OhmLiveTarget) {
        let asJSON = args.contains("--json")
        let filtered = args.filter { $0 != "--json" }
        let action = filtered.first ?? "list"
        let rest = Array(filtered.dropFirst())

        if action == "list" {
            let base =
                FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                    "Library/Application Support", isDirectory: true)
            let pairedURL = base.appendingPathComponent("Ohm/DeviceLink/paired.json")
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let devices =
                (try? Data(contentsOf: pairedURL)).flatMap { try? decoder.decode([LinkedDevice].self, from: $0) } ?? []
            if asJSON {
                printJSON(devices)
                return
            }
            if devices.isEmpty {
                print("No linked devices. Pair a Mac or iPhone in Ohm Settings -> Devices (or run `ohm devices pair`).")
                return
            }
            for device in devices {
                let scope = device.grantedScope >= .approve ? "ask+tabs" : "tabs-only"
                let route = device.routes.first?.endpoint ?? "bonjour"
                print("\(device.id.uuidString)\t\(device.name)\t\(device.kind.rawValue)\t\(scope)\t\(route)")
            }
            return
        }

        let service = OhmServiceManager()
        do {
            switch action {
            case "host":
                let enabled: Bool
                if rest.contains("--on") {
                    enabled = true
                } else if rest.contains("--off") {
                    enabled = false
                } else {
                    fail("Usage: ohm devices host --on | --off [--json]", code: 2)
                }
                let reply = try service.callAppControl(["action": "host", "enabled": enabled], nonce: target.nonce)
                guard reply["ok"] as? Bool == true else {
                    fail("ohm devices host: \((reply["error"] as? String) ?? "failed")")
                }
                if asJSON {
                    print(OhmJSONPretty.string(reply))
                } else {
                    let isOn = reply["isHosting"] as? Bool ?? enabled
                    var summary = "Device Link hosting is \(isOn ? "on" : "off")."
                    if isOn, let ts = (reply["tailscaleDNS"] as? String) ?? (reply["tailscaleIPv4"] as? String) {
                        let port = (reply["listeningPort"] as? Int).map { ":\($0)" } ?? ""
                        summary += " Tailscale: \(ts)\(port)."
                    }
                    print(summary)
                }
            case "pair":
                if let inviteURL = rest.first {
                    let reply = try service.callAppControl(["action": "pair", "url": inviteURL], nonce: target.nonce)
                    guard reply["ok"] as? Bool == true else {
                        fail("ohm devices pair: \((reply["error"] as? String) ?? "failed")")
                    }
                    if asJSON {
                        print(OhmJSONPretty.string(reply))
                    } else if let device = reply["device"] as? [String: Any], let name = device["name"] as? String {
                        let route = (device["activeRoute"] as? String).map { " via \($0)" } ?? ""
                        print("Paired with \(name)\(route).")
                    } else {
                        print("Paired.")
                    }
                } else {
                    let reply = try service.callAppOrDaemonControl(
                        ["action": "pair", "autoHost": true], nonce: target.nonce)
                    guard reply["ok"] as? Bool == true else {
                        fail("ohm devices pair: \((reply["error"] as? String) ?? "failed")")
                    }
                    if asJSON {
                        print(OhmJSONPretty.string(reply))
                    } else {
                        if let url = reply["url"] as? String, !url.isEmpty { print("Invite link:  \(url)") }
                        if let ts = (reply["tailscaleDNS"] as? String) ?? (reply["tailscaleIPv4"] as? String) {
                            let port = (reply["listeningPort"] as? Int).map { ":\($0)" } ?? ""
                            print("Tailscale:    \(ts)\(port)")
                        }
                    }
                }
            case "access":
                guard rest.count >= 2 else { fail("Usage: ohm devices access <device> tabs|ask [--json]", code: 2) }
                let reply = try service.callAppControl(
                    ["action": "access", "device": rest[0], "access": rest[1]], nonce: target.nonce)
                guard reply["ok"] as? Bool == true else {
                    fail("ohm devices access: \((reply["error"] as? String) ?? "failed")")
                }
                if asJSON {
                    print(OhmJSONPretty.string(reply))
                } else {
                    print("Updated access for \(rest[0]) to \(rest[1]).")
                }
            case "revoke":
                guard let device = rest.first else { fail("Usage: ohm devices revoke <device> [--json]", code: 2) }
                let reply = try service.callAppControl(["action": "revoke", "device": device], nonce: target.nonce)
                guard reply["ok"] as? Bool == true else {
                    fail("ohm devices revoke: \((reply["error"] as? String) ?? "failed")")
                }
                if asJSON {
                    print(OhmJSONPretty.string(reply))
                } else {
                    print("Revoked \(device).")
                }
            case "tabs":
                guard let device = rest.first else { fail("Usage: ohm devices tabs <device> [--json]", code: 2) }
                let reply = try service.callAppOrDaemonControl(
                    ["action": "tabs", "device": device], nonce: target.nonce)
                guard reply["ok"] as? Bool == true else {
                    fail("ohm devices tabs: \((reply["error"] as? String) ?? "failed")")
                }
                print(OhmJSONPretty.string(reply))
            case "open":
                guard rest.count >= 2 else { fail("Usage: ohm devices open <device> <url>", code: 2) }
                let reply = try service.callAppOrDaemonControl(
                    ["action": "open", "device": rest[0], "url": rest[1]], nonce: target.nonce)
                guard reply["ok"] as? Bool == true else {
                    fail("ohm devices open: \((reply["error"] as? String) ?? "failed")")
                }
                print("Sent \(rest[1]) to \(rest[0]).")
            case "stop":
                guard rest.count >= 2 else { fail("Usage: ohm devices stop <device> <session-id>", code: 2) }
                guard UUID(uuidString: rest[1]) != nil else {
                    fail("ohm devices stop: invalid session ID '\(rest[1])'", code: 2)
                }
                let reply = try service.callControl(["action": "stop", "device": rest[0], "sessionID": rest[1]])
                guard reply["ok"] as? Bool == true else {
                    fail("ohm devices stop: \((reply["error"] as? String) ?? "failed")")
                }
                print("Stopped session \(rest[1]) on \(rest[0]).")
            case "send", "steer":
                var positional: [String] = []
                var cwd: String?
                var sessionID: String?
                var i = 0
                while i < rest.count {
                    switch rest[i] {
                    case "--cwd" where i + 1 < rest.count:
                        cwd = rest[i + 1]
                        i += 2
                    case "--session" where i + 1 < rest.count:
                        sessionID = rest[i + 1]
                        i += 2
                    default:
                        positional.append(rest[i])
                        i += 1
                    }
                }
                let device: String
                let prompt: String
                if action == "steer" {
                    guard positional.count >= 3 else {
                        fail("Usage: ohm devices steer <device> <session-id> <prompt>", code: 2)
                    }
                    device = positional[0]
                    sessionID = positional[1]
                    prompt = positional.dropFirst(2).joined(separator: " ")
                } else {
                    guard positional.count >= 2 else {
                        fail("Usage: ohm devices send <device> <prompt> [--cwd <path>] [--session <id>]", code: 2)
                    }
                    device = positional[0]
                    prompt = positional.dropFirst().joined(separator: " ")
                }
                if let sessionID, UUID(uuidString: sessionID) == nil {
                    fail("ohm devices \(action): invalid session ID '\(sessionID)'", code: 2)
                }
                var payload: [String: Any] = ["action": action, "device": device, "prompt": prompt]
                if let cwd { payload["cwd"] = cwd }
                if let sessionID { payload["sessionID"] = sessionID }
                let reply = try service.callControl(payload)
                guard reply["ok"] as? Bool == true else {
                    fail("ohm devices \(action): \((reply["error"] as? String) ?? "failed")")
                }
                print(OhmJSONPretty.string(reply))
            default:
                fail(
                    "Usage: ohm devices list | host --on|--off | pair [<invite-url>] | access <device> tabs|ask | revoke <device> | tabs <device> | open <device> <url> | send <device> <prompt> | steer <device> <session-id> <prompt> | stop <device> <session-id>",
                    code: 2)
            }
        } catch {
            fail("ohm devices: \(error)")
        }
    }

    private static func handleSync(_ args: [String], target: OhmLiveTarget) {
        let syncUsage =
            "Usage: ohm sync status | host --on|--off | invite | pair <invite-url> [--no-enable] | allow <device> | deny <device> | enable | disable | now [<device>] [--json]"
        let asJSON = args.contains("--json")
        let filtered = args.filter { $0 != "--json" }
        let action = filtered.first ?? "status"
        let rest = Array(filtered.dropFirst())
        let service = OhmServiceManager()

        do {
            switch action {
            case "status":
                let reply = try service.callAppControl(["action": "status"], nonce: target.nonce)
                guard reply["ok"] as? Bool == true else {
                    fail("ohm sync status: \((reply["error"] as? String) ?? "failed")")
                }
                if asJSON {
                    print(OhmJSONPretty.string(reply))
                    return
                }
                let host = (reply["host"] as? String) ?? "This Mac"
                let hosting = (reply["isHosting"] as? Bool) == true ? "on" : "off"
                let peerSync = (reply["peerSyncEnabled"] as? Bool) == true ? "on" : "off"
                let port = (reply["listeningPort"] as? Int).map { ":\($0)" } ?? ""
                print("Host:      \(host) (hosting: \(hosting), peer sync: \(peerSync))")
                if let dns = reply["tailscaleDNS"] as? String {
                    print("Tailscale: \(dns)\(port)")
                } else if let ip = reply["tailscaleIPv4"] as? String {
                    print("Tailscale: \(ip)\(port)")
                } else {
                    print("Tailscale: not detected")
                }
                let paired = (reply["paired"] as? [[String: Any]]) ?? []
                if paired.isEmpty {
                    print("Peers:     none")
                } else {
                    print("Peers:")
                    for peer in paired {
                        let name = (peer["name"] as? String) ?? "?"
                        let id = (peer["id"] as? String) ?? ""
                        let online = (peer["isReachable"] as? Bool) == true ? "online" : "offline"
                        let syncFlag = (peer["syncGranted"] as? Bool) == true ? "sync=on" : "sync=off"
                        let route = (peer["activeRoute"] as? String).map { " (\($0))" } ?? ""
                        print("  - \(name)\t\(id)\t\(online)\t\(syncFlag)\(route)")
                    }
                }
                if let last = reply["lastSync"] as? [String: Any],
                    let peerName = last["peerName"] as? String
                {
                    let pulled = (last["pulled"] as? Int) ?? 0
                    let pushed = (last["pushed"] as? Int) ?? 0
                    let skipped = (last["skippedLocked"] as? Int) ?? 0
                    print("Last sync: \(peerName) (pulled \(pulled), pushed \(pushed), skippedLocked \(skipped))")
                }

            case "host":
                let enabled: Bool
                if rest.contains("--on") {
                    enabled = true
                } else if rest.contains("--off") {
                    enabled = false
                } else {
                    fail("Usage: ohm sync host --on | --off [--json]", code: 2)
                }
                let reply = try service.callAppControl(
                    [
                        "action": "host",
                        "enabled": enabled,
                        "peerSync": enabled,
                    ],
                    nonce: target.nonce
                )
                guard reply["ok"] as? Bool == true else {
                    fail("ohm sync host: \((reply["error"] as? String) ?? "failed")")
                }
                if asJSON {
                    print(OhmJSONPretty.string(reply))
                } else {
                    var msg = "Hosting and Direct Sync turned \(enabled ? "on" : "off")."
                    if enabled, let ts = (reply["tailscaleDNS"] as? String) ?? (reply["tailscaleIPv4"] as? String) {
                        let port = (reply["listeningPort"] as? Int).map { ":\($0)" } ?? ""
                        msg += " Tailscale: \(ts)\(port)."
                    }
                    print(msg)
                }

            case "invite":
                let reply = try service.callAppControl(
                    [
                        "action": "pair",
                        "autoHost": true,
                        "enableSync": true,
                    ],
                    nonce: target.nonce
                )
                guard reply["ok"] as? Bool == true else {
                    fail("ohm sync invite: \((reply["error"] as? String) ?? "failed")")
                }
                if asJSON {
                    print(OhmJSONPretty.string(reply))
                } else {
                    if let url = reply["url"] as? String { print("Invite link:  \(url)") }
                    if let ts = (reply["tailscaleDNS"] as? String) ?? (reply["tailscaleIPv4"] as? String) {
                        let port = (reply["listeningPort"] as? Int).map { ":\($0)" } ?? ""
                        print("Tailscale:    \(ts)\(port)")
                    }
                }

            case "pair":
                let enableSync = !rest.contains("--no-enable")
                let positional = rest.filter { $0 != "--no-enable" }
                guard let inviteURL = positional.first else {
                    fail("Usage: ohm sync pair <invite-url> [--no-enable] [--json]", code: 2)
                }
                let reply = try service.callAppControl(
                    [
                        "action": "pair",
                        "url": inviteURL,
                        "enableSync": enableSync,
                    ],
                    nonce: target.nonce,
                    timeoutSeconds: 60
                )
                guard reply["ok"] as? Bool == true else {
                    fail("ohm sync pair: \((reply["error"] as? String) ?? "failed")")
                }
                if asJSON {
                    print(OhmJSONPretty.string(reply))
                } else if let device = reply["device"] as? [String: Any], let name = device["name"] as? String {
                    let route = (device["activeRoute"] as? String).map { " via \($0)" } ?? ""
                    let syncNote = enableSync ? " (Direct Sync enabled)" : ""
                    print("Paired with \(name)\(route)\(syncNote).")
                } else {
                    print("Paired.")
                }

            case "allow", "deny":
                guard let device = rest.first else {
                    fail("Usage: ohm sync \(action) <device> [--json]", code: 2)
                }
                let enabled = action == "allow"
                let reply = try service.callAppControl(
                    ["action": "sync-grant", "device": device, "enabled": enabled],
                    nonce: target.nonce
                )
                guard reply["ok"] as? Bool == true else {
                    fail("ohm sync \(action): \((reply["error"] as? String) ?? "failed")")
                }
                if asJSON {
                    print(OhmJSONPretty.string(reply))
                } else {
                    print("Direct Sync \(enabled ? "allowed" : "denied") for \(device).")
                }

            case "enable", "disable":
                let enabled = action == "enable"
                let reply = try service.callAppControl(
                    ["action": "sync-enable", "enabled": enabled],
                    nonce: target.nonce
                )
                guard reply["ok"] as? Bool == true else {
                    fail("ohm sync \(action): \((reply["error"] as? String) ?? "failed")")
                }
                if asJSON {
                    print(OhmJSONPretty.string(reply))
                } else {
                    print("Direct Sync \(enabled ? "enabled" : "disabled").")
                }

            case "now":
                var payload: [String: Any] = ["action": "sync-now"]
                if let device = rest.first {
                    payload["device"] = device
                }
                let reply = try service.callAppControl(payload, nonce: target.nonce, timeoutSeconds: 90)
                guard reply["ok"] as? Bool == true else {
                    fail("ohm sync now: \((reply["error"] as? String) ?? "failed")")
                }
                if asJSON {
                    print(OhmJSONPretty.string(reply))
                } else if reply["busy"] as? Bool == true {
                    print("Sync already in progress; queued another pass.")
                } else {
                    let summaries = (reply["summaries"] as? [[String: Any]]) ?? []
                    if summaries.isEmpty {
                        print("No sync-approved Macs to sync.")
                    } else {
                        for s in summaries {
                            let name = (s["peerName"] as? String) ?? "?"
                            let route = (s["routeKind"] as? String).map { " via \($0)" } ?? ""
                            let pulled = (s["pulled"] as? Int) ?? 0
                            let pushed = (s["pushed"] as? Int) ?? 0
                            let skipped = (s["skippedLocked"] as? Int) ?? 0
                            print("\(name)\(route): pulled \(pulled), pushed \(pushed), skippedProtected \(skipped)")
                        }
                    }
                }

            default:
                fail(syncUsage, code: 2)
            }
        } catch {
            fail("ohm sync: \(error)")
        }
    }

    private static func handleService(_ args: [String]) {
        let usage = "Usage: ohm service install [--binary <path>] | uninstall | status [--json]"
        guard let action = args.first else { fail(usage, code: 2) }
        let rest = Array(args.dropFirst())
        let manager = OhmServiceManager()
        do {
            switch action {
            case "install":
                var explicitBinary: String?
                if let idx = rest.firstIndex(of: "--binary"), idx + 1 < rest.count {
                    explicitBinary = rest[idx + 1]
                }
                guard let binary = OhmServiceManager.resolveDaemonBinary(explicit: explicitBinary) else {
                    fail(
                        "ohm service install: couldn't find the `ohmd` binary. Build or install Ohm first, or pass --binary <path>."
                    )
                }
                let status = try manager.install(binaryPath: binary, load: true)
                print("Installed \(status.label) (\(tildePath(status.plistPath))) -> \(binary)")
                print(
                    status.isRunning ? "Status: running\(status.pid.map { " (pid \($0))" } ?? "")" : "Status: installed"
                )
            case "uninstall":
                let removed = try manager.uninstall(unload: true)
                print(
                    removed
                        ? "Uninstalled \(OhmServiceManager.label)." : "\(OhmServiceManager.label) was not installed.")
            case "status":
                let status = manager.status(checkLaunchctl: true)
                if rest.contains("--json") {
                    printJSON(status)
                } else {
                    let state =
                        status.isRunning
                        ? "running\(status.pid.map { " (pid \($0))" } ?? "")"
                        : (status.isInstalled ? "installed (stopped)" : "not installed")
                    print("ohmd (\(status.label)): \(state)")
                    if let binary = status.binaryPath { print("Binary: \(binary)") }
                    print("Plist:  \(tildePath(status.plistPath))")
                }
            default:
                fail(usage, code: 2)
            }
        } catch {
            fail("ohm service: \(error.localizedDescription)")
        }
    }

    private static func handleSkills(_ args: [String]) {
        let command: OhmCLISkillsCommand
        do {
            command = try OhmCLIArgParser.parseSkills(args)
        } catch {
            fail("\(error)", code: 2)
        }
        switch command {
        case .list:
            for skill in SkillsCatalog.list() {
                print("\(skill.name)\t\(skill.domain)\t\(skill.summary)")
            }
        case .show(let name):
            guard let skill = SkillsCatalog.show(name: name) else {
                fail("ohm skills: no skill named '\(name)'. Run `ohm skills list` to see them.")
            }
            print(skill.markdown)
        case .installAuto:
            do {
                printSkillStatuses(try ExternalAgentSetup.installSkillsAuto())
            } catch {
                fail("ohm skills: \(error.localizedDescription)")
            }
        case .status(let asJSON):
            let statuses = ExternalAgentSetup.skillsStatus()
            if asJSON { printJSON(statuses) } else { printSkillStatuses(statuses) }
        }
    }

    private static func printSkillStatuses(_ statuses: [ManagedSkillTargetStatus]) {
        for status in statuses {
            let detail =
                switch status.state {
                case .installed: "installed"
                case .stale: "out of date; run `ohm skills install`"
                case .edited: "you edited it, so Ohm leaves it alone"
                case .foreign: "something else is there, so Ohm leaves it alone"
                case .removedByUser: "you removed it, so Ohm won't add it again"
                case .notInstalled: "not installed; run `ohm skills install`"
                case .agentNotDetected: "\(status.agentName) isn't installed"
                }
            print("\(status.agentName)\t\(tildePath(status.destinationPath))\t\(detail)")
        }
    }

    /// Always runs in the live app: a script drives real tabs, which the local sandbox of `ohm repl` doesn't have.
    private static func handleBrowse(_ args: [String], target: OhmLiveTarget) {
        let script: OhmCLIBrowseScript
        do {
            script = try OhmCLIArgParser.parseBrowse(args)
        } catch {
            fail("\(error)", code: 2)
        }
        let code: String
        switch script.source {
        case .code(let inline):
            code = inline
        case .file(let path):
            do {
                code = try String(contentsOfFile: path, encoding: .utf8)
            } catch {
                fail("ohm browse: couldn't read \(path) (\(error.localizedDescription)).")
            }
        case .stdin:
            guard isatty(STDIN_FILENO) == 0 else {
                fail("ohm browse: pass a script with -e or --file, or pipe one in.", code: 2)
            }
            code = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
        }
        guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            fail("ohm browse: the script is empty.", code: 2)
        }
        do {
            let reply = try OhmSocketClient(target: target).callTool(
                "browser_repl", arguments: ["code": script.wrapped(code)])
            let (logs, valueJSON) = OhmCLIBrowseScript.splitReply(reply)
            if let logs { fputs(logs + "\n", stderr) }
            print(valueJSON)
        } catch {
            fail("ohm browse: \(error)")
        }
    }

    private static func handleComputer(_ args: [String], target: OhmLiveTarget) {
        let command: OhmCLIComputerCommand
        do {
            command = try OhmCLIArgParser.parseComputer(args)
        } catch {
            fail("ohm computer: \(OhmSocketClient.plainMessage("\(error)"))", code: 2)
        }
        do {
            let reply = try OhmSocketClient(target: target).callTool("computer", arguments: command.toolArguments)
            if command.action == .screenshot, let path = OhmJSON.parseObject(reply)?["path"] as? String {
                print(path)
            } else {
                print(reply)
            }
        } catch {
            fail("ohm computer: \(error)")
        }
    }

    private static func handleVault(_ args: [String], target: OhmLiveTarget) {
        let command: OhmCLIVaultCommand
        do {
            command = try OhmCLIArgParser.parseVault(args)
        } catch {
            fail("ohm vault: \(OhmSocketClient.plainMessage("\(error)"))", code: 2)
        }
        do {
            let reply = try OhmSocketClient(target: target).callTool(command.toolName, arguments: command.toolArguments)
            if command.asJSON {
                print(reply)
                return
            }
            if case .list = command,
                let data = reply.data(using: .utf8),
                let items = try? JSONDecoder().decode([VaultCredentialSummary].self, from: data)
            {
                if items.isEmpty {
                    print("No matching credentials in Ohm Vault.")
                } else {
                    for item in items {
                        var kinds: [String] = []
                        if item.hasPassword { kinds.append("password") }
                        if item.hasTOTP { kinds.append("totp") }
                        if item.hasPasskey { kinds.append("passkey") }
                        let site = item.rpId ?? item.origin
                        print(
                            "\(item.id.uuidString)\t\(site)\t\(item.username)\t[\(kinds.joined(separator: ","))]\tpolicy=\(item.policy.rawValue)"
                        )
                    }
                }
                return
            }
            print(reply)
        } catch {
            fail("ohm vault: \(error)")
        }
    }

    private static func handleMemory(_ args: [String]) async {
        let memoryUsage =
            "Usage: ohm memory search <query> | list | show <file-or-id> | path [--space <id>] [--json] [--incognito]"
        guard let action = args.first else { fail(memoryUsage, code: 2) }
        var isPrivate = false
        var asJSON = false
        var spaceID: String?
        var positional: [String] = []
        let rest = Array(args.dropFirst())
        var i = 0
        while i < rest.count {
            switch rest[i] {
            case "--incognito":
                isPrivate = true
                i += 1
            case "--json":
                asJSON = true
                i += 1
            case "--space":
                guard i + 1 < rest.count else { fail("ohm memory: --space requires a value.", code: 2) }
                spaceID = rest[i + 1]
                i += 2
            default:
                positional.append(rest[i])
                i += 1
            }
        }

        let root = MemoryVault.defaultRootDirectory
        if action == "path" {
            print(root.path)
            return
        }

        let index = MemorySearchIndex(databaseURL: root.appendingPathComponent(".index/memory-fts5.sqlite"))
        let vault = MemoryVault(rootDirectory: root, searchIndex: index)
        let context = MemoryAccessContext(spaceID: spaceID, isPrivateSpace: isPrivate)

        do {
            switch action {
            case "list":
                if !isPrivate {
                    _ = try? await vault.refreshIndex(context: context)
                }
                let now = Date()
                let notes = try await vault.noteSummaries(context: context)
                    .filter { $0.isDeliverableApproved(at: now) }
                    .map(\.relativePath)
                let legacy = try await vault.listFiles(isPrivateSpace: isPrivate)
                let files = notes + legacy
                if asJSON {
                    printJSON(files)
                } else {
                    for file in files { print(file) }
                }
            case "show":
                guard let target = positional.first else { fail("Usage: ohm memory show <file-or-id>", code: 2) }
                if isPrivate {
                    fail("ohm memory: memory is off with --incognito.")
                }
                _ = try? await vault.refreshIndex(context: context)
                let text: String?
                if let notePath = MemoryNotePath(relativePath: target) {
                    text = try await vault.readApprovedNote(at: notePath.relativePath, context: context)
                        .map { String(decoding: $0.data, as: UTF8.self) }
                } else if let canonical = try? MemoryVault.canonicalizeRelativePath(target) {
                    text = try await vault.readFile(relativePath: canonical, isPrivateSpace: false)
                } else {
                    text = try await vault.readApprovedNote(blockID: target, context: context)
                        .map { String(decoding: $0.data, as: UTF8.self) }
                }
                guard let text else {
                    fail("ohm memory: no memory note '\(target)'. Run `ohm memory list` to see them.")
                }
                print(text)
            case "search":
                let query = positional.joined(separator: " ")
                guard !query.isEmpty else { fail("Usage: ohm memory search <query>", code: 2) }
                if !isPrivate {
                    _ = try? await vault.refreshIndex(context: context)
                }
                let hits = try await vault.searchWithLegacyFallback(query: query, context: context)
                if asJSON {
                    printJSON(hits)
                } else {
                    for hit in hits {
                        print("[\(hit.relativePath) ^\(hit.blockID)] \(hit.snippet)")
                    }
                }
            default:
                fail(memoryUsage, code: 2)
            }
        } catch {
            fail("ohm memory: \(error)")
        }
    }

    private static func handleDoctor() {
        let report = HarnessDiscovery.scan(checkAuth: true)
        print("Ohm Metaharness Doctor")
        print("Login Shell: \(report.loginShell)")
        print("Discovery PATH entries: \(report.discoveryPATH.count)")
        print("Harnesses:")
        if report.harnesses.isEmpty {
            print("  (none found)")
        } else {
            for h in report.harnesses {
                print(
                    "  - \(h.displayName) (\(h.name)): \(h.executablePath) [kind: \(h.harnessKind.rawValue), auth: \(h.authStatus.rawValue)]"
                )
            }
        }
    }

    private static func handleSession(_ args: [String]) async {
        guard let action = args.first else {
            fail(
                "Usage: ohm session list | resume <id> [prompt] | steer <id> <instruction> | queue <id> <instruction> | stop <id> | archive <id> | delete <id> --yes",
                code: 2)
        }
        let rest = Array(args.dropFirst())
        let sessionsDir = AgentSessionRegistry.defaultDirectoryURL
        let registry = AgentSessionRegistry(directoryURL: sessionsDir)

        /// A missing id is a usage mistake (exit 2); an id that matches nothing is a lookup failure (exit 1).
        func sessionID(_ rawID: String?, usage: String) async -> UUID {
            guard let rawID else { fail("Usage: ohm session \(usage)", code: 2) }
            guard let id = await registry.resolveSessionID(rawID) else {
                fail("ohm session: no session matches '\(rawID)'. Run `ohm session list --all` to see them.")
            }
            return id
        }

        do {
            switch action {
            case "list":
                let includeArchived = rest.contains("--all")
                let asJSON = rest.contains("--json")
                let sessions = await registry.listSessions(includeArchived: includeArchived)
                if asJSON {
                    printJSON(sessions)
                } else if sessions.isEmpty {
                    let pidFiles =
                        (try? FileManager.default.contentsOfDirectory(at: sessionsDir, includingPropertiesForKeys: nil))?
                        .filter { $0.pathExtension == "pid" } ?? []
                    if pidFiles.isEmpty {
                        print("No sessions.")
                    } else {
                        for f in pidFiles {
                            print(f.deletingPathExtension().lastPathComponent)
                        }
                    }
                } else {
                    for s in sessions {
                        print("\(s.id.uuidString)\t\(s.status.rawValue)\t\(s.harnessName)\t\(s.title)")
                    }
                }

            case "resume":
                let id = await sessionID(rest.first, usage: "resume <id> [prompt]")
                let prompt = rest.dropFirst().joined(separator: " ")
                let updated = try await registry.resume(id: id, prompt: prompt.isEmpty ? nil : prompt)
                print("Resumed session \(updated.id.uuidString) [status: \(updated.status.rawValue)]")

            case "steer", "queue":
                let usage = "\(action) <id> <instruction>"
                let instruction = rest.dropFirst().joined(separator: " ")
                guard !instruction.isEmpty else { fail("Usage: ohm session \(usage)", code: 2) }
                let id = await sessionID(rest.first, usage: usage)
                if action == "steer" {
                    let updated = try await registry.steer(id: id, instruction: instruction)
                    print(
                        "Queued steering instruction for \(updated.id.uuidString) (pending: \(updated.steeringInstructions.count))"
                    )
                } else {
                    let updated = try await registry.queue(id: id, prompt: instruction)
                    print("Queued prompt for \(updated.id.uuidString) (queued: \(updated.queuedPrompts.count))")
                }

            case "stop":
                guard let rawID = rest.first else { fail("Usage: ohm session stop <id>", code: 2) }
                let pidFile = sessionsDir.appendingPathComponent("\(rawID).pid")
                var stoppedLegacyPID = false
                if let raw = try? String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(
                    in: .whitespacesAndNewlines),
                    let pid = pid_t(raw), pid > 0
                {
                    _ = kill(-pid, SIGTERM)
                    try? FileManager.default.removeItem(at: pidFile)
                    stoppedLegacyPID = true
                }
                if let id = await registry.resolveSessionID(rawID),
                    let updated = try? await registry.stop(id: id)
                {
                    print("Stopped session \(updated.id.uuidString)")
                } else if stoppedLegacyPID {
                    print("Stopped session \(rawID)")
                } else {
                    fail("ohm session: no session matches '\(rawID)'. Run `ohm session list --all` to see them.")
                }

            case "archive":
                let id = await sessionID(rest.first, usage: "archive <id>")
                let updated = try await registry.archive(id: id)
                print("Archived session \(updated.id.uuidString)")

            case "delete":
                guard rest.contains("--yes") else { fail("Usage: ohm session delete <id> --yes", code: 2) }
                let id = await sessionID(rest.first(where: { !$0.hasPrefix("-") }), usage: "delete <id> --yes")
                guard try await registry.delete(id: id) else {
                    fail("ohm session: no session matches '\(id.uuidString)'.")
                }
                print("Deleted session \(id.uuidString)")

            default:
                fail("ohm session: unknown action '\(action)'. Run `ohm session --help` for usage.", code: 2)
            }
        } catch {
            fail("ohm session: \(error)")
        }
    }

    /// Runs in the live Ohm app when a socket or session key is given; otherwise in a local sandbox whose
    /// browser functions explain how to connect instead of failing with a bridge error.
    private static func handleREPL(_ args: [String], target: OhmLiveTarget) async {
        let code = args.joined(separator: " ")
        guard !code.isEmpty else { fail("Usage: ohm repl <js-code>", code: 2) }

        let client = OhmSocketClient(target: target)
        if client.isTargeted {
            do {
                print(try client.callTool("browser_repl", arguments: ["code": code]))
            } catch {
                fail("ohm repl: \(error)")
            }
            return
        }

        let root = MemoryVault.defaultRootDirectory
        let index = MemorySearchIndex(databaseURL: root.appendingPathComponent(".index/memory-fts5.sqlite"))
        let vault = MemoryVault(rootDirectory: root, searchIndex: index)
        let dispatcher = AgentToolDispatcher(bridge: nil, memoryVault: vault)
        let repl = OhmJSREPL(dispatcher: dispatcher)
        do {
            let res = try await repl.evaluate(code)
            for line in res.logs { print(line) }
            print(res.valueJSON)
        } catch {
            if "\(error)".contains("Browser bridge unavailable") {
                fail(
                    "ohm repl: browser functions need the running Ohm app. Launch Ohm (with Command Line enabled in Settings → Advanced) and re-run `ohm repl <code>`."
                )
            }
            fail("ohm repl: \(error)")
        }
    }

    private static func handleMCP(target: OhmLiveTarget) {
        let code = OhmMCPStdioBridge.run(options: OhmMCPStdioBridge.Options(client: OhmSocketClient(target: target)))
        if code != 0 {
            exit(code)
        }
    }

    private static func handleConnect(_ args: [String]) {
        let usage =
            "Usage: ohm connect [--install|--uninstall claude|codex|cursor|opencode|all] [--scope user|project] [--binary <path>] [--json]"
        var binaryOverride: String?
        var asJSON = false
        var scope = ExternalAgentScope.user
        var change: (install: Bool, target: String)?

        var i = 0
        while i < args.count {
            let hasValue = i + 1 < args.count
            switch args[i] {
            case "--binary" where hasValue:
                binaryOverride = args[i + 1]
                i += 2
            case "--scope" where hasValue:
                guard let parsed = ExternalAgentScope(rawValue: args[i + 1].lowercased()) else { fail(usage, code: 2) }
                scope = parsed
                i += 2
            case "--install" where hasValue, "--uninstall" where hasValue:
                guard change == nil else { fail(usage, code: 2) }
                change = (args[i] == "--install", args[i + 1].lowercased())
                i += 2
            case "--json":
                asJSON = true
                i += 1
            default:
                fail(usage, code: 2)
            }
        }

        let binaryPath = resolveBinaryPath(override: binaryOverride)
        let setup = ExternalAgentSetup()
        if let change {
            applyConnectChange(change, scope: scope, binaryPath: binaryPath, setup: setup, asJSON: asJSON)
            return
        }

        let statuses = setup.detectClients()
        if asJSON {
            var clients: [[String: Any]] = []
            for status in statuses {
                var entry: [String: Any] = [
                    "client": status.client.rawValue,
                    "name": status.displayName,
                    "detected": status.isDetected,
                    "registered": status.isRegistered,
                    "current": status.isCurrent(binaryPath: binaryPath),
                    "canInstall": status.client.supportsInstall,
                ]
                entry["configPath"] = status.configPath
                entry["setupCommand"] = ExternalAgentSetup.setupCommand(for: status.client, binaryPath: binaryPath)
                if status.client.supportsInstall {
                    entry["config"] = ExternalAgentSetup.configSnippet(for: status.client, binaryPath: binaryPath)
                }
                clients.append(entry)
            }
            print(
                OhmJSONPretty.string([
                    "binaryPath": binaryPath, "command": [binaryPath] + ExternalAgentSetup.serverArguments,
                    "clients": clients,
                ]))
            return
        }

        print(
            "Ohm for AI apps (runs: \(([binaryPath] + ExternalAgentSetup.serverArguments).map(ExternalAgentSetup.shellQuote).joined(separator: " ")))\n"
        )
        let rows = statuses.map { status -> [String] in
            let added =
                status.isRegistered ? (status.isCurrent(binaryPath: binaryPath) ? "yes" : "yes (other path)") : "no"
            return [
                status.displayName, status.isDetected ? "yes" : "no",
                status.client.supportsInstall ? added : "add by hand", status.configPath.map(tildePath) ?? "-",
            ]
        }
        let header = ["App", "Installed", "Uses Ohm", "Config"]
        let widths = (0..<header.count).map { column in ([header] + rows).map { $0[column].count }.max() ?? 0 }
        for row in [header] + rows {
            print(
                "  "
                    + row.enumerated().map { $1.padding(toLength: widths[$0] + 2, withPad: " ", startingAt: 0) }
                    .joined())
        }
        print("\nAdd Ohm to an app: ohm connect --install claude|codex|cursor|opencode|all")
        for client in ExternalAgentClient.allCases where client.supportsInstall {
            let path = (try? setup.configURL(for: client, scope: .user)).map { tildePath($0.path) } ?? ""
            print("\n## \(client.displayName) (\(path))")
            if let command = ExternalAgentSetup.setupCommand(for: client, binaryPath: binaryPath) { print(command) }
            print(ExternalAgentSetup.configSnippet(for: client, binaryPath: binaryPath))
        }
    }

    private static func applyConnectChange(
        _ change: (install: Bool, target: String),
        scope: ExternalAgentScope,
        binaryPath: String,
        setup: ExternalAgentSetup,
        asJSON: Bool
    ) {
        let clients: [ExternalAgentClient]
        if change.target == "all" {
            clients = setup.detectClients()
                .filter {
                    $0.client.supportedScopes.contains(scope) && (change.install ? $0.isDetected : $0.isRegistered)
                }
                .map(\.client)
        } else if let client = ExternalAgentClient(argument: change.target) {
            clients = [client]
        } else {
            fail("ohm connect: unknown app '\(change.target)'. Use claude, codex, cursor, opencode, or all.", code: 2)
        }
        if clients.isEmpty {
            print(
                change.install
                    ? "No supported AI apps found. Install Claude Code, Codex, Cursor, or OpenCode first."
                    : "No AI app uses Ohm.")
            return
        }
        var results: [[String: String]] = []
        var failed = false
        for client in clients {
            let outcome: String
            do {
                if change.install {
                    outcome = try setup.install(client: client, scope: scope, binaryPath: binaryPath).rawValue
                } else {
                    outcome = try setup.uninstall(client: client, scope: scope) ? "removed" : "notInstalled"
                }
            } catch {
                failed = true
                outcome = "error: \(error.localizedDescription)"
            }
            results.append(["client": client.rawValue, "result": outcome])
            if !asJSON {
                let path = (try? setup.configURL(for: client, scope: scope)).map { tildePath($0.path) } ?? ""
                let line: String =
                    switch outcome {
                    case "installed":
                        "Added Ohm to \(client.displayName) (\(path)). Restart \(client.displayName) to load it."
                    case "updated":
                        "Updated Ohm in \(client.displayName) (\(path)). Restart \(client.displayName) to load it."
                    case "alreadyInstalled": "\(client.displayName) already uses Ohm (\(path))."
                    case "removed": "Removed Ohm from \(client.displayName) (\(path))."
                    case "notInstalled": "\(client.displayName) doesn't use Ohm."
                    default: "\(client.displayName): \(outcome.dropFirst("error: ".count))"
                    }
                print(line)
            }
        }
        if asJSON {
            print(OhmJSONPretty.string(["binaryPath": binaryPath, "scope": scope.rawValue, "results": results]))
        }
        if failed { exit(1) }
    }

    private static func tildePath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    /// `--binary`, else the stable `~/.local/bin/ohm` link when it points at this binary, else this binary's path.
    private static func resolveBinaryPath(override: String?) -> String {
        if let raw = override {
            let url =
                raw.hasPrefix("/")
                ? URL(fileURLWithPath: raw)
                : URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
                    .appendingPathComponent(raw)
            return url.standardizedFileURL.path
        }
        let current = OhmCLIArgParser.currentExecutablePath()
        let link = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/ohm").path
        if ExternalAgentSetup().cliSymlinkStatus(at: link, expectedTarget: current) == .linked {
            return link
        }
        return current
    }

    private static func unavailableHarnessMessage(_ kind: HarnessKind) -> String {
        switch kind {
        case .claudeCode: "--harness claude needs the `claude` CLI on your login-shell PATH (see `ohm doctor`)."
        case .codex: "--harness codex needs the `codex` CLI on your login-shell PATH (see `ohm doctor`)."
        case .acp:
            "--harness acp needs an ACP agent (antigravity/agy, opencode, or cursor-agent) on your PATH (see `ohm doctor`)."
        case .pi: "--harness pi needs the `pi` CLI on your login-shell PATH (see `ohm doctor`)."
        case .foundationModels, .swiftLite: "Only claude, codex, acp, and pi harnesses are supported."
        }
    }

    private static func handleExec(_ args: [String], target: OhmLiveTarget) async {
        let opts: OhmCLIExecOptions
        do {
            opts = try OhmCLIArgParser.parseExec(args)
        } catch {
            fail("ohm exec: \(error). Run `ohm exec --help` for usage.", code: 2)
        }
        guard !opts.prompt.isEmpty else { fail(usage(for: "exec"), code: 2) }

        let report = HarnessDiscovery.scan(checkAuth: false)
        let selected: HarnessKind
        if let requested = opts.harness {
            guard report.harnesses.contains(where: { $0.harnessKind == requested }) else {
                fail("ohm exec: \(unavailableHarnessMessage(requested))")
            }
            selected = requested
        } else if let first = HarnessKind.agents.first(where: { kind in
            report.harnesses.contains(where: { $0.harnessKind == kind })
        }) {
            selected = first
        } else {
            fail("ohm exec: no supported CLI harness found (install claude, codex, antigravity, or pi).")
        }

        let ohmPath = OhmCLIArgParser.currentExecutablePath()
        guard let matchedHarness = report.harnesses.first(where: { $0.harnessKind == selected }) else {
            fail("ohm exec: \(unavailableHarnessMessage(selected))")
        }

        let sessionID = UUID()
        let registry = AgentSessionRegistry(isPrivateSpace: opts.isPrivate)
        let title = String(opts.prompt.prefix(80))
        _ = try? await registry.createSession(
            id: sessionID,
            title: title,
            harnessName: selected.rawValue,
            status: .running
        )

        let effectivePermissionMode: HarnessPermissionMode = opts.isPrivate ? .guardMode : opts.permissionMode
        let workingDirectoryURL: URL = {
            if let cwd = opts.workingDirectoryPath, !cwd.isEmpty {
                return URL(fileURLWithPath: cwd, isDirectory: true).standardizedFileURL
            }
            return URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        }()

        var systemPromptParts = [
            OhmContextLayer.execPrompt(
                isPrivateSpace: opts.isPrivate, permissionMode: effectivePermissionMode,
                workingDirectory: workingDirectoryURL)
        ]
        systemPromptParts.append("Reasoning Effort: \(opts.effortLabel)")
        let live = OhmSocketClient(target: target)
        let liveSocketPath =
            (!opts.isPrivate && FileManager.default.fileExists(atPath: live.socketPath)) ? live.socketPath : nil
        var bridgeArguments = ["mcp"]
        if let space = opts.space, !space.isEmpty, !opts.isPrivate {
            systemPromptParts.append("Target Ohm Space: \(space)")
            if liveSocketPath != nil {
                do {
                    let open = try openSpace(space, from: live)
                    bridgeArguments += ["--home-space", open.id.uuidString]
                    if let context = open.context { systemPromptParts.append(context) }
                } catch {
                    fail("ohm exec: \(OhmSocketClient.plainMessage("\(error)"))")
                }
            }
        }
        let transport = matchedHarness.makeTransport(ohmBinaryPath: ohmPath, ohmMCPBaseArgs: bridgeArguments)
        let req = HarnessRequest(
            sessionID: sessionID,
            prompt: opts.prompt,
            systemPrompt: systemPromptParts.joined(separator: "\n\n"),
            model: opts.model,
            reasoningEffort: opts.effort,
            fastMode: opts.fastMode,
            workingDirectory: workingDirectoryURL,
            policyContext: AgentPolicyContext(
                isPrivateSpace: opts.isPrivate,
                trustDialMode: opts.trustDialMode
            ),
            permissionMode: effectivePermissionMode,
            mcpSocketPath: liveSocketPath,
            mcpNonce: liveSocketPath == nil ? nil : live.resolvedNonce()
        )

        let emitJSON = opts.asJSON
        let failedFlag = ManagedExitCode()
        let summaryBox = ManagedSummaryBox()
        let timeoutTask: Task<Void, Never>?
        if let timeoutSeconds = opts.timeoutSeconds {
            timeoutTask = Task {
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                guard !Task.isCancelled else { return }
                fputs(
                    "\nohm exec: timed out after \(String(format: "%g", timeoutSeconds))s and stopped the agent.\n",
                    stderr)
                failedFlag.markFailed()
                await transport.stop()
            }
        } else {
            timeoutTask = nil
        }

        for await event in await transport.start(request: req) {
            if case .failed = event { failedFlag.markFailed() }
            if emitJSON {
                printJSON(["event": "\(event)"])
            } else {
                switch event {
                case .textDelta(let text):
                    summaryBox.append(text)
                    print(text, terminator: "")
                    fflush(stdout)
                case .completed(let finalText):
                    if !finalText.isEmpty { summaryBox.set(finalText) }
                    print("")
                case .failed(let msg):
                    fputs("\nohm exec: \(msg)\n", stderr)
                default:
                    break
                }
            }
        }
        timeoutTask?.cancel()
        if failedFlag.didFail {
            _ = try? await registry.stop(id: sessionID, summary: summaryBox.value)
            exit(1)
        }
        _ = try? await registry.complete(id: sessionID, summary: summaryBox.value)
    }

    // MARK: - JSON Helpers

    private enum OhmJSONPretty {
        static func string(_ object: [String: Any]) -> String {
            let data =
                (try? JSONSerialization.data(
                    withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]))
                ?? Data("{}".utf8)
            return String(decoding: data, as: UTF8.self)
        }
    }

    private static func printJSON<T: Encodable>(_ value: T) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(value),
            let str = String(data: data, encoding: .utf8)
        {
            print(str)
        }
    }
}

private final class ManagedExitCode: @unchecked Sendable {
    private let lock = NSLock()
    private var failed = false
    func markFailed() {
        lock.lock()
        failed = true
        lock.unlock()
    }
    var didFail: Bool {
        lock.lock()
        defer { lock.unlock() }
        return failed
    }
}

private final class ManagedSummaryBox: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""
    func append(_ chunk: String) {
        lock.lock()
        text.append(chunk)
        lock.unlock()
    }
    func set(_ value: String) {
        lock.lock()
        text = value
        lock.unlock()
    }
    var value: String? {
        lock.lock()
        defer { lock.unlock() }
        return text.isEmpty ? nil : String(text.prefix(240))
    }
}
