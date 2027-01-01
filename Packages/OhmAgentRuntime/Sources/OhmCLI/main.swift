import Darwin
import Foundation
import OhmAgentRuntime
import OhmCore
import OhmMemory
import Synchronization

@main
struct OhmCLI {
    // MARK: - Types

    private struct ParsedFlags {
        var positional: [String] = []
        var flags: Set<String> = []
        var values: [String: [String]] = [:]

        func has(_ flag: String) -> Bool { flags.contains(flag) }
        func value(_ flag: String) -> String? { values[flag]?.last }
        func all(_ flag: String) -> [String] { values[flag] ?? [] }
        func requireInt(_ flag: String, context: String? = nil) -> Int? {
            guard let raw = value(flag) else { return nil }
            guard let parsed = Int(raw) else {
                let prefix = context.map { "\($0): " } ?? ""
                fail("\(prefix)invalid integer for \(flag): '\(raw)'", code: 2)
            }
            return parsed
        }

        func requireDouble(_ flag: String, context: String? = nil) -> Double? {
            guard let raw = value(flag) else { return nil }
            guard let parsed = Double(raw), parsed.isFinite else {
                let prefix = context.map { "\($0): " } ?? ""
                fail("\(prefix)invalid number for \(flag): '\(raw)'", code: 2)
            }
            return parsed
        }

        func copy(
            strings: KeyValuePairs<String, String> = [:],
            ints: KeyValuePairs<String, String> = [:],
            bools: KeyValuePairs<String, String> = [:],
            to dict: inout [String: Any],
            context: String? = nil
        ) {
            for (flag, key) in strings { if let v = value(flag) { dict[key] = v } }
            for (flag, key) in ints { if let v = requireInt(flag, context: context) { dict[key] = v } }
            for (flag, key) in bools { if has(flag) { dict[key] = true } }
        }
    }

    // MARK: - Static Variables

    private static let ohmBundleID = OhmUnixMCPServer.appBundleIdentifier
    private static let jsonDecoder = JSONDecoder()
    private static let isoDecoder = OhmJSON.iso8601Decoder()
    private static let jsonEncoder = OhmJSON.iso8601Encoder(prettySorted: true, withoutEscapingSlashes: true)
    private static let lineEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    private static let usageText = """
        ohm — Ohm Browser Universal CLI

        USAGE:
          ohm [--device <name|id>] <tabs|open|navigate|snapshot|act|read|screenshot|console|network|inspect> ...
          ohm tabs [--agent] [--json]
          ohm open <url> [--background|--show|--foreground] [--json]   (default: background; prints tab ID)
          ohm close (<tabID> | --tab <tabID>) [--json]
          ohm navigate <url|back|forward|reload> [--tab <id>] [--engine chromium|webkit|default|compatibility] [--json] (engine requires reload)
          ohm read [--tab <id>] [--max-chars <n>] [--offset <n>] [--hidden] [--from-top] [--json]
          ohm eval <js> [--tab <id>] [--world agent|page] [--json]
          ohm ask <prompt> [--folder <path>] [--json]
          ohm thread list [--query <q>] [--limit <n>] [--include-subagents] [--json]
                     | read <id> [--max-turns <n>] [--json]
                     | send <id> <message> [--mode auto|queue|steer] [--json]
                     | launch <message> [--folder <path>] [--json]
          ohm space [<name|id> [--name <new>] [--symbol <sf-symbol>] [--color indigo|orange|teal|rose]
                    [--pin <url|file>]... [--folder <name>] [--save <url|file>]... [--open <url|file>]...
                    [--chat] [--cwd <folder>] [--message <text>] [--note <text>]
                    [--separate]]
          ohm snapshot [--tab <id>] [--all] [--selector <css>] [--ref <ref>] [--json]
          ohm console [--tab <id>] [--level all|log|info|warn|error|debug] [--limit <n>] [--clear] [--json]
          ohm network [--tab <id>] [--status <min>] [--url-contains <s>] [--limit <n>] [--verbose] [--clear] [--json]
          ohm inspect [--tab <id>] [--ref <ref>] [--selector <css>] [--x <n> --y <n>] [--json]
          ohm act (<ref> | --selector <css> | --role <role> [--name <text>] | --name <text>) <click|fill|type|press|select|hover|focus|scroll|upload> [text|path...] [--path <file>]... [--tab <id>] [--json]
          ohm repl [--keep-tab] <js-code>   (--keep-tab leaves the tabs it opens or uses open for the next run, withTab's too)
          ohm browse script [-e <code> | --file <path>] [--close]
          ohm screenshot [--tab <id>] [--annotated] [--full-page [--part <n>] | --ref <ref> | --selector <css>] [--width <px>] [--color-scheme light|dark] [--format jpeg|png] [--out <path>] [--json]
          ohm devices [list | host --on|--off | pair [<invite-url>] | access <device> tabs|ask | revoke <device> | tabs <device> | open <device> <url> | send <device> <prompt> [--cwd <path>] [--session <id>] | steer <device> <session-id> <prompt> | stop <device> <session-id>] [--json]
          ohm sync [status | on | off] [--json]
          ohm adblock [status | lists | rules | on | off | update | add <url|file>... | enable <list>... | disable <list>...
                      | remove <list>... | rule <filter>... | pause <site>... | resume <site>...] [--json]
          ohm service install [--binary <path>] | uninstall | status [--json]
          ohm skills install [--auto] [--target <id>] [--force] | uninstall [--target <id>] | status [--json]
          ohm status [--json]
          ohm exec [--model <m>] [--harness auto|claude|codex|acp|pi]
                   [--effort <level>] [--timeout <duration>]
                   [--permission ask|guard|full-access] [--folder <path>]
                   [--skills <folder>]... [--space <name|id>] [--json] [--incognito] <prompt>
          ohm computer apps|windows|open|tree|click|type|key|scroll|drag|set|select|menu|read|wait|screenshot|steps
                       [--app <name>] [--bundle-id <id>] [--pid <n>] [--window-id <n>]
                       [--ref <ref>] [--x <n>] [--y <n>] [--text <text>] [--key <key>]
                       [--modifiers command,shift] [--button right] [--count 2] [--replace true]
                       [--to-ref <ref>] [--to-x <n>] [--to-y <n>] [--direction <way>] [--pages <n>]
                       [--path "File > Save"] [--seconds <n>] [--gone true] [--steps <json>]
                       [--depth <n>] [--max-nodes <n>]
          ohm sign-in [--tab <id>] [--account <name>]
          ohm device list [--refresh] [--no-physical] [--json]
                     | open <id> [--owner <name>] [--snapshot] [--json]
                     | snapshot <id> [--interactive] [--no-diff] [--depth <n>] [--json]
                     | act <id> <action> [args...] [--ref <r>] [--x <n>] [--y <n>] [--x2 <n>] [--y2 <n>] [--duration <ms>] [--text <s>] [--code <s>] [--button <b>] [--url <u>] [--bundle-id <id>] [--path <p>] [--appearance light|dark] [--json]
                     | logs <id> [--last <s>] [--lines <n>] [--max-chars <n>] [--filter <s>] [--json]
                     | screenshot <id> [--max-width <n>] [--format jpeg|png] [--out <path>] [--json]
                     | close <id> [--owner <name>] [--shutdown] [--json]
          ohm schedule list [--json]
                       | create --title <t> --prompt <p> (--every <s> | --at <HH:MM> [--weekdays 1,2,...] | --once <iso8601> | --webhook) [--provider <p>] [--model <m>] [--effort <e>] [--cwd <path>] [--gate <command>] [--gate-timeout <seconds>] [--thread <uuid>] [--skip-if-busy] [--notify-only-if-action-needed] [--json]
                       | update <id> [--title <t>] [--prompt <p>] [--provider <p>] [--model <m|default>] [--effort <e>] [--every <s> | --at <HH:MM> [--weekdays 1,2,...] | --once <iso8601> | --webhook] [--cwd <path>] [--gate <command>] [--gate-timeout <seconds>] [--skip-if-busy] [--notify-only-if-action-needed] [--json]
                       | pause <id> [--json] | resume <id> [--json] | delete <id> [--json] | run <id> [--json]
          ohm mcp
          ohm connect [--install|--uninstall|--disconnect claude|codex|cursor|opencode|agy|pi|windsurf|zed|all]
                      [--scope user|project] [--binary <path>] [--json]
          ohm session list|resume|steer|queue|stop|archive|delete [args]
          ohm memory search|list|show|path [--space <id>] [--json] [--incognito] [args]
          ohm activity recent|search <query>|status|on|off|clear [--app <name>] [--limit <n>] [--since-hours <h>] [--json] [--incognito]
          ohm doctor [--json]
          ohm guide [repl]

        LIVE OHM APP:
          Auto-discovers your running Ohm socket and local 0600 key file with zero setup.
          Private Space tabs are structurally excluded. Optional overrides: --socket / --nonce
          or OHM_MCP_SOCKET / OHM_MCP_NONCE.
          Pass --device <name|id> to run tabs, open, navigate, snapshot, act, read, screenshot,
          console, network, or inspect on a paired Mac whose Ohm app is open.
        """

    // MARK: - Actions

    static func main() async {
        let (target, rawArgs) = OhmCLIArgParser.extractLiveTarget(Array(CommandLine.arguments.dropFirst()))
        if rawArgs.first == "--ask" {
            let rest = Array(rawArgs.dropFirst())
            if rest.isEmpty { fail("Usage: ohm --ask <prompt>", code: 2) }
            await handleExec(rest, target: target)
            return
        }
        switch OhmCLIArgParser.routeTopLevel(
            rawArgs, liveTargetGiven: target.isSpecified, stdinIsTTY: isatty(STDIN_FILENO) == 1)
        {
        case .usage, .help(nil): print(usageText)
        case .help(let command?): print(usage(for: command))
        case .unknownOption(let flag): fail("ohm: unknown option '\(flag)'. Run `ohm --help` for usage.", code: 2)
        case .missingValue(let flag): fail("ohm: \(flag) requires a value. Run `ohm --help` for usage.", code: 2)
        case .openURL(let url): handleOpen(url: url, background: false, target: target)
        case .execPrompt(let execArgs):
            if execArgs.count == 1, !execArgs[0].contains(where: \.isWhitespace), !execArgs[0].hasPrefix("-") {
                let candidate = execArgs[0]
                let suggestion = closestCommand(to: candidate)
                let hint = suggestion.map { " Did you mean `ohm \($0)`?" } ?? ""
                fail(
                    "ohm: unknown command '\(candidate)'.\(hint) Run `ohm --help` for usage, or pass `--ask \"\(candidate)\"` to ask an agent.",
                    code: 2)
            }
            await handleExec(execArgs, target: target)
        case .subcommand(let subcommand, let rest): await dispatch(subcommand, args: rest, target: target)
        }
    }

    private static func closestCommand(to input: String) -> String? {
        AgentToolCatalog.closestName(to: input, among: OhmCLIArgParser.knownSubcommands)
    }

    private static func dispatch(_ subcommand: String, args rest: [String], target: OhmLiveTarget) async {
        switch subcommand {
        case "guide": handleGuide(rest)
        case "skills": handleSkills(rest)
        case "memory": await handleMemory(rest)
        case "activity": await handleActivity(rest)
        case "doctor": handleDoctor(rest, target: target)
        case "session": await handleSession(rest)
        case "repl": await handleREPL(rest, target: target)
        case "status": handleStatus(rest, target: target)
        case "tabs": handleTabs(rest, target: target)
        case "space": handleSpace(rest, target: target)
        case "open": handleOpenCommand(rest, target: target)
        case "close": handleClose(rest, target: target)
        case "navigate": handleNavigate(rest, target: target)
        case "read": handleRead(rest, target: target)
        case "eval": handleEval(rest, target: target)
        case "ask": handleAsk(rest, target: target)
        case "thread": handleThread(rest, target: target)
        case "snapshot": handleSnapshot(rest, target: target)
        case "console": handleConsole(rest, target: target)
        case "network": handleNetwork(rest, target: target)
        case "inspect": handleInspect(rest, target: target)
        case "act": handleAct(rest, target: target)
        case "screenshot": handleScreenshot(rest, target: target)
        case "browse": handleBrowse(rest, target: target)
        case "devices": handleDevices(rest, target: target)
        case "sync": handleSync(rest, target: target)
        case "adblock": handleAdBlocker(rest, target: target)
        case "service": handleService(rest)
        case "computer": handleComputer(rest, target: target)
        case "sign-in": handleSignIn(rest, target: target)
        case "device": await handleDevice(rest)
        case "schedule": handleSchedule(rest, target: target)
        case "mcp": handleMCP(target: target)
        case "connect": handleConnect(rest)
        case "exec": await handleExec(rest, target: target)
        default: fail("ohm: unknown command '\(subcommand)'. Run `ohm --help` for usage.", code: 2)
        }
    }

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
        print(
            args.first == "repl"
                ? """
                # Ohm Sandboxed JS REPL (`ohm repl`)
                Persistent JavaScriptCore scope (120s timeout, no Node/network, strictly-jailed ./artifacts/ fs).
                Globals:
                  page                         tabs                        pwd
                  listBrowserTabs()            attachBrowserTab(targetId)  attachActiveBrowserTab()
                  getTabByTargetId(targetId)   openTab(url, bg?)           openBackgroundTab(url)
                  closeTab(tab)                snapshot(page?, opts?)      annotatedScreenshot(page?)
                  withTab(url, async p => …)   withTabs(urls, async (p, url, i) => …)
                                               own background tabs, loaded first and always closed; p adds text(), eval(js)
                                               (`ohm repl --keep-tab` leaves them open, and the next run at that URL reuses them)
                  computer(action, opts)       Mac apps outside Ohm, when computer use is on
                  batch(actions, tabID?)       Run multiple browser_act steps in order
                  copy(target?, opts?)         Open a hidden disposable copy of a tab or URL
                  evaluate(expr, opts?)        Preset query or JS expression (world: "page" for globals)
                  console(opts?) / network(opts?) / inspect(opts?)   Debug logs, requests, DOM/CSS/component
                  transcript(opts?) / media(opts?)                   Captions and video/audio moment + frame
                  menu(opts?) / focus(tabID?) / spaces(opts?) / adblock(opts?)   Commands, tabs, Spaces, filters
                  vault.newPassword(acct?, tab?)   Generate & save a strong password
                  click(ref)                   type(ref, text)             press(ref, key)
                  hover(ref)                   focus(ref)                  scroll(ref, dir?)
                  read()
                  screenshot(annotated?)       memorySearch(query, limit?)
                  sleep(ms)                    console.log(...)
                  fs.{mkdir, writeFile, readFile, stat, readdir} (jailed strictly inside ./artifacts/)
                Page methods:
                  page.url()                   page.title()                page.snapshot(opts?)
                  page.read()                  page.screenshot(opts?)      page.annotatedScreenshot()
                  page.goto(url)               page.goBack()               page.goForward()
                  page.reload({ engine? })        page.close()
                  page.click(ref)              page.fill(ref, text)        page.press(ref, key)   page.hover(ref)
                  page.locator(ref).{click(), fill(text), type(text), press(key), selectOption(val), hover(), focus(),
                                     scroll(dir?), setInputFiles(path | paths[]), upload(content, { fileName?, mimeType? }),
                                     textContent(), innerText()}
                  Keys: "Enter", "Tab", "Escape", "ArrowDown ArrowDown", "Shift+Tab"; dir: down|up|top|bottom|pixels
                """
                : """
                # Ohm CLI Guide (`ohm`)
                - Shorthand: `ohm https://example.com` opens a URL; `ohm "Summarize this page"` runs `ohm exec`.
                - `ohm doctor` inspects your login shell, discovery PATH, harnesses (`claude`, `codex`, `agy`, `opencode`, `gemini`), and MCP configs.
                - `ohm space "Interview Prep" --symbol book --pin https://leetcode.com --folder Reading --save notes.pdf --cwd . --note "Check STUDY.md first"` sets up a Space in one step, once the person allows it: its look, pinned (`--pin`), saved (`--save`, in the `--folder` before it) and open tabs of sites or local files, an Ask chat that works in `--cwd` (`--message` starts it), and a memory note for that project, or for the Space without one. `--separate` keeps a new Space's sign-ins to itself. Asked to set something up in Ohm, run this instead of describing the steps. Run it again to check or add to it: nothing doubles, a page already there moves, and the reply gives each ID and what changed. `ohm space` lists Spaces.
                - `ohm exec` runs tasks through Claude Code, Codex, or ACP harnesses with `--effort`, `--timeout`, `--permission`, and `--space`. With `--folder` (or `--cwd`) it works in that folder, follows its AGENTS.md or CLAUDE.md, and reads, edits and runs commands there; with `--permission guard` it only reads it. `--skills <folder>` names a folder elsewhere it may read too, such as shared skills the folder links to. Nobody is there to approve anything: commands run in the agent's sandbox, and what would leave it is refused and told while the run goes on. While Ohm is open its agent can give tasks to subagents.
                - `ohm exec --json` prints one object a line, each named by `event`. The last is `result`, also after a timeout or Control-C, with `outcome` (`completed`, `failed`, `timedOut`, `interrupted`), `text`, `approvalsNeeded`, `usage`, `subagents` with what each used, and `totalUsage`. Null is what an agent doesn't tell.
                - `ohm session` manages persisted runs: `list`, `resume`, `steer`, `queue`, `stop`, `archive`, `delete --yes`.
                - `ohm status`, `ohm tabs`, `ohm open <url>`, `ohm snapshot`, `ohm act`, and `ohm screenshot` drive your running Ohm app directly (auto-discovers your local socket and 0600 key).
                - `ohm repl` executes persistent sandboxed Playwright-style JavaScript against Ohm tabs, memory, and jailed `./artifacts/`.
                - `ohm browse script -e 'await withTabs([a, b], p => p.title())'` runs JavaScript in the running Ohm app (or `--file`, or stdin). The result prints as one line of JSON; console output goes to stderr. `--close` closes every tab the script opens.
                - `ohm devices` lists linked devices and drives their tabs, linking, or agent sessions via Ohm or `ohmd` (`list`, `host`, `pair`, `access`, `revoke`, `tabs`, `open`, `send`, `steer`, `stop`).
                - `ohm sync` says how Sync stands, or turns it `on` or `off`. Sync keeps Spaces, saved tabs and history the same on the person's devices, by itself; `ohm devices` connects them.
                - `ohm adblock` shows and changes the Ad Blocker: `add <url|file>` adds a filter list, `enable`, `disable` and `remove` take a list's name, `rule` adds to My Filters, and `pause` and `resume` take a site.
                - `ohm computer` uses Mac apps outside Ohm when computer use is on: `apps`, `windows`, `open`, `tree`, `click`, `type`, `key`, `scroll`, `drag`, `set`, `select`, `menu`, `read`, `wait`, `screenshot`, `steps`.
                - `ohm memory` searches/lists/reads accepted Markdown vault cards (disabled in `--incognito`).
                - `ohm skills install` adds the Ohm skill to `~/.agents/skills/ohm`, Claude Code, Codex, and Antigravity; `ohm skills status` shows where it stands.
                - `ohm mcp` serves MCP over stdio (NDJSON and Content-Length), answers setup requests even while Ohm is closed, starts Ohm in the background on the first tool call, and reconnects if Ohm restarts.
                - `ohm connect` shows which AI apps are installed and use Ohm; `ohm connect --install claude|codex|cursor|opencode|all` adds Ohm to them (no keys in their config).
                """)
    }

    // MARK: - Live Browser Commands

    /// With a session key, opens through the live socket (which supports background tabs); otherwise asks
    /// Launch Services to hand the URL to Ohm, which also launches Ohm when it is closed.
    private static func printOpenReply(_ reply: String, url: URL, background: Bool, asJSON: Bool) {
        if asJSON { return print(reply) }
        let obj = OhmJSON.parseObject(reply)
        let tabID = (obj?["id"] as? String) ?? (obj?["tabID"] as? String)
        let label =
            if let tabID, !tabID.isEmpty {
                background ? " (background tab \(tabID))" : " (tab \(tabID))"
            } else {
                background ? " (background tab)" : ""
            }
        print("Opened \(url.absoluteString) in Ohm\(label).")
    }

    private static func handleOpen(url: URL, background: Bool, asJSON: Bool = false, target: OhmLiveTarget) {
        if target.device != nil {
            let reply = callTool(
                "browser_open", command: "open",
                arguments: ["url": url.absoluteString, "background": background, "returnSnapshot": false],
                target: target)
            return printOpenReply(reply, url: url, background: background, asJSON: asJSON)
        }
        let client = OhmSocketClient(target: target)
        if client.isTargeted {
            do {
                let reply = try client.callTool(
                    "browser_open",
                    arguments: ["url": url.absoluteString, "background": background, "returnSnapshot": false])
                return printOpenReply(reply, url: url, background: background, asJSON: asJSON)
            } catch OhmSocketClientError.notRunning where !client.socketIsExplicit {
            } catch { fail("ohm open: \(error)") }
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = (background ? ["-g"] : []) + ["-b", ohmBundleID, url.absoluteString]
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch { fail("ohm open: couldn't run /usr/bin/open (\(error.localizedDescription)).") }
        guard process.terminationStatus == 0 else {
            fail("ohm open: couldn't find the Ohm app. Install Ohm, then try again.")
        }
        if asJSON {
            return print(
                OhmJSON.string([
                    "ok": true, "url": url.absoluteString, "background": background, "via": "launchServices",
                ]))
        }
        print("Opened \(url.absoluteString) in Ohm.")
    }

    private static func handleOpenCommand(_ args: [String], target: OhmLiveTarget) {
        let usage = "Usage: ohm open <url> [--background|--show|--foreground] [--json]"
        let parsed = parseFlags(args, bools: ["--background", "--show", "--foreground", "--json"], usage: usage)
        let wantsShow = parsed.has("--show") || parsed.has("--foreground")
        guard parsed.positional.count == 1, !(wantsShow && parsed.has("--background")),
            let url = OhmCLIArgParser.normalizedOpenURL(parsed.positional[0])
        else { fail(usage, code: 2) }
        handleOpen(url: url, background: !wantsShow, asJSON: parsed.has("--json"), target: target)
    }

    private static func handleClose(_ args: [String], target: OhmLiveTarget) {
        let usage = "Usage: ohm close (<tabID> | --tab <tabID>) [--json]"
        let parsed = parseFlags(args, bools: ["--json"], valued: ["--tab"], usage: usage)
        let named = parsed.positional + (parsed.values["--tab"] ?? [])
        guard named.count == 1, let tabID = named.first, !tabID.hasPrefix("-") else { fail(usage, code: 2) }
        let reply = callTool("browser_close", command: "close", arguments: ["tabID": tabID], target: target)
        guard OhmJSON.parseObject(reply)?["ok"] as? Bool == true else {
            fail("ohm close: Ohm didn't close tab \(tabID).")
        }
        print(parsed.has("--json") ? reply : "Closed tab \(tabID).")
    }

    private static func handleNavigate(_ args: [String], target: OhmLiveTarget) {
        let usage =
            "Usage: ohm navigate <url|back|forward|reload> [--tab <id>] [--engine chromium|webkit|default|compatibility] [--json]"
        let parsed = parseFlags(args, bools: ["--json"], valued: ["--tab", "--engine"], usage: usage)
        guard parsed.positional.count == 1, !parsed.positional[0].hasPrefix("-") else { fail(usage, code: 2) }
        let dest = parsed.positional[0]
        if parsed.value("--engine") != nil, dest.lowercased() != "reload" {
            fail("ohm navigate: --engine requires reload", code: 2)
        }
        var arguments: [String: Any] = [:]
        parsed.copy(strings: ["--tab": "tabID", "--engine": "engine"], to: &arguments)
        switch dest.lowercased() {
        case "back", "forward", "reload": arguments["action"] = dest.lowercased()
        default:
            guard let url = OhmCLIArgParser.normalizedOpenURL(dest) else {
                fail("ohm navigate: invalid URL '\(dest)'.", code: 2)
            }
            arguments["action"] = "goto"
            arguments["url"] = url.absoluteString
        }
        callToolObject(
            "browser_navigate", command: "navigate", arguments: arguments, target: target,
            asJSON: parsed.has("--json")
        ) { printPageHeader($0) }
    }

    private static func handleRead(_ args: [String], target: OhmLiveTarget) {
        let usage = "Usage: ohm read [--tab <id>] [--max-chars <n>] [--offset <n>] [--hidden] [--from-top] [--json]"
        let parsed = parseFlags(
            args, bools: ["--hidden", "--from-top", "--json"], valued: ["--tab", "--max-chars", "--offset"],
            strict: true, usage: usage)
        var arguments: [String: Any] = [:]
        parsed.copy(
            strings: ["--tab": "tabID"], ints: ["--max-chars": "maxChars", "--offset": "offset"],
            bools: ["--hidden": "hidden", "--from-top": "fromTop"], to: &arguments, context: "ohm read")
        callToolObject(
            "browser_read", command: "read", arguments: arguments, target: target,
            asJSON: parsed.has("--json")
        ) { obj in
            printPageHeader(obj)
            if let paragraphs = obj["paragraphs"] as? [String] {
                print(paragraphs.joined(separator: "\n\n"))
            } else {
                print(OhmJSON.string(obj))
            }
        }
    }

    private static func handleEval(_ args: [String], target: OhmLiveTarget) {
        let usage = "Usage: ohm eval <js|-> [--tab <id>] [--world agent|page] [--json]"
        let parsed = parseFlags(args, bools: ["--json"], valued: ["--tab", "--world"], usage: usage)
        guard !parsed.positional.isEmpty else { fail(usage, code: 2) }
        let expression: String
        if parsed.positional == ["-"] {
            let stdin = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !stdin.isEmpty else { fail("ohm eval: stdin was empty.", code: 2) }
            expression = stdin
        } else {
            expression = parsed.positional.joined(separator: " ")
        }
        var arguments: [String: Any] = ["expression": expression]
        parsed.copy(strings: ["--tab": "tabID", "--world": "world"], to: &arguments)
        let reply = callViaREPL("evaluate", command: "eval", arguments: arguments, target: target)
        if !parsed.has("--json"), let value = OhmJSON.parseObject(reply)?["result"] { return print("\(value)") }
        print(reply)
    }

    private static func handleAsk(_ args: [String], target: OhmLiveTarget) {
        let usage = "Usage: ohm ask <prompt> [--folder <path>] [--json]"
        let parsed = parseFlags(args, bools: ["--json"], valued: ["--folder"], usage: usage)
        guard !parsed.positional.isEmpty else { fail(usage, code: 2) }
        var forward = ["launch", parsed.positional.joined(separator: " ")]
        if let folder = parsed.value("--folder") { forward += ["--folder", folder] }
        if parsed.has("--json") { forward.append("--json") }
        handleThread(forward, target: target)
    }

    private static func handleThread(_ args: [String], target: OhmLiveTarget) {
        let parsed = parseFlags(
            args, bools: ["--json", "--include-subagents"],
            valued: ["--query", "--limit", "--max-turns", "--mode", "--folder"], usage: usage(for: "thread"))
        let sub = parsed.positional.first ?? "list"
        var payload: [String: Any] = ["action": "thread", "verb": sub]
        switch sub {
        case "list":
            parsed.copy(
                strings: ["--query": "query"], ints: ["--limit": "limit"],
                bools: ["--include-subagents": "includeSubagents"], to: &payload, context: "ohm thread list")
        case "read":
            guard parsed.positional.count >= 2 else { fail("ohm thread read: missing thread ID.", code: 2) }
            payload["threadId"] = parsed.positional[1]
            parsed.copy(ints: ["--max-turns": "maxTurns"], to: &payload, context: "ohm thread read")
        case "send":
            guard parsed.positional.count >= 3 else {
                fail("ohm thread send: requires <threadId> <message>.", code: 2)
            }
            payload["threadId"] = parsed.positional[1]
            payload["message"] = parsed.positional.dropFirst(2).joined(separator: " ")
            parsed.copy(strings: ["--mode": "mode"], to: &payload)
        case "launch":
            guard parsed.positional.count >= 2 else { fail("ohm thread launch: missing prompt.", code: 2) }
            payload["message"] = parsed.positional.dropFirst().joined(separator: " ")
            parsed.copy(strings: ["--folder": "folder"], to: &payload)
        default:
            fail("ohm thread: unknown subcommand '\(sub)'. Run `ohm thread --help` for usage.", code: 2)
        }
        do {
            let reply = try appControl(payload, command: "thread", action: sub, target: target)
            printJSONOr(parsed.has("--json"), reply) {
                switch sub {
                case "list":
                    let threads = reply["threads"] as? [[String: Any]] ?? []
                    if threads.isEmpty { return print("No Agents threads.") }
                    for t in threads {
                        print(
                            "\(t["id"] as? String ?? "?")\t\(t["status"] as? String ?? "?")\t\(t["title"] as? String ?? "")"
                        )
                    }
                case "read":
                    guard let thread = reply["thread"] as? [String: Any] else {
                        return print(OhmJSON.prettyString(reply))
                    }
                    print("# \(thread["title"] as? String ?? "") [\(thread["status"] as? String ?? "")]")
                    for turn in thread["turns"] as? [[String: Any]] ?? [] {
                        print("\n> \(turn["prompt"] as? String ?? "")")
                        let body = turn["reply"] as? String ?? ""
                        if !body.isEmpty { print(body) }
                    }
                case "launch": print("\(reply["threadId"] as? String ?? "")\t\(reply["title"] as? String ?? "")")
                case "send":
                    let res = reply["result"] as? [String: Any] ?? [:]
                    print("\(res["threadId"] as? String ?? "")\t\(res["action"] as? String ?? "sent")")
                default: print(OhmJSON.prettyString(reply))
                }
            }
        } catch { fail("ohm thread: \(error)") }
    }

    private static func handleStatus(_ args: [String], target: OhmLiveTarget) {
        let parsed = parseFlags(args, bools: ["--json"], strict: true, usage: "Usage: ohm status [--json]")
        let client = OhmSocketClient(target: target, timeoutSeconds: 5)
        let info: [String: Any]
        do { info = try client.statusInfo() } catch { fail("ohm status: \(error)") }
        let permissionTitle = info["permissionTitle"] as? String
        var payload: [String: Any] = ["connected": true, "socketPath": client.socketPath]
        if let mode = info["permissionMode"] as? String { payload["permissionMode"] = mode }
        if let permissionTitle { payload["permissionTitle"] = permissionTitle }
        printJSONOr(parsed.has("--json"), payload) {
            print(
                "Ohm is running. Terminal tools are connected (\(client.socketPath)).\(permissionTitle.map { " Mode: \($0)." } ?? "")"
            )
        }
    }

    private static func handleTabs(_ args: [String], target: OhmLiveTarget) {
        let parsed = parseFlags(
            args, bools: ["--json", "--agent"], strict: true, usage: "Usage: ohm tabs [--agent] [--json]")
        let onlyAgent = parsed.has("--agent")
        let json = callTool("browser_tabs", command: "tabs", target: target)
        let decoded = (try? jsonDecoder.decode([AgentTabSummary].self, from: Data(json.utf8))) ?? []
        let tabs = onlyAgent ? decoded.filter(\.isAgentTab) : decoded
        if parsed.has("--json") { return onlyAgent ? printJSON(tabs) : print(json) }
        if tabs.isEmpty { print(onlyAgent ? "No open agent tabs." : "No open tabs.") }
        for tab in tabs {
            let engine = tab.engine == .compatibility ? "[Chromium] " : ""
            print(
                "\(tab.isActive ? "*" : " ") \(tab.id.uuidString)  \(engine)\(tab.title.isEmpty ? "(untitled)" : tab.title)  \(tab.urlString)"
            )
        }
    }

    /// Prints the app's reply, which an agent checks its setup by.
    private static func handleSpace(_ args: [String], target: OhmLiveTarget) {
        let arguments: [String: Any] = parseOrFail("ohm space") { try OhmCLIArgParser.parseSpace(args) }
        print(callViaREPL("spaces", command: "space", arguments: arguments, target: target))
    }

    /// The Space named `space` and what an agent working there is told of its pages, as the running app holds it.
    private static func openSpace(_ space: String, from live: OhmSocketClient) throws -> (id: UUID, context: String?) {
        struct Held: Decodable { let keeps: [String]? }
        let listReply = try live.callTool("browser_repl", arguments: ["code": "await spaces({})"])
        let open = try jsonDecoder.decode(
            [AgentSpaceSummary].self, from: Data(OhmCLIBrowseScript.splitReply(listReply).valueJSON.utf8)
        ).filter { $0.id == UUID(uuidString: space) || $0.name.localizedCaseInsensitiveCompare(space) == .orderedSame }
        guard open.count == 1 else {
            throw AgentSessionRegistryError.invalidInput(
                open.isEmpty
                    ? "No open Space is named “\(space)”. It may be locked."
                    : "Several Spaces are named “\(space)”. Pass an ID.")
        }
        let setupArgs = OhmJSON.string(["space": open[0].id.uuidString])
        let heldReply = try live.callTool("browser_repl", arguments: ["code": "await spaces(\(setupArgs))"])
        let held = try jsonDecoder.decode(
            Held.self, from: Data(OhmCLIBrowseScript.splitReply(heldReply).valueJSON.utf8))
        return (open[0].id, OhmContextLayer.keptPages(held.keeps ?? []))
    }

    private static func handleSnapshot(_ args: [String], target: OhmLiveTarget) {
        let parsed = parseFlags(
            args, bools: ["--all", "--json"], valued: ["--tab", "--selector", "--ref"], strict: true,
            usage: "Usage: ohm snapshot [--tab <id>] [--all] [--selector <css>] [--ref <ref>] [--json]")
        var arguments: [String: Any] = ["interactiveOnly": !parsed.has("--all")]
        parsed.copy(strings: ["--tab": "tabID", "--selector": "selector", "--ref": "ref"], to: &arguments)
        callToolObject(
            "browser_snapshot", command: "snapshot", arguments: arguments, target: target,
            asJSON: parsed.has("--json")
        ) { obj in
            guard let tree = obj["tree"] as? String else { return print(OhmJSON.string(obj)) }
            printPageHeader(obj, suffix: (obj["refsCount"] as? NSNumber).map { " [refs: \($0.intValue)]" } ?? "")
            print(tree)
        }
    }

    private static func handleConsole(_ args: [String], target: OhmLiveTarget) {
        let parsed = parseFlags(
            args, bools: ["--clear", "--json"], valued: ["--tab", "--level", "--limit"], strict: true,
            usage:
                "Usage: ohm console [--tab <id>] [--level all|log|info|warn|error|debug] [--limit <n>] [--clear] [--json]"
        )
        var arguments: [String: Any] = [:]
        parsed.copy(
            strings: ["--tab": "tabID", "--level": "level"], ints: ["--limit": "limit"],
            bools: ["--clear": "clear"], to: &arguments, context: "ohm console")
        let reply =
            target.device != nil
            ? callTool("browser_console", command: "console", arguments: arguments, target: target)
            : callViaREPL("console", command: "console", arguments: arguments, target: target)
        if !parsed.has("--json"), let obj = OhmJSON.parseObject(reply) {
            let entries = obj["entries"] as? [[String: Any]] ?? []
            if entries.isEmpty { return print("No console entries.") }
            for entry in entries {
                let level = (entry["level"] as? String ?? "log").uppercased()
                let msg = entry["message"] as? String ?? ""
                let source = (entry["source"] as? String).map { "  (\($0))" } ?? ""
                print("[\(level)] \(msg)\(source)")
            }
        } else {
            print(reply)
        }
    }

    private static func handleNetwork(_ args: [String], target: OhmLiveTarget) {
        let parsed = parseFlags(
            args, bools: ["--verbose", "--clear", "--json"],
            valued: ["--tab", "--status", "--url-contains", "--limit"], strict: true,
            usage:
                "Usage: ohm network [--tab <id>] [--status <min>] [--url-contains <s>] [--limit <n>] [--verbose] [--clear] [--json]"
        )
        var arguments: [String: Any] = [:]
        parsed.copy(
            strings: ["--tab": "tabID", "--url-contains": "urlContains"],
            ints: ["--status": "statusMin", "--limit": "limit"],
            bools: ["--verbose": "verbose", "--clear": "clear"], to: &arguments, context: "ohm network")
        let reply =
            target.device != nil
            ? callTool("browser_network", command: "network", arguments: arguments, target: target)
            : callViaREPL("network", command: "network", arguments: arguments, target: target)
        if !parsed.has("--json"), let obj = OhmJSON.parseObject(reply) {
            let entries = obj["entries"] as? [[String: Any]] ?? []
            if entries.isEmpty { return print("No network entries.") }
            for entry in entries {
                let method = entry["method"] as? String ?? "GET"
                let status = (entry["status"] as? NSNumber).map { "\($0.intValue)" } ?? "-"
                let url = entry["url"] as? String ?? ""
                let err = (entry["errorText"] as? String).map { "  ERROR: \($0)" } ?? ""
                print("\(status)\t\(method)\t\(url)\(err)")
            }
        } else {
            print(reply)
        }
    }

    private static func handleInspect(_ args: [String], target: OhmLiveTarget) {
        let usage = "Usage: ohm inspect [--tab <id>] [--ref <ref>] [--selector <css>] [--x <n> --y <n>] [--json]"
        let parsed = parseFlags(
            args, bools: ["--json"], valued: ["--tab", "--ref", "--selector", "--x", "--y"], strict: true,
            usage: usage)
        var arguments: [String: Any] = [:]
        parsed.copy(strings: ["--tab": "tabID", "--ref": "ref", "--selector": "selector"], to: &arguments)
        if let rawX = parsed.value("--x") {
            guard let x = Double(rawX), x.isFinite else { fail("ohm inspect: invalid --x '\(rawX)'", code: 2) }
            arguments["x"] = x
        }
        if let rawY = parsed.value("--y") {
            guard let y = Double(rawY), y.isFinite else { fail("ohm inspect: invalid --y '\(rawY)'", code: 2) }
            arguments["y"] = y
        }
        guard (arguments["x"] == nil) == (arguments["y"] == nil),
            arguments["ref"] != nil || arguments["selector"] != nil || arguments["x"] != nil
        else { fail(usage, code: 2) }
        let reply =
            target.device != nil
            ? callTool("browser_inspect", command: "inspect", arguments: arguments, target: target)
            : callViaREPL("inspect", command: "inspect", arguments: arguments, target: target)
        if !parsed.has("--json"), let obj = OhmJSON.parseObject(reply) {
            if obj["found"] as? Bool == false {
                return print(obj["error"] as? String ?? "Element not found.")
            }
            if let component = obj["componentName"] as? String {
                let fw = (obj["framework"] as? String).map { " [\($0)]" } ?? ""
                print("Component: \(component)\(fw)")
            }
            if let source = obj["source"] as? [String: Any], let file = source["file"] as? String {
                let line = (source["line"] as? NSNumber).map { ":\($0.intValue)" } ?? ""
                let col = (source["column"] as? NSNumber).map { ":\($0.intValue)" } ?? ""
                print("Source:    \(file)\(line)\(col)")
            }
            if let sel = obj["selector"] as? String { print("Selector:  \(sel)") }
            if let contrast = obj["contrast"] as? [String: Any], let ratio = contrast["ratio"] as? NSNumber {
                let aa = (contrast["aa"] as? Bool) == true ? "AA pass" : "AA fail"
                print("Contrast:  \(ratio):1 (\(aa))")
            }
            if let html = obj["outerHTML"] as? String { print("HTML:      \(html)") }
        } else {
            print(reply)
        }
    }

    private static let actVerbs: Set<String> = [
        "click", "doubleclick", "rightclick", "drag", "fill", "type", "press", "select", "hover", "focus", "scroll",
        "upload", "accept", "dismiss",
    ]

    private static func handleAct(_ args: [String], target: OhmLiveTarget) {
        let usage =
            "Usage: ohm act (<ref> | --selector <css> | --role <role> [--name <text>] | --name <text>) <click|fill|type|press|select|hover|focus|scroll|upload> [text|path...] [--path <file>]... [--tab <id>] [--json]"
        let parsed = parseFlags(
            args, bools: ["--json"], valued: ["--tab", "--path", "--file", "--selector", "--role", "--name"],
            aliases: ["--file": "--path"], usage: usage)
        let hasQuery =
            parsed.value("--selector") != nil || parsed.value("--role") != nil || parsed.value("--name") != nil
        let ref: String?
        let action: String
        let extra: [String]
        if hasQuery {
            guard !parsed.positional.isEmpty else { fail(usage, code: 2) }
            if parsed.positional.count >= 2 && !actVerbs.contains(parsed.positional[0].lowercased()) {
                ref = parsed.positional[0]
                action = parsed.positional[1]
                extra = Array(parsed.positional.dropFirst(2))
            } else {
                ref = nil
                action = parsed.positional[0]
                extra = Array(parsed.positional.dropFirst(1))
            }
        } else {
            guard parsed.positional.count >= 2 else { fail(usage, code: 2) }
            ref = parsed.positional[0]
            action = parsed.positional[1]
            extra = Array(parsed.positional.dropFirst(2))
        }
        var arguments: [String: Any] = ["action": action, "returnSnapshot": true]
        if let ref { arguments["ref"] = ref }
        parsed.copy(
            strings: ["--tab": "tabID", "--selector": "selector", "--role": "role", "--name": "name"], to: &arguments)
        let text = extra.isEmpty ? nil : extra.joined(separator: " ")
        if action.lowercased() == "upload" {
            let explicit = parsed.all("--path").map { resolvedAbsolutePath($0, expandTilde: true) }
            let resolved = explicit.isEmpty ? extra.map { resolvedAbsolutePath($0, expandTilde: true) } : explicit
            let isPaths =
                !explicit.isEmpty
                || (!resolved.isEmpty && resolved.allSatisfy(FileManager.default.fileExists(atPath:)))
            if isPaths {
                arguments["paths"] = resolved
                if !explicit.isEmpty, let text { arguments["text"] = text }
            } else if let text {
                arguments["text"] = text
            }
        } else if let text {
            arguments["text"] = text
        }
        let reply = callTool("browser_act", command: "act", arguments: arguments, target: target)
        let obj = OhmJSON.parseObject(reply)
        let ok = (obj?["ok"] as? Bool) ?? true
        if parsed.has("--json") {
            print(reply)
            if !ok { exit(1) }
            return
        }
        if !ok {
            let reason =
                (obj?["detail"] as? String) ?? (obj?["error"] as? String) ?? (obj?["message"] as? String) ?? reply
            fail("ohm act: \(reason)")
        }
        guard let obj else { return print(reply) }
        if (obj["title"] as? String)?.isEmpty == false || (obj["url"] as? String)?.isEmpty == false {
            printPageHeader(obj)
        }
        let diff = (obj["diff"] as? String) ?? ""
        let tree = (obj["tree"] as? String) ?? ""
        guard diff.isEmpty, tree.isEmpty else { return print(diff.isEmpty ? tree : diff) }
        if obj["unchanged"] as? Bool == true { return print("(no change)") }
        let told = [obj["target"], obj["detail"]].compactMap { $0 as? String }.first { !$0.isEmpty }
        print(told ?? "ok")
    }

    private static func handleScreenshot(_ args: [String], target: OhmLiveTarget) {
        let parsed = parseFlags(
            args, bools: ["--annotated", "--json", "--full-page"],
            valued: ["--tab", "--format", "--out", "--width", "--color-scheme", "--ref", "--selector", "--part"],
            strict: true,
            usage:
                "Usage: ohm screenshot [--tab <id>] [--annotated] [--full-page [--part <n>] | --ref <ref> | --selector <css>] [--width <px>] [--color-scheme light|dark] [--format jpeg|png] [--out <path>] [--json]"
        )
        var arguments: [String: Any] = [
            "annotated": parsed.has("--annotated"), "format": parsed.value("--format")?.lowercased() ?? "png",
        ]
        parsed.copy(
            strings: ["--tab": "tabID", "--ref": "ref", "--selector": "selector"],
            bools: ["--full-page": "fullPage"], to: &arguments)
        if let raw = parsed.value("--part") {
            guard parsed.has("--full-page"), let part = Int(raw), part > 0 else {
                fail("ohm screenshot: --part requires --full-page and a positive integer", code: 2)
            }
            arguments["part"] = part
        }
        if let rawWidth = parsed.value("--width") {
            guard let width = Int(rawWidth), width >= 240, width <= 3840 else {
                fail("ohm screenshot: --width must be an integer between 240 and 3840", code: 2)
            }
            arguments["width"] = width
        }
        if let rawScheme = parsed.value("--color-scheme")?.lowercased() {
            guard rawScheme == "light" || rawScheme == "dark" else {
                fail("ohm screenshot: --color-scheme must be 'light' or 'dark'", code: 2)
            }
            arguments["colorScheme"] = rawScheme
        }
        // Another device sends the picture alone, saved only here.
        if !parsed.has("--annotated"), target.device == nil { arguments["show"] = true }
        let reply = callTool("browser_screenshot", command: "screenshot", arguments: arguments, target: target)
        guard let obj = OhmJSON.parseObject(reply),
            let b64 = (obj["base64PNG"] as? String) ?? (obj["base64JPEG"] as? String),
            let data = Data(base64Encoded: b64)
        else { return print(reply) }
        let isPNG = obj["base64PNG"] is String
        let destination =
            parsed.value("--out")
            ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-screenshot-\(UUID().uuidString.prefix(8)).\(isPNG ? "png" : "jpg")").path
        do {
            try data.write(to: URL(fileURLWithPath: destination), options: .atomic)
            chmod(destination, 0o600)
        } catch { fail("ohm screenshot: \(error)") }
        var result: [String: Any] = [
            "path": destination, "byteCount": data.count,
            "mimeType": isPNG ? "image/png" : "image/jpeg", "tabID": (obj["tabID"] as? String) ?? "",
        ]
        for key in ["engine", "fallbackNote", "parts"] { result[key] = obj[key] }
        if let markdown = obj["markdown"] as? String, !markdown.isEmpty { result["markdown"] = markdown }
        printJSONOr(parsed.has("--json"), result) { print(destination) }
    }

    // MARK: - Devices, Sync & Services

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
            let devices =
                (try? Data(contentsOf: base.appendingPathComponent("Ohm/DeviceLink/paired.json")))
                .flatMap { try? isoDecoder.decode([LinkedDevice].self, from: $0) } ?? []
            if asJSON { return printJSON(devices) }
            if devices.isEmpty {
                return print(
                    "No linked devices. Pair a Mac or iPhone in Ohm Settings -> Devices (or run `ohm devices pair`).")
            }
            print("ID\tNAME\tKIND\tACCESS\tROUTE")
            for device in devices {
                let scope = device.grantedScope >= .approve ? "ask+tabs" : "tabs-only"
                print(
                    "\(device.id.uuidString)\t\(device.name)\t\(device.kind.rawValue)\t\(scope)\t\(device.routes.first?.endpoint ?? "bonjour")"
                )
            }
            print(
                "\nPass any device name or ID to --device, e.g. `ohm --device \"<name|id>\" tabs`."
            )
            return
        }
        func control(_ payload: [String: Any], allowDaemon: Bool = false) throws -> [String: Any] {
            try appControl(payload, command: "devices", action: action, target: target, allowDaemon: allowDaemon)
        }
        func requireCount(_ n: Int, _ usage: String) { if rest.count < n { fail(usage, code: 2) } }
        do {
            switch action {
            case "host":
                guard rest.contains("--on") || rest.contains("--off") else {
                    fail("Usage: ohm devices host --on | --off [--json]", code: 2)
                }
                let enabled = rest.contains("--on")
                let reply = try control(["action": "host", "enabled": enabled])
                printJSONOr(asJSON, reply) {
                    print(
                        (reply["isHosting"] as? Bool ?? enabled)
                            ? "Other devices can connect to this Mac." : "Other devices can’t connect to this Mac.")
                }
            case "pair":
                if let inviteURL = rest.first {
                    let reply = try control(["action": "pair", "url": inviteURL])
                    printJSONOr(asJSON, reply) {
                        if let device = reply["device"] as? [String: Any], let name = device["name"] as? String {
                            print(
                                "Paired with \(name)\((device["activeRoute"] as? String).map { " via \($0)" } ?? "").")
                        } else {
                            print("Paired.")
                        }
                    }
                } else {
                    let reply = try control(["action": "pair", "autoHost": true], allowDaemon: true)
                    printJSONOr(asJSON, reply) {
                        if let url = reply["url"] as? String, !url.isEmpty { print("Invite link:  \(url)") }
                        if let ts = (reply["tailscaleDNS"] as? String) ?? (reply["tailscaleIPv4"] as? String) {
                            print("Tailscale:    \(ts)\((reply["listeningPort"] as? Int).map { ":\($0)" } ?? "")")
                        }
                    }
                }
            case "access":
                requireCount(2, "Usage: ohm devices access <device> tabs|ask [--json]")
                let reply = try control(["action": "access", "device": rest[0], "access": rest[1]])
                printJSONOr(asJSON, reply) { print("Updated access for \(rest[0]) to \(rest[1]).") }
            case "revoke":
                requireCount(1, "Usage: ohm devices revoke <device> [--json]")
                let reply = try control(["action": "revoke", "device": rest[0]])
                printJSONOr(asJSON, reply) { print("Revoked \(rest[0]).") }
            case "tabs":
                requireCount(1, "Usage: ohm devices tabs <device> [--json]")
                print(OhmJSON.prettyString(try control(["action": "tabs", "device": rest[0]], allowDaemon: true)))
            case "open":
                requireCount(2, "Usage: ohm devices open <device> <url> [--json]")
                let reply = try control(["action": "open", "device": rest[0], "url": rest[1]], allowDaemon: true)
                printJSONOr(asJSON, reply) { print("Sent \(rest[1]) to \(rest[0]).") }
            case "stop":
                requireCount(2, "Usage: ohm devices stop <device> <session-id> [--json]")
                let sid = requireUUID(rest[1], context: "ohm devices stop", label: "session ID")
                let reply = try control(
                    ["action": "stop", "device": rest[0], "sessionID": sid.uuidString], allowDaemon: true)
                printJSONOr(asJSON, reply) { print("Stopped session \(rest[1]) on \(rest[0]).") }
            case "send", "steer":
                let usage =
                    action == "steer"
                    ? "Usage: ohm devices steer <device> <session-id> <prompt>"
                    : "Usage: ohm devices send <device> <prompt> [--cwd <path>] [--session <id>]"
                let parsed = parseFlags(rest, valued: ["--cwd", "--session"], usage: usage)
                let minArgs = action == "steer" ? 3 : 2
                guard parsed.positional.count >= minArgs else { fail(usage, code: 2) }
                let sessionID = action == "steer" ? parsed.positional[1] : parsed.value("--session")
                var payload: [String: Any] = [
                    "action": action, "device": parsed.positional[0],
                    "prompt": parsed.positional.dropFirst(minArgs - 1).joined(separator: " "),
                ]
                parsed.copy(strings: ["--cwd": "cwd"], to: &payload)
                if let sessionID {
                    payload["sessionID"] =
                        requireUUID(sessionID, context: "ohm devices \(action)", label: "session ID").uuidString
                }
                print(OhmJSON.prettyString(try control(payload, allowDaemon: true)))
            default:
                fail(
                    "Usage: ohm devices list | host --on|--off | pair [<invite-url>] | access <device> tabs|ask | revoke <device> | tabs <device> | open <device> <url> | send <device> <prompt> | steer <device> <session-id> <prompt> | stop <device> <session-id>",
                    code: 2)
            }
        } catch { fail("ohm devices: \(error)") }
    }

    private static func handleSync(_ args: [String], target: OhmLiveTarget) {
        let usage = "Usage: ohm sync [status] | on | off [--json]"
        let parsed = parseFlags(args, bools: ["--json"], usage: usage)
        guard parsed.positional.count < 2,
            let action = ["status", "on", "off"].first(where: { $0 == parsed.positional.first ?? "status" })
        else { fail(usage, code: 2) }
        do {
            let request: [String: Any] =
                action == "status" ? ["action": action] : ["action": "sync", "enabled": action == "on"]
            let reply = try appControl(request, command: "sync", action: action, target: target)
            printJSONOr(parsed.has("--json"), reply) {
                let isOn = reply["sync"] as? Bool == true
                print(isOn ? "Sync is on. \(reply["syncStatus"] as? String ?? "")" : "Sync is off.")
                for device in reply["paired"] as? [[String: Any]] ?? [] {
                    let state = device["isConnected"] as? Bool == true ? "connected" : "not connected"
                    print("  \(device["name"] as? String ?? "?")\t\(state)")
                }
            }
        } catch { fail("ohm sync: \(error)") }
    }

    private static func handleAdBlocker(_ args: [String], target: OhmLiveTarget) {
        let usage =
            "Usage: ohm adblock [status | lists | rules | on | off | update | add <url|file>... | enable <list>... | disable <list>... | remove <list>... | rule <filter>... | pause <site>... | resume <site>...] [--json]"
        let parsed = parseFlags(args, bools: ["--json"], usage: usage)
        var words = parsed.positional
        let verb = words.isEmpty ? "status" : words.removeFirst()
        let reads = ["status", "lists", "rules"].contains(verb)
        let takesNothing = reads || ["on", "off", "update"].contains(verb)
        guard takesNothing || ["add", "enable", "disable", "remove", "rule", "pause", "resume"].contains(verb),
            takesNothing == words.isEmpty
        else { fail(usage, code: 2) }
        func call(_ verb: String, _ words: [String], text: String? = nil) throws -> [String: Any] {
            var request: [String: Any] = ["action": "adblock", "verb": verb, "words": words]
            if let text { request["text"] = text }
            return try appControl(request, command: "adblock", action: verb, target: target, timeoutSeconds: 180)
        }
        do {
            var reply: [String: Any] = [:]
            if verb == "add" {
                for word in words {
                    let file = URL(filePath: (word as NSString).expandingTildeInPath)
                    reply =
                        FileManager.default.fileExists(atPath: file.path)
                        ? try call(
                            verb, [file.deletingPathExtension().lastPathComponent],
                            text: String(decoding: Data(contentsOf: file), as: UTF8.self))
                        : try call(verb, [word])
                }
            } else {
                reply = try call(reads ? "status" : verb, words)
            }
            printJSONOr(parsed.has("--json"), reply) {
                let rules = reply["rules"] as? [String] ?? []
                let lists = reply["lists"] as? [[String: Any]] ?? []
                switch verb {
                case "rules", "rule": print(rules.joined(separator: "\n"))
                case "lists", "add", "remove":
                    for list in lists where verb == "lists" || list["isAdded"] as? Bool == true {
                        let notes = [list["group"], list["url"], list["note"]].compactMap { $0 as? String }
                        print(
                            "\(list["isOn"] as? Bool == true ? "on " : "off") \(list["name"] as? String ?? "?")\t\(notes.joined(separator: "  "))"
                        )
                    }
                default:
                    let paused = reply["pausedSites"] as? [String] ?? []
                    print("The Ad Blocker is \(reply["isOn"] as? Bool == true ? "on" : "off").")
                    print("  \(lists.count { $0["isOn"] as? Bool == true }) of \(lists.count) filter lists on")
                    print("  \(rules.count) of your own filters")
                    print("  Paused on \(paused.isEmpty ? "no sites" : paused.joined(separator: ", "))")
                }
            }
        } catch { fail("ohm adblock: \(error)") }
    }

    private static func handleService(_ args: [String]) {
        let usage = "Usage: ohm service install [--binary <path>] | uninstall | status [--json]"
        guard let action = args.first else { fail(usage, code: 2) }
        let rest = Array(args.dropFirst())
        let manager = OhmServiceManager()
        do {
            switch action {
            case "install":
                let parsed = parseFlags(rest, valued: ["--binary"], usage: usage)
                guard let binary = OhmServiceManager.resolveDaemonBinary(explicit: parsed.value("--binary")) else {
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
                if rest.contains("--json") { return printJSON(status) }
                let state =
                    status.isRunning
                    ? "running\(status.pid.map { " (pid \($0))" } ?? "")"
                    : (status.isInstalled ? "installed (stopped)" : "not installed")
                print("ohmd (\(status.label)): \(state)")
                if let binary = status.binaryPath { print("Binary: \(binary)") }
                print("Plist:  \(tildePath(status.plistPath))")
            default: fail(usage, code: 2)
            }
        } catch { fail("ohm service: \(error.localizedDescription)") }
    }

    private static func handleSkills(_ args: [String]) {
        let command: OhmCLISkillsCommand
        do { command = try OhmCLIArgParser.parseSkills(args) } catch { fail("\(error)", code: 2) }
        func resolveClient(_ raw: String, allowAgents: Bool) -> (id: String, client: ExternalAgentClient?) {
            if allowAgents && raw.lowercased() == "agents" { return ("agents", nil) }
            guard let client = ExternalAgentClient(argument: raw) else {
                let choices = allowAgents ? "agents, " : ""
                fail(
                    "ohm skills: unknown target '\(raw)'. Use \(choices)claude, codex, cursor, opencode, agy, pi, windsurf, or zed.",
                    code: 2)
            }
            return (client.rawValue, client)
        }
        do {
            switch command {
            case .installAuto: printSkillStatuses(try ExternalAgentSetup.installSkillsAuto())
            case .install(let rawTarget, let force):
                let detected: Set<ExternalAgentClient>? = rawTarget.flatMap {
                    resolveClient($0, allowAgents: false).client.map { [$0] }
                }
                let statuses = try ExternalAgentSetup.installSkillsAuto(detectedAgents: detected)
                printSkillStatuses(statuses)
                if force {
                    for status in statuses where status.state == .edited || status.state == .foreign {
                        fputs(
                            "ohm skills: kept \(tildePath(status.destinationPath)) (\(status.state.rawValue)); move it aside to replace it.\n",
                            stderr)
                    }
                }
            case .uninstall(let rawTarget):
                let ids = rawTarget.map { Set([resolveClient($0, allowAgents: true).id]) }
                printSkillStatuses(try ExternalAgentSetup.uninstallSkills(targetIDs: ids))
            case .status(let asJSON):
                let statuses = ExternalAgentSetup.skillsStatus()
                if asJSON { printJSON(statuses) } else { printSkillStatuses(statuses) }
            }
        } catch { fail("ohm skills: \(error.localizedDescription)") }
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

    // MARK: - Scripting, Computer & Sign-In

    /// Always runs in the live app: a script drives real tabs, which the local sandbox of `ohm repl` doesn't have.
    private static func handleBrowse(_ args: [String], target: OhmLiveTarget) {
        let script: OhmCLIBrowseScript
        do { script = try OhmCLIArgParser.parseBrowse(args) } catch { fail("\(error)", code: 2) }
        let code: String
        switch script.source {
        case .code(let inline): code = inline
        case .file(let path):
            do { code = try String(contentsOfFile: path, encoding: .utf8) } catch {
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
        let reply = callTool(
            "browser_repl", command: "browse", arguments: ["code": script.wrapped(code)], target: target)
        let (logs, valueJSON) = OhmCLIBrowseScript.splitReply(reply)
        if let logs { fputs(logs + "\n", stderr) }
        print(valueJSON)
    }

    private static func handleComputer(_ args: [String], target: OhmLiveTarget) {
        let command: OhmCLIComputerCommand = parseOrFail("ohm computer") { try OhmCLIArgParser.parseComputer(args) }
        let reply = callTool("computer", command: "computer", arguments: command.toolArguments, target: target)
        if command.action == .state, command.arguments["picture"]?.boolValue == true,
            let path = OhmJSON.parseObject(reply)?["path"] as? String
        {
            print(path)
        } else {
            print(reply)
        }
    }

    private static func handleSignIn(_ args: [String], target: OhmLiveTarget) {
        let arguments: [String: Any] = parseOrFail("ohm sign-in") { try OhmCLIArgParser.parseSignIn(args) }
        print(callTool("browser_login", command: "sign-in", arguments: arguments, target: target))
    }

    // MARK: - Simulators, Devices & Schedule

    private static func handleDevice(_ args: [String]) async {
        let parsed = parseFlags(
            args,
            bools: ["--json", "--refresh", "--no-physical", "--snapshot", "--interactive", "--no-diff", "--shutdown"],
            valued: [
                "--owner", "--depth", "--ref", "--x", "--y", "--x2", "--y2", "--duration", "--text", "--code",
                "--button", "--orientation", "--url", "--bundle-id", "--path", "--appearance", "--lat", "--lon",
                "--last", "--lines", "--max-chars", "--filter", "--max-width", "--format", "--out",
            ],
            usage: usage(for: "device"))
        let sub = parsed.positional.first ?? "list"
        let asJSON = parsed.has("--json")
        let controller = OhmDeviceController()
        func requireID() -> String {
            guard parsed.positional.count > 1 else { fail("ohm device \(sub): missing device id.", code: 2) }
            return parsed.positional[1]
        }
        do {
            switch sub {
            case "list":
                let report = await controller.listDevices(
                    forceRefresh: parsed.has("--refresh"), includePhysical: !parsed.has("--no-physical"))
                if asJSON { return printJSON(report) }
                if report.devices.isEmpty { return print("No simulators, emulators, or devices found.") }
                for d in report.devices {
                    let ver = d.osVersion.map { " \($0)" } ?? ""
                    let lease = report.activeLeases[d.id].map { " [lease: \($0.joined(separator: ","))]" } ?? ""
                    print("\(d.id)\t\(d.platform.rawValue)\(ver)\t\(d.state.rawValue)\t\(d.name)\(lease)")
                }
            case "open":
                let opened = try await controller.openDevice(id: requireID(), owner: parsed.value("--owner") ?? "cli")
                if asJSON { return printJSON(opened) }
                print("\(opened.device.id) (\(opened.device.name)) \(opened.device.state.rawValue)")
                if parsed.has("--snapshot") {
                    print(try await controller.snapshot(deviceID: opened.device.id, diffFromPrevious: false).text)
                }
            case "snapshot":
                let snap = try await controller.snapshot(
                    deviceID: requireID(), interactiveOnly: parsed.has("--interactive"),
                    diffFromPrevious: !parsed.has("--no-diff"),
                    maxDepth: parsed.requireInt("--depth", context: "ohm device snapshot"))
                if asJSON { return printJSON(snap) }
                print(snap.text)
            case "act":
                let id = requireID()
                guard parsed.positional.count > 2 else { fail("ohm device act: missing action.", code: 2) }
                let action = try parseCLIDeviceAction(
                    parsed.positional[2], extra: Array(parsed.positional.dropFirst(3)), parsed: parsed)
                let res = try await controller.act(
                    deviceID: id, action: action, owner: parsed.value("--owner") ?? "cli")
                if asJSON { return printJSON(res) }
                print("\(res.ok ? "ok" : "failed") (\(res.method))\(res.note.map { ": \($0)" } ?? "")")
                if let out = res.output, !out.isEmpty { print(out) }
            case "logs":
                let entries = try await controller.logs(
                    deviceID: requireID(),
                    lastSeconds: parsed.requireInt("--last", context: "ohm device logs") ?? 30,
                    maxLines: parsed.requireInt("--lines", context: "ohm device logs") ?? 120,
                    maxChars: parsed.requireInt("--max-chars", context: "ohm device logs") ?? 8_000,
                    filter: parsed.value("--filter"))
                if asJSON { return printJSON(entries) }
                for e in entries { print(e.line) }
            case "screenshot":
                let format: ScreenshotFormat = parsed.value("--format")?.lowercased() == "png" ? .png : .jpeg
                let shot = try await controller.screenshot(
                    deviceID: requireID(),
                    maxWidth: parsed.requireInt("--max-width", context: "ohm device screenshot") ?? 1_024,
                    format: format)
                let outPath =
                    parsed.value("--out")
                    ?? FileManager.default.temporaryDirectory.appendingPathComponent(
                        "ohm-device-\(UUID().uuidString.prefix(8)).\(shot.format == .png ? "png" : "jpg")"
                    ).path
                try shot.data.write(to: URL(fileURLWithPath: outPath), options: .atomic)
                printJSONOr(
                    asJSON,
                    [
                        "deviceId": shot.deviceID, "path": outPath, "width": shot.width, "height": shot.height,
                        "byteCount": shot.data.count, "mimeType": shot.mimeType,
                    ]
                ) { print(outPath) }
            case "close":
                let id = requireID()
                let requestShutdown = parsed.has("--shutdown")
                let didShutdown = try await controller.closeDevice(
                    id: id, owner: parsed.value("--owner") ?? "cli", forceShutdown: requestShutdown)
                if requestShutdown && !didShutdown {
                    fail("ohm device: could not shut down '\(id)' (no Ohm-booted lease or device not found).")
                }
                printJSONOr(asJSON, ["ok": true, "deviceId": id, "shutdown": didShutdown]) {
                    print(didShutdown ? "shut down \(id)" : "closed \(id)")
                }
            default: fail("ohm device: unknown subcommand '\(sub)'. Run `ohm device --help`.", code: 2)
            }
        } catch { fail("ohm device: \(error)") }
    }

    private static func parseCLIDeviceAction(_ kind: String, extra: [String], parsed: ParsedFlags) throws
        -> OhmDeviceAction
    {
        let (x, y, ref) = (
            parsed.requireDouble("--x", context: "ohm device act"),
            parsed.requireDouble("--y", context: "ohm device act"),
            parsed.value("--ref")
        )
        let arg: (String) -> String = { parsed.value($0) ?? extra.first ?? "" }
        let text: (String) -> String = { parsed.value($0) ?? extra.joined(separator: " ") }
        func requireEnum<T: RawRepresentable>(_ raw: String?, _ message: String) throws -> T
        where T.RawValue == String {
            guard let raw, let value = T(rawValue: raw) else { throw AgentSessionRegistryError.invalidInput(message) }
            return value
        }
        switch kind {
        case "tap": return .tap(x: x, y: y, ref: ref)
        case "doubleTap", "doubletap": return .doubleTap(x: x, y: y, ref: ref)
        case "longPress", "longpress":
            return .longPress(
                x: x, y: y, ref: ref,
                durationMs: parsed.requireInt("--duration", context: "ohm device act") ?? 800)
        case "swipe":
            guard let x, let y,
                let x2 = parsed.requireDouble("--x2", context: "ohm device act"),
                let y2 = parsed.requireDouble("--y2", context: "ohm device act")
            else {
                throw AgentSessionRegistryError.invalidInput("swipe requires --x, --y, --x2, --y2")
            }
            return .swipe(
                x1: x, y1: y, x2: x2, y2: y2,
                durationMs: parsed.requireInt("--duration", context: "ohm device act") ?? 300)
        case "type": return .type(text: text("--text"))
        case "fill":
            guard let ref else { throw AgentSessionRegistryError.invalidInput("fill requires --ref") }
            return .fill(ref: ref, text: text("--text"))
        case "key": return .key(code: arg("--code"))
        case "button": return .button(try requireEnum(arg("--button"), "button requires a valid button name"))
        case "rotate": return .rotate(try requireEnum(arg("--orientation"), "rotate requires a valid orientation"))
        case "openURL", "openurl": return .openURL(arg("--url"))
        case "install": return .installApp(path: arg("--path"))
        case "launch": return .launchApp(bundleID: arg("--bundle-id"))
        case "terminate": return .terminateApp(bundleID: arg("--bundle-id"))
        case "appearance":
            return .setAppearance(try requireEnum(arg("--appearance"), "appearance requires light or dark"))
        case "location":
            guard let lat = parsed.requireDouble("--lat", context: "ohm device act"),
                let lon = parsed.requireDouble("--lon", context: "ohm device act")
            else {
                throw AgentSessionRegistryError.invalidInput("location requires --lat and --lon")
            }
            return .setLocation(latitude: lat, longitude: lon)
        case "pbcopy": return .pasteboardCopy(text("--text"))
        case "pbpaste": return .pasteboardPaste
        default: throw AgentSessionRegistryError.invalidInput("unknown device action '\(kind)'")
        }
    }

    private static func handleSchedule(_ args: [String], target: OhmLiveTarget) {
        let parsed = parseFlags(
            args, bools: ["--json", "--skip-if-busy", "--notify-only-if-action-needed", "--webhook"],
            valued: [
                "--title", "--prompt", "--every", "--at", "--weekdays", "--once", "--gate", "--gate-timeout", "--cwd",
                "--thread", "--provider", "--model", "--effort",
            ],
            usage: usage(for: "schedule"))
        let sub = parsed.positional.first ?? "list"
        func taskID() -> String {
            guard parsed.positional.count > 1 else {
                fail("ohm schedule \(sub): missing or invalid task UUID.", code: 2)
            }
            return requireUUID(parsed.positional[1], context: "ohm schedule \(sub)", label: "task UUID").uuidString
        }
        func applyTrigger(required: Bool, context: String) {
            let triggers =
                ["--at", "--once", "--every"].filter { parsed.value($0) != nil }.count
                + (parsed.has("--webhook") ? 1 : 0)
            guard required ? triggers == 1 : triggers <= 1 else {
                fail("Specify one of --every, --at, --once or --webhook.", code: 2)
            }
            guard triggers == 1 else { return }
            if parsed.has("--webhook") {
                payload["scheduleType"] = "webhook"
            } else if let secs = parsed.requireInt("--every", context: context) {
                guard secs >= OhmTaskSchedule.minimumIntervalSeconds else {
                    fail(
                        "\(context): --every must be at least \(OhmTaskSchedule.minimumIntervalSeconds)s.",
                        code: 2)
                }
                payload["scheduleType"] = "interval"
                payload["everySeconds"] = secs
            } else if let hhmm = parsed.value("--at") {
                let parts = hhmm.split(separator: ":").compactMap { Int($0) }
                guard parts.count == 2 else { fail("\(context): --at must be HH:MM.", code: 2) }
                payload["scheduleType"] = "fixed_time"
                payload["hour"] = parts[0]
                payload["minute"] = parts[1]
                if let rawDays = parsed.value("--weekdays") {
                    let tokens = rawDays.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                    let days = tokens.compactMap(Int.init)
                    guard !tokens.isEmpty, days.count == tokens.count else {
                        fail("\(context): invalid integer list for --weekdays: '\(rawDays)'", code: 2)
                    }
                    payload["weekdays"] = days
                }
            } else if let iso = parsed.value("--once"), ISO8601DateFormatter().date(from: iso) != nil {
                payload["scheduleType"] = "once"
                payload["runAt"] = iso
            } else {
                fail("Specify --every, --at HH:MM, --once <ISO-8601> or --webhook.", code: 2)
            }
        }
        var payload: [String: Any] = ["action": "schedule", "verb": sub]
        switch sub {
        case "list": break
        case "create":
            guard let title = parsed.value("--title"), let prompt = parsed.value("--prompt") else {
                fail("ohm schedule create: requires --title and --prompt.", code: 2)
            }
            payload["title"] = title
            payload["prompt"] = prompt
            applyTrigger(required: true, context: "ohm schedule create")
            payload["gateCommand"] = parsed.value("--gate")
            payload["gateTimeoutSeconds"] = parsed.requireInt("--gate-timeout", context: "ohm schedule create")
            payload["skipIfBusy"] = parsed.has("--skip-if-busy")
            payload["notifyOnlyIfActionNeeded"] = parsed.has("--notify-only-if-action-needed")
            payload["provider"] = parsed.value("--provider")
            payload["model"] = parsed.value("--model")
            payload["effort"] = parsed.value("--effort")
            if let thread = parsed.value("--thread") {
                payload["threadID"] =
                    requireUUID(thread, context: "ohm schedule create", label: "thread UUID").uuidString
            }
            if let cwd = parsed.value("--cwd") {
                payload["workspacePath"] =
                    URL(fileURLWithPath: (cwd as NSString).expandingTildeInPath).standardizedFileURL.path
            }
        case "update":
            payload["id"] = taskID()
            payload["title"] = parsed.value("--title")
            payload["prompt"] = parsed.value("--prompt")
            payload["provider"] = parsed.value("--provider")
            payload["model"] = parsed.value("--model")
            payload["effort"] = parsed.value("--effort")
            payload["gateCommand"] = parsed.value("--gate")
            payload["gateTimeoutSeconds"] = parsed.requireInt("--gate-timeout", context: "ohm schedule update")
            if parsed.has("--skip-if-busy") { payload["skipIfBusy"] = true }
            if parsed.has("--notify-only-if-action-needed") { payload["notifyOnlyIfActionNeeded"] = true }
            applyTrigger(required: false, context: "ohm schedule update")
            if let cwd = parsed.value("--cwd") {
                payload["workspacePath"] =
                    URL(fileURLWithPath: (cwd as NSString).expandingTildeInPath).standardizedFileURL.path
            }
        case "pause", "resume", "delete": payload["id"] = taskID()
        case "run":
            payload["verb"] = "run_now"
            payload["id"] = taskID()
        default: fail("ohm schedule: unknown subcommand '\(sub)'. Run `ohm schedule --help`.", code: 2)
        }
        let reply: [String: Any]
        do {
            reply = try appControl(payload, command: "schedule", action: sub, target: target)
        } catch OhmSocketClientError.notRunning {
            fail(
                "ohm schedule: Ohm must be running to manage scheduled tasks. "
                    + "Open Ohm and turn on Command Line access in Ohm Settings → Advanced → Command Line.")
        } catch { fail("ohm schedule: \(error)") }
        printJSONOr(parsed.has("--json"), reply) {
            switch sub {
            case "list":
                let rows = reply["tasks"] as? [[String: Any]] ?? []
                if rows.isEmpty { return print("No scheduled tasks.") }
                for row in rows {
                    let status =
                        (row["lastStatus"] as? String) == "failed"
                        ? "failed" : ((row["enabled"] as? Bool ?? false) ? "on" : "paused")
                    let note = (row["lastStatusNote"] as? String).map { " (\($0))" } ?? ""
                    let model = [row["providerID"] as? String, row["modelID"] as? String].compactMap { $0 }.joined(
                        separator: "/")
                    let modelCol = model.isEmpty ? "" : "\t\(model)"
                    print(
                        "\(row["id"] as? String ?? "?")\t\(status)\t\((row["webhookUrl"] as? String) ?? (row["nextRunAt"] as? String) ?? "-")\(modelCol)\t\(row["title"] as? String ?? "")\(note)"
                    )
                }
            case "create", "update":
                print((reply["id"] as? String) ?? OhmJSON.prettyString(reply))
                if let task = reply["task"] as? [String: Any], let url = task["webhookUrl"] as? String { print(url) }
            case "pause", "resume", "delete": print("\(sub)d \(payload["id"] ?? "")")
            case "run":
                let status = (reply["status"] as? String) ?? "unknown"
                print("\((payload["id"] as? String) ?? "")\t\(status)")
                if let note = reply["lastStatusNote"] as? String, !note.isEmpty { print(note) }
                if status == OhmScheduledTaskStatus.failed.rawValue { exit(1) }
            default: print(OhmJSON.prettyString(reply))
            }
        }
    }

    // MARK: - Memory, Activity & Doctor

    private static func handleMemory(_ args: [String]) async {
        let usage =
            "Usage: ohm memory search <query> | list | show <file-or-id> | path [--space <id>] [--json] [--incognito]"
        guard let action = args.first else { fail(usage, code: 2) }
        if action == "activity" { return await handleActivity(Array(args.dropFirst())) }
        let parsed = parseFlags(
            Array(args.dropFirst()), bools: ["--incognito", "--json"], valued: ["--space"],
            usage: usage, missingValueContext: "ohm memory")
        if action == "path" { return print(MemoryVault.defaultRootDirectory.path) }
        let isPrivate = parsed.has("--incognito")
        let vault = makeMemoryVault()
        let context = MemoryAccessContext(spaceID: parsed.value("--space"), isPrivateSpace: isPrivate)
        do {
            if !isPrivate, action == "list" || action == "search" {
                _ = try? await vault.refreshIndex(context: context)
            }
            switch action {
            case "list":
                let now = Date()
                let files =
                    try await vault.noteSummaries(context: context).filter { $0.isDeliverableApproved(at: now) }
                    .map(\.relativePath)
                if parsed.has("--json") { printJSON(files) } else { for file in files { print(file) } }
            case "show":
                guard let target = parsed.positional.first else { fail("Usage: ohm memory show <file-or-id>", code: 2) }
                if isPrivate { fail("ohm memory: memory is off with --incognito.") }
                _ = try? await vault.refreshIndex(context: context)
                let text: String? =
                    if let notePath = MemoryNotePath(relativePath: target) {
                        try await vault.readApprovedNote(at: notePath.relativePath, context: context)
                            .map { String(decoding: $0.data, as: UTF8.self) }
                    } else {
                        try await vault.readApprovedNote(blockID: target, context: context)
                            .map { String(decoding: $0.data, as: UTF8.self) }
                    }
                guard let text else {
                    fail("ohm memory: no memory note '\(target)'. Run `ohm memory list` to see them.")
                }
                print(text)
            case "search":
                let query = parsed.positional.joined(separator: " ")
                guard !query.isEmpty else { fail("Usage: ohm memory search <query>", code: 2) }
                let hits = try await vault.recall(query: query, context: context)
                if parsed.has("--json") {
                    printJSON(hits)
                } else {
                    for hit in hits { print("[\(hit.pathOrURL) ^\(hit.id)] \(hit.snippet)") }
                }
            default: fail(usage, code: 2)
            }
        } catch { fail("ohm memory: \(error)") }
    }

    private static func handleActivity(_ args: [String]) async {
        let usage =
            "Usage: ohm activity recent|search <query>|status|on|off|clear [--app <name>] [--limit N] [--since-hours H] [--json] [--incognito]"
        let action = args.first ?? "recent"
        let parsed = parseFlags(
            args.isEmpty ? [] : Array(args.dropFirst()),
            bools: ["--json", "--incognito", "--yes"],
            valued: ["--app", "--limit", "--since-hours", "--older-than-hours"],
            usage: usage, missingValueContext: "ohm activity")
        let asJSON = parsed.has("--json")
        let limit =
            parsed.value("--limit").map {
                parsePositive($0, flag: "--limit", type: "integer", context: "ohm activity", parse: Int.init)
            } ?? 20
        let hoursAgo: (String) -> Date? = { flag in
            parsed.value(flag).map {
                Date().addingTimeInterval(
                    -parsePositive($0, flag: flag, type: "number", context: "ohm activity", parse: Double.init) * 3_600)
            }
        }
        let since = hoursAgo("--since-hours")
        let olderThan = hoursAgo("--older-than-hours")
        let context = MemoryAccessContext(spaceID: nil, isPrivateSpace: parsed.has("--incognito"))
        let appFilter = parsed.value("--app")
        do {
            switch action {
            case "recent":
                let blockRows = try await ContextBlockStore.shared.recent(
                    limit: limit, since: since, app: appFilter, context: context)
                printContextRevisions(
                    blockRows, asJSON: asJSON, emptyMessage: "No recorded activity.", includeSummary: true)
            case "search":
                let query = parsed.positional.joined(separator: " ")
                guard !query.isEmpty else { fail("Usage: ohm activity search <query>", code: 2) }
                let blockHits = try await ContextBlockStore.shared.search(
                    query: query, limit: limit, since: since, app: appFilter, context: context)
                printContextRevisions(
                    blockHits.map(\.revision), asJSON: asJSON, emptyMessage: "No matching activity.",
                    includeSummary: true)
            case "status":
                let prefs = ActivityWatcherPreferences.load()
                let blockStats = try await ContextBlockStore.shared.stats()
                if asJSON {
                    struct StatusPayload: Encodable {
                        let enabled: Bool
                        let menuBarItem: Bool
                        let screenTextCapture: Bool
                        let retentionDays: Int
                        let contextStats: ContextStoreStats
                    }
                    printJSON(
                        StatusPayload(
                            enabled: prefs.isEnabled, menuBarItem: prefs.showsMenuBarItem,
                            screenTextCapture: prefs.screenTextCaptureEnabled,
                            retentionDays: prefs.retentionPeriod.days, contextStats: blockStats))
                } else {
                    print(
                        "Context Awareness: \(prefs.isEnabled ? "on" : "off") (menu bar: \(prefs.showsMenuBarItem ? "on" : "off"), retention: \(prefs.retentionPeriod.days)d, entries: \(blockStats.revisionCount), blocks: \(blockStats.blockCount), size: \(blockStats.databaseBytes) B)"
                    )
                }
            case "on", "off":
                var prefs = ActivityWatcherPreferences.load()
                prefs.isEnabled = (action == "on")
                if action == "on" { prefs.showsMenuBarItem = true }
                prefs.save()
                print("Context Awareness \(prefs.isEnabled ? "enabled" : "disabled").")
            case "clear":
                guard parsed.has("--yes") else {
                    fail("Usage: ohm activity clear [--older-than-hours H] --yes", code: 2)
                }
                if let olderThan {
                    let contextCleared = try await ContextBlockStore.shared.delete(olderThan: olderThan)
                    print("Cleared \(contextCleared) activity rows.")
                } else {
                    try await ContextBlockStore.shared.delete(since: nil)
                    print("Cleared all context revisions.")
                }
            default: fail(usage, code: 2)
            }
        } catch { fail("ohm activity: \(error)") }
    }

    private static func handleDoctor(_ args: [String], target: OhmLiveTarget) {
        let parsed = parseFlags(args, bools: ["--json"], strict: true, usage: "Usage: ohm doctor [--json]")
        let report = HarnessDiscovery.scan(checkAuth: true)
        let binaryPath = resolveBinaryPath(override: nil)
        let socketURL = target.socketPath.map(URL.init(fileURLWithPath:)) ?? OhmUnixMCPServer.defaultSocketURL
        let doctor = ExternalAgentSetup().doctor(expectedBinaryPath: binaryPath, socketURL: socketURL)
        if parsed.has("--json") { return printJSON(doctor) }
        let linkDesc =
            switch doctor.cliLink {
            case .missing: "missing (run `ohm connect --install all`)"
            case .linked(let target, let isBroken): isBroken ? "broken -> \(target)" : "ok -> \(target)"
            case .linkedElsewhere(let target, let isBroken):
                isBroken ? "broken (stale Ohm link) -> \(target)" : "linked elsewhere -> \(target)"
            case .foreign(let target, _): "foreign symlink -> \(target)"
            case .occupied: "occupied (not a symlink)"
            }
        print("Ohm Metaharness Doctor")
        print("Login Shell: \(report.loginShell)")
        print("Discovery PATH entries: \(report.discoveryPATH.count)")
        print("CLI Link (~/.local/bin/ohm): \(linkDesc)")
        print("~/.local/bin on PATH: \(doctor.cliOnPath ? "yes" : "no (add export PATH=\"$HOME/.local/bin:$PATH\")")")
        print(
            "Live Socket: \(doctor.socketReachable ? "reachable" : (doctor.socketExists ? "stale/unreachable" : "not running")) (\(doctor.socketPath))"
        )
        print("MCP Clients:")
        for c in doctor.clients {
            let mcpState =
                c.isRegistered
                ? (c.isCurrent(binaryPath: binaryPath) ? "current" : "drift (other path)") : "not configured"
            let skillState = doctor.skills.first { $0.id == c.client.rawValue }?.state.rawValue ?? "-"
            print(
                "  - \(c.displayName): installed=\(c.isDetected ? "yes" : "no"), mcp=\(mcpState), skill=\(skillState)")
        }
        print("Harnesses:")
        if report.harnesses.isEmpty { print("  (none found)") }
        for h in report.harnesses {
            print(
                "  - \(h.displayName) (\(h.name)): \(h.executablePath) [kind: \(h.harnessKind.rawValue), auth: \(h.authStatus.rawValue)]"
            )
        }
        print("Passwords:")
        // Counts alone: no name, site or secret leaves Ohm.
        guard let reply = try? OhmServiceManager().callAppControl(["action": "passwords"], nonce: target.nonce),
            reply["ok"] as? Bool == true
        else { return print("  (Ohm isn't running, or its Keychain didn't answer)") }
        print("  Sync: \(reply["syncs"] as? Bool == true ? "on" : "off")")
        for kind in ["passwords", "codes", "passkeys"] {
            guard let count = reply[kind] as? [String: Any] else { continue }
            let n: (String) -> Int = { (count[$0] as? NSNumber)?.intValue ?? 0 }
            print("  \(kind): \(n("saved")), \(n("inICloud")) in iCloud, \(n("unreadable")) can't be read")
        }
    }

    // MARK: - Sessions, REPL, MCP & Connect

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
                let sessions = await registry.listSessions(includeArchived: rest.contains("--all"))
                if rest.contains("--json") { return printJSON(sessions) }
                if sessions.isEmpty {
                    let pidFiles =
                        (try? FileManager.default.contentsOfDirectory(at: sessionsDir, includingPropertiesForKeys: nil))?
                        .filter { $0.pathExtension == "pid" } ?? []
                    if pidFiles.isEmpty {
                        print("No sessions.")
                    } else {
                        for file in pidFiles { print(file.deletingPathExtension().lastPathComponent) }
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
                    in: .whitespacesAndNewlines), let pid = pid_t(raw), pid > 0
                {
                    _ = kill(-pid, SIGTERM)
                    try? FileManager.default.removeItem(at: pidFile)
                    stoppedLegacyPID = true
                }
                if let id = await registry.resolveSessionID(rawID), let updated = try? await registry.stop(id: id) {
                    print("Stopped session \(updated.id.uuidString)")
                } else if stoppedLegacyPID {
                    print("Stopped session \(rawID)")
                } else {
                    fail("ohm session: no session matches '\(rawID)'. Run `ohm session list --all` to see them.")
                }
            case "archive":
                let id = await sessionID(rest.first, usage: "archive <id>")
                print("Archived session \((try await registry.archive(id: id)).id.uuidString)")
            case "delete":
                guard rest.contains("--yes") else { fail("Usage: ohm session delete <id> --yes", code: 2) }
                let id = await sessionID(rest.first(where: { !$0.hasPrefix("-") }), usage: "delete <id> --yes")
                guard try await registry.delete(id: id) else {
                    fail("ohm session: no session matches '\(id.uuidString)'.")
                }
                print("Deleted session \(id.uuidString)")
            default: fail("ohm session: unknown action '\(action)'. Run `ohm session --help` for usage.", code: 2)
            }
        } catch { fail("ohm session: \(error)") }
    }

    /// Runs in the live Ohm app when a socket or session key is given; otherwise in a local sandbox.
    private static func handleREPL(_ args: [String], target: OhmLiveTarget) async {
        let script: OhmCLIREPLScript
        do { script = try OhmCLIArgParser.parseREPL(args) } catch { fail("\(error)", code: 2) }
        if OhmSocketClient(target: target).isTargeted {
            return print(callTool("browser_repl", command: "repl", arguments: ["code": script.wrapped], target: target))
        }
        let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: nil, memoryVault: makeMemoryVault()))
        do {
            let res = try await repl.evaluate(script.wrapped)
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
        if code != 0 { exit(code) }
    }

    private static func handleConnect(_ args: [String]) {
        let usage =
            "Usage: ohm connect [--install|--uninstall|--disconnect claude|codex|cursor|opencode|agy|gemini|pi|windsurf|zed|all] [--scope user|project] [--binary <path>] [--json]"
        let parsed = parseFlags(
            args, bools: ["--json"], valued: ["--binary", "--scope", "--install", "--uninstall", "--disconnect"],
            aliases: ["--disconnect": "--uninstall"], strict: true, usage: usage)
        let installTarget = parsed.value("--install")
        let uninstallTarget = parsed.value("--uninstall")
        guard installTarget == nil || uninstallTarget == nil,
            parsed.all("--install").count + parsed.all("--uninstall").count <= 1
        else { fail(usage, code: 2) }
        let scope: ExternalAgentScope
        if let rawScope = parsed.value("--scope") {
            guard let parsedScope = ExternalAgentScope(rawValue: rawScope.lowercased()) else { fail(usage, code: 2) }
            scope = parsedScope
        } else {
            scope = .user
        }
        let binaryPath = resolveBinaryPath(override: parsed.value("--binary"))
        let setup = ExternalAgentSetup()
        if let targetName = (installTarget ?? uninstallTarget)?.lowercased() {
            return applyConnectChange(
                (install: installTarget != nil, target: targetName), scope: scope, binaryPath: binaryPath,
                setup: setup, asJSON: parsed.has("--json"))
        }
        let statuses = setup.detectClients()
        if parsed.has("--json") {
            let clients: [[String: Any]] = statuses.map { status in
                var entry: [String: Any] = [
                    "client": status.client.rawValue, "name": status.displayName,
                    "detected": status.isDetected, "registered": status.isRegistered,
                    "current": status.isCurrent(binaryPath: binaryPath), "canInstall": status.client.supportsInstall,
                    "configPath": status.configPath as Any,
                    "setupCommand": ExternalAgentSetup.setupCommand(for: status.client, binaryPath: binaryPath) as Any,
                ]
                if status.client.supportsInstall {
                    entry["config"] = ExternalAgentSetup.configSnippet(for: status.client, binaryPath: binaryPath)
                }
                return entry
            }
            return print(
                OhmJSON.prettyString([
                    "binaryPath": binaryPath, "command": [binaryPath] + ExternalAgentSetup.serverArguments,
                    "clients": clients,
                ]))
        }
        let launch = ([binaryPath] + ExternalAgentSetup.serverArguments)
            .map(ExternalAgentSetup.shellQuote).joined(separator: " ")
        print("Ohm for AI apps (runs: \(launch))\n")
        let rows = statuses.map { status in
            [
                status.displayName, status.isDetected ? "yes" : "no",
                status.client.supportsInstall
                    ? (status.isRegistered
                        ? (status.isCurrent(binaryPath: binaryPath) ? "yes" : "yes (other path)") : "no")
                    : "add by hand",
                status.configPath.map(tildePath) ?? "-",
            ]
        }
        let header = ["App", "Installed", "Uses Ohm", "Config"]
        let widths = (0..<header.count).map { col in ([header] + rows).map { $0[col].count }.max() ?? 0 }
        for row in [header] + rows {
            print(
                "  "
                    + row.enumerated().map { $1.padding(toLength: widths[$0] + 2, withPad: " ", startingAt: 0) }
                    .joined())
        }
        print("\nAdd Ohm to an app: ohm connect --install claude|codex|cursor|opencode|agy|gemini|pi|windsurf|zed|all")
        for client in ExternalAgentClient.allCases where client.supportsInstall {
            let path = (try? setup.configURL(for: client, scope: .user)).map { tildePath($0.path) } ?? ""
            print("\n## \(client.displayName) (\(path))")
            if let command = ExternalAgentSetup.setupCommand(for: client, binaryPath: binaryPath) { print(command) }
            print(ExternalAgentSetup.configSnippet(for: client, binaryPath: binaryPath))
        }
    }

    private static func applyConnectChange(
        _ change: (install: Bool, target: String), scope: ExternalAgentScope, binaryPath: String,
        setup: ExternalAgentSetup, asJSON: Bool
    ) {
        guard let target = ExternalAgentTarget(argument: change.target) else {
            fail(
                "ohm connect: unknown app '\(change.target)'. Use claude, codex, cursor, opencode, agy, gemini, pi, windsurf, zed, or all.",
                code: 2)
        }
        do {
            let outcome =
                change.install
                ? try setup.connect(target: target, scope: scope, bundledBinaryPath: binaryPath)
                : try setup.disconnect(target: target, scope: scope, bundledBinaryPath: binaryPath)
            if asJSON { return printJSON(outcome) }
            if outcome.clients.isEmpty {
                return print(
                    change.install
                        ? "No supported AI apps found. Install Claude Code, Codex, Cursor, OpenCode, Antigravity, Gemini CLI, Pi, Windsurf, or Zed first."
                        : "No AI app uses Ohm.")
            }
            for item in outcome.clients {
                let (path, name) = (item.configPath.map(tildePath) ?? "", item.client.displayName)
                let message =
                    switch item.result {
                    case "installed": "Added Ohm to \(name) (\(path)). Restart \(name) to load it."
                    case "updated": "Updated Ohm in \(name) (\(path)). Restart \(name) to load it."
                    case "alreadyInstalled": "\(name) already uses Ohm (\(path))."
                    case "removed": "Removed Ohm from \(name) (\(path))."
                    case "notInstalled": "\(name) doesn't use Ohm."
                    default: "\(name): \(item.result)"
                    }
                print(message)
            }
            let localBin = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path
            let pathDirs = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
            if change.install, scope == .user, !pathDirs.contains(localBin) {
                print("Tip: add ~/.local/bin to your PATH: export PATH=\"$HOME/.local/bin:$PATH\"")
            }
        } catch { fail("ohm connect: \(error.localizedDescription)") }
    }

    // MARK: - Exec

    private static func handleExec(_ args: [String], target: OhmLiveTarget) async {
        let opts: OhmCLIExecOptions
        do { opts = try OhmCLIArgParser.parseExec(args) } catch {
            fail("ohm exec: \(error). Run `ohm exec --help` for usage.", code: 2)
        }
        guard !opts.prompt.isEmpty else { fail(usage(for: "exec"), code: 2) }
        let folder = opts.workingDirectoryPath.map {
            URL(filePath: $0, directoryHint: .isDirectory).standardizedFileURL
        }
        if let folder, (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true {
            fail("ohm exec: there's no folder at \(folder.path).", code: 2)
        }
        let skillFolders = opts.skillFolderPaths.map { path in
            let absolute = resolvedAbsolutePath(path, expandTilde: true)
            guard let folder = OhmWorkspaceService.skillFolder(at: absolute) else {
                fail("ohm exec: --skills needs a folder that isn't your home folder or a private one: \(path)", code: 2)
            }
            return folder
        }
        let report = HarnessDiscovery.scan(checkAuth: false)
        let matchedHarness: DiscoveredHarness
        if let requested = opts.harness {
            guard let found = report.harnesses.first(where: { $0.harnessKind == requested }) else {
                fail("ohm exec: \(unavailableHarnessMessage(requested))")
            }
            matchedHarness = found
        } else if let found = HarnessKind.agents.lazy.compactMap({ kind in
            report.harnesses.first(where: { $0.harnessKind == kind })
        }).first {
            matchedHarness = found
        } else {
            fail("ohm exec: no supported CLI harness found (install claude, codex, antigravity, or pi).")
        }
        let (sessionID, title) = (UUID(), String(opts.prompt.prefix(80)))
        let registry = AgentSessionRegistry(isPrivateSpace: opts.isPrivate)
        _ = try? await registry.createSession(
            id: sessionID, title: title,
            harnessName: matchedHarness.harnessKind.rawValue, status: .running)
        var systemPromptParts = [
            OhmContextLayer.execPrompt(
                isPrivateSpace: opts.isPrivate, trustDialMode: opts.trustDialMode, workingDirectory: folder)
        ]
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
                } catch { fail("ohm exec: \(OhmSocketClient.plainMessage("\(error)"))") }
            }
        }
        let run = OhmExecRun { event in
            if opts.asJSON { return printJSONLine(event) }
            switch event {
            case .textDelta(let text):
                print(text, terminator: "")
                fflush(stdout)
            case .completed: print("")
            case .approvalRequired(let approval):
                fputs("\nohm exec: refused, since it needs approval. \(approval.actionSummary)\n", stderr)
            default: break
            }
        }
        var request = HarnessRequest(
            sessionID: sessionID, prompt: opts.prompt, systemPrompt: systemPromptParts.joined(separator: "\n\n"),
            model: opts.model, reasoningEffort: opts.effort, fastMode: opts.fastMode, workingDirectory: folder,
            skillFolders: skillFolders,
            policyContext: run.policy(trustDialMode: opts.trustDialMode, isPrivateSpace: opts.isPrivate),
            permissionMode: opts.permissionMode, mcpSocketPath: liveSocketPath,
            mcpNonce: liveSocketPath == nil ? nil : live.resolvedNonce())
        request.hasOrchestrationTools = liveSocketPath != nil
        request.sandboxesCommands = true
        if let warning = folderWarning(for: request) { fputs("ohm exec: \(warning)\n", stderr) }
        let described = MCPAgentRun(
            title: title, providerID: matchedHarness.providerID, effortID: opts.effort.rawValue, request: request)
        let transport = matchedHarness.makeTransport(
            ohmBinaryPath: OhmCLIArgParser.currentExecutablePath(),
            ohmMCPBaseArgs: bridgeArguments + ["--run", described.argument])
        // Control-C ends the agent and still tells what it came to. A second one doesn't wait.
        let wasPressed = Mutex(false)
        let interrupts = [SIGINT, SIGTERM].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler {
                if wasPressed.withLock({ was in
                    defer { was = true }
                    return was
                }) {
                    exit(130)
                }
                run.interrupt()
            }
            source.resume()
            return source
        }
        defer { for source in interrupts { source.cancel() } }
        var result = await run.run(request, on: transport, timeoutSeconds: opts.timeoutSeconds)
        if result.delegates { result.subagents = subagents(of: described, target: target) }
        if opts.asJSON { printJSONLine(result) }
        if let message = result.message { fputs("\nohm exec: \(message)\n", stderr) }
        let summary = result.text.isEmpty ? nil : String(result.text.prefix(240))
        guard result.outcome == .completed else {
            _ = try? await registry.stop(id: sessionID, summary: summary)
            exit(result.outcome == .interrupted ? 130 : 1)
        }
        _ = try? await registry.complete(id: sessionID, summary: summary)
    }

    /// What became of the tasks `run` gave away. Asking Ohm about the run itself ends what of it still goes on.
    private static func subagents(of run: MCPAgentRun, target: OhmLiveTarget) -> [AgentDelegatedTaskStatus] {
        var target = target
        target.run = run
        var live = OhmSocketClient(target: target, timeoutSeconds: 10)
        live.waitsForPerson = false
        let reply = try? live.callTool("task_status", arguments: ["taskId": run.id.uuidString])
        let status = reply.flatMap { try? jsonDecoder.decode(AgentDelegatedTaskStatus.self, from: Data($0.utf8)) }
        return status?.tasks ?? []
    }

    // MARK: - Helpers

    /// Prints to stderr and exits; 2 for usage mistakes, 1 for everything that failed at runtime.
    private static func fail(_ message: String, code: Int32 = 1) -> Never {
        fputs(message + "\n", stderr)
        exit(code)
    }

    private static func parseOrFail<T>(_ prefix: String, _ body: () throws -> T) -> T {
        do { return try body() } catch { fail("\(prefix): \(OhmSocketClient.plainMessage("\(error)"))", code: 2) }
    }

    private static func parseFlags(
        _ args: [String], bools: Set<String> = [], valued: Set<String> = [], aliases: [String: String] = [:],
        strict: Bool = false, usage: String, missingValueContext: String? = nil
    ) -> ParsedFlags {
        var parsed = ParsedFlags()
        var i = 0
        while i < args.count {
            let arg = args[i]
            if bools.contains(arg) {
                parsed.flags.insert(aliases[arg] ?? arg)
                i += 1
            } else if valued.contains(arg) {
                guard i + 1 < args.count else {
                    if let ctx = missingValueContext { fail("\(ctx): \(arg) requires a value", code: 2) }
                    fail(usage, code: 2)
                }
                let next = args[i + 1]
                if bools.contains(next) || valued.contains(next) {
                    if let ctx = missingValueContext { fail("\(ctx): \(arg) requires a value", code: 2) }
                    fail("\(arg) requires a value\n\(usage)", code: 2)
                }
                parsed.values[aliases[arg] ?? arg, default: []].append(next)
                i += 2
            } else if strict {
                fail(usage, code: 2)
            } else {
                parsed.positional.append(arg)
                i += 1
            }
        }
        return parsed
    }

    private static func parsePositive<T: Comparable & Numeric>(
        _ raw: String, flag: String, type: String, context: String, parse: (String) -> T?
    ) -> T {
        guard let value = parse(raw), value > 0 else {
            fail("\(context): \(flag) requires a positive \(type)", code: 2)
        }
        return value
    }

    private static func requireUUID(_ raw: String, context: String, label: String) -> UUID {
        guard let id = UUID(uuidString: raw) else { fail("\(context): invalid \(label) '\(raw)'", code: 2) }
        return id
    }

    private static func makeMemoryVault() -> MemoryVault {
        let root = MemoryVault.defaultRootDirectory
        return MemoryVault(
            rootDirectory: root,
            searchIndex: MemorySearchIndex(databaseURL: root.appendingPathComponent(".index/memory-fts5.sqlite")))
    }

    private static func callTool(
        _ name: String, command: String, arguments: [String: Any] = [:], target: OhmLiveTarget
    ) -> String {
        if let device = target.device {
            do {
                let reply = try appControl(
                    ["action": "tool", "device": device, "tool": name, "arguments": arguments],
                    command: command, action: "device:\(device)", target: target, timeoutSeconds: 70)
                let content = (reply["contentJSON"] as? String) ?? ""
                if reply["isError"] as? Bool == true {
                    fail("ohm \(command): \(content.isEmpty ? "\(name) failed on \(device)." : toolFailure(content))")
                }
                return content
            } catch {
                fail("ohm \(command): \(error)")
            }
        }
        do { return try OhmSocketClient(target: target).callTool(name, arguments: arguments) } catch {
            fail("ohm \(command): \(toolFailure("\(error)"))")
        }
    }

    /// What went wrong, out of the JSON a tool may tell it in along with the tab it was about.
    private static func toolFailure(_ text: String) -> String {
        guard let payload = OhmJSON.parseObject(text),
            let reason = ["error", "detail", "message"].lazy.compactMap({ payload[$0] as? String })
                .first(where: { !$0.isEmpty })
        else { return text }
        let next = (payload["nextStep"] as? String).map { ". \($0)" } ?? ""
        return OhmSocketClient.plainMessage(reason) + next
    }

    private static func callViaREPL(
        _ function: String, command: String, arguments: [String: Any] = [:], target: OhmLiveTarget
    ) -> String {
        let code = "await \(function)(\(OhmJSON.string(arguments)))"
        let reply = callTool("browser_repl", command: command, arguments: ["code": code], target: target)
        return OhmCLIBrowseScript.splitReply(reply).valueJSON
    }

    private static func callToolObject(
        _ name: String, command: String, arguments: [String: Any], target: OhmLiveTarget, asJSON: Bool,
        text: ([String: Any]) -> Void
    ) {
        let reply = callTool(name, command: command, arguments: arguments, target: target)
        if !asJSON, let obj = OhmJSON.parseObject(reply) { text(obj) } else { print(reply) }
    }

    private static func appControl(
        _ payload: [String: Any], command: String, action: String, target: OhmLiveTarget,
        allowDaemon: Bool = false, timeoutSeconds: Int? = nil
    ) throws -> [String: Any] {
        let service = OhmServiceManager()
        let reply =
            if allowDaemon {
                try service.callAppOrDaemonControl(payload, nonce: target.nonce)
            } else if let timeoutSeconds {
                try service.callAppControl(payload, nonce: target.nonce, timeoutSeconds: timeoutSeconds)
            } else {
                try service.callAppControl(payload, nonce: target.nonce)
            }
        guard reply["ok"] as? Bool == true else {
            fail("ohm \(command) \(action): \((reply["error"] as? String) ?? "failed")")
        }
        return reply
    }

    private static func tildePath(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

    private static func resolvedAbsolutePath(_ raw: String, expandTilde: Bool) -> String {
        let path = expandTilde ? (raw as NSString).expandingTildeInPath : raw
        let url =
            path.hasPrefix("/")
            ? URL(filePath: path)
            : URL(
                filePath: path,
                relativeTo: URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory))
        return url.standardizedFileURL.path(percentEncoded: false)
    }

    /// `--binary`, else the stable `~/.local/bin/ohm` link when it points at this binary, else this binary's path.
    private static func resolveBinaryPath(override: String?) -> String {
        if let raw = override { return resolvedAbsolutePath(raw, expandTilde: false) }
        let current = OhmCLIArgParser.currentExecutablePath()
        let link = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/ohm").path
        return ExternalAgentSetup().cliSymlinkStatus(at: link, expectedTarget: current) == .linked ? link : current
    }

    private static func unavailableHarnessMessage(_ kind: HarnessKind) -> String {
        switch kind {
        case .claudeCode: "--harness claude needs the `claude` CLI on your login-shell PATH (see `ohm doctor`)."
        case .codex: "--harness codex needs the `codex` CLI on your login-shell PATH (see `ohm doctor`)."
        case .acp:
            "--harness acp needs an ACP agent (antigravity/agy, opencode, or cursor-agent) on your PATH (see `ohm doctor`)."
        case .pi: "--harness pi needs the `pi` CLI on your login-shell PATH (see `ohm doctor`)."
        case .foundationModels: "Only claude, codex, acp, and pi harnesses are supported."
        }
    }

    /// What the person should know of the folder before the agent starts, or nil when it gets all of it.
    private static func folderWarning(for request: HarnessRequest) -> String? {
        guard let folder = request.folderInstructions else {
            let here = URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
            return FolderInstructions(of: here).isEmpty
                ? nil
                : "the agent isn't working in this folder and doesn't have its instructions. Add --folder . for that."
        }
        if request.policyContext.isPrivateSpace {
            return "with --incognito the agent has this folder's instructions but can't open its files."
        }
        return folder.leftOut.isEmpty
            ? nil : "the agent doesn't get \(folder.leftOut.joined(separator: ", ")): secret, not text or too long."
    }

    private static func printPageHeader(_ obj: [String: Any], suffix: String = "") {
        print("# \((obj["title"] as? String) ?? "") (\((obj["url"] as? String) ?? ""))\(suffix)")
    }

    private static func printContextRevisions(
        _ rows: [ContextRevisionSummary], asJSON: Bool, emptyMessage: String, includeSummary: Bool
    ) {
        if asJSON { return printJSON(rows) }
        guard !rows.isEmpty else { return print(emptyMessage) }
        for row in rows {
            let label = row.appName.isEmpty ? row.bundleID : row.appName
            print(
                "\(row.lastSeenAt.ISO8601Format())\t[\(row.kind.rawValue) #\(row.id)]\t\(label)\t\(row.title)\(row.canonicalURL.map { " (\($0))" } ?? "")"
            )
            if includeSummary, !row.previewText.isEmpty {
                print("  \(row.previewText.replacingOccurrences(of: "\n", with: " ").prefix(160))")
            }
        }
    }

    private static func printJSONOr(_ asJSON: Bool, _ object: [String: Any], text: () -> Void) {
        if asJSON { print(OhmJSON.prettyString(object)) } else { text() }
    }

    /// One object a line, for a reader that follows along.
    private static func printJSONLine<T: Encodable>(_ value: T) {
        guard let data = try? lineEncoder.encode(value) else { return }
        print(String(decoding: data, as: UTF8.self))
        fflush(stdout)
    }

    private static func printJSON<T: Encodable>(_ value: T) {
        if let data = try? jsonEncoder.encode(value), let str = String(data: data, encoding: .utf8) { print(str) }
    }
}
