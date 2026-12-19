import CryptoKit
import Foundation
import OhmCore
import OhmMemory
import OhmPageProbe
import UniformTypeIdentifiers

public struct AgentToolCall: Sendable, Codable, Hashable {
    public let id: String
    public let name: String
    public let argumentsJSON: String

    public init(id: String = UUID().uuidString, name: String, argumentsJSON: String = "{}") {
        self.id = id
        self.name = name
        self.argumentsJSON = argumentsJSON
    }
}

public struct AgentToolResult: Sendable, Codable, Hashable {
    public let callID: String
    public let toolName: String
    public let isError: Bool
    public let contentJSON: String

    public init(callID: String, toolName: String, isError: Bool, contentJSON: String) {
        self.callID = callID
        self.toolName = toolName
        self.isError = isError
        self.contentJSON = contentJSON
    }
}

public struct AgentResourceContent: Sendable, Equatable {
    public let uri: String
    public let mimeType: String
    public let text: String

    public init(uri: String, mimeType: String, text: String) {
        self.uri = uri
        self.mimeType = mimeType
        self.text = text
    }
}

public struct AgentToolDefinition: Sendable, Codable, Hashable {
    public let name: String
    public let description: String
    public let inputSchemaJSON: String
    public let isReadOnly: Bool
    public let isDestructive: Bool
    public let isIdempotent: Bool

    public init(
        name: String,
        description: String,
        inputSchemaJSON: String,
        isReadOnly: Bool = false,
        isDestructive: Bool = false,
        isIdempotent: Bool = false
    ) {
        self.name = name
        self.description = description
        self.inputSchemaJSON = inputSchemaJSON
        self.isReadOnly = isReadOnly
        self.isDestructive = isDestructive
        self.isIdempotent = isIdempotent
    }
}

public struct AgentApprovalRequest: Sendable, Equatable, Codable {
    public let requestID: UUID
    public let toolName: String
    public let domain: String
    public let actionSummary: String
    public let reversibility: ReversibilityLevel
    public let tabID: UUID?
    public let ref: String?

    public init(
        requestID: UUID = UUID(),
        toolName: String,
        domain: String,
        actionSummary: String,
        reversibility: ReversibilityLevel,
        tabID: UUID? = nil,
        ref: String? = nil
    ) {
        self.requestID = requestID
        self.toolName = toolName
        self.domain = domain
        self.actionSummary = actionSummary
        self.reversibility = reversibility
        self.tabID = tabID
        self.ref = ref
    }

    /// What approving this request lets run, as `ActionBlastRadiusGate` weighs it: anything that can't be undone,
    /// and any submit, send or delete a page action asks for, is irreversible; every other request changes only
    /// what Ohm or the site can take back.
    public var proposedAction: ProposedBrowserAction {
        let pageWrite = ["browser_act", "browser_batch", "browser_webmcp_call"].contains(toolName)
        let kind: ProposedBrowserAction.Kind =
            reversibility == .irreversible ? (pageWrite ? .pay : .delete) : pageWrite ? .submit : .draft
        return ProposedBrowserAction(kind: kind, origin: domain, targetSummary: actionSummary)
    }
}

public struct AgentPolicyContext: Sendable {
    public let isPrivateSpace: Bool
    public let trustDialMode: TrustDialMode
    public let keepOnThisMac: Bool
    public let allowUnattendedPurchases: Bool
    public let autoStartDriving: Bool
    public let isHumanDirectAction: Bool
    /// The person turned on computer use, so the `computer` tool may reach apps outside Ohm. Off unless the host says so.
    public let computerUseEnabled: Bool
    /// The turn's memory authority (originating Space, privacy, page origin, project). `nil` sees shared memory only.
    public let memoryAccess: MemoryAccessContext?
    public let approvalHandler: (@Sendable (AgentApprovalRequest) async -> Bool)?
    /// Asks the user, mid-turn, before the first write or command in a folder this thread hasn't authorized.
    public let workspaceApprovalHandler: (@Sendable (WorkspaceApprovalRequest) async -> WorkspaceApprovalDecision)?
    /// Told whenever the thread binds a workspace folder (created or approved), so the host can persist it.
    public let onWorkspaceBound: (@Sendable (WorkspaceBindingEvent) async -> Void)?

    public init(
        isPrivateSpace: Bool = false,
        trustDialMode: TrustDialMode = .ask,
        keepOnThisMac: Bool = false,
        allowUnattendedPurchases: Bool = false,
        autoStartDriving: Bool = true,
        isHumanDirectAction: Bool = false,
        computerUseEnabled: Bool = false,
        memoryAccess: MemoryAccessContext? = nil,
        approvalHandler: (@Sendable (AgentApprovalRequest) async -> Bool)? = nil,
        workspaceApprovalHandler: (@Sendable (WorkspaceApprovalRequest) async -> WorkspaceApprovalDecision)? = nil,
        onWorkspaceBound: (@Sendable (WorkspaceBindingEvent) async -> Void)? = nil
    ) {
        self.isPrivateSpace = isPrivateSpace
        self.trustDialMode = trustDialMode
        self.keepOnThisMac = keepOnThisMac
        self.allowUnattendedPurchases = allowUnattendedPurchases
        self.autoStartDriving = autoStartDriving
        self.isHumanDirectAction = isHumanDirectAction
        self.computerUseEnabled = computerUseEnabled
        self.memoryAccess = memoryAccess
        self.approvalHandler = approvalHandler
        self.workspaceApprovalHandler = workspaceApprovalHandler
        self.onWorkspaceBound = onWorkspaceBound
    }

    /// Memory authority for this call: Private Space wins, then the turn's own access, else shared memory only.
    public var effectiveMemoryAccess: MemoryAccessContext {
        guard !isPrivateSpace else { return MemoryAccessContext(isPrivateSpace: true) }
        return memoryAccess ?? MemoryAccessContext(isPrivateSpace: false)
    }
}

public enum AgentDispatchError: Error, Sendable, Equatable {
    case unknownTool(String)
    case invalidArguments(String)
    case deniedByTrustDial(mode: TrustDialMode, tool: String)
    case approvalRequired(AgentApprovalRequest)
    case loopBreakerTripped(tool: String, consecutiveCount: Int)
    case noTabSelected
    case privateSpaceMemoryBlocked
    case privateSpaceReadBlocked
    case sessionStopped
    case humanDriving
    case outOfScopeEgressBlocked(origin: String)
    case dispatchGrantInvalidated
    case replUnavailable
    /// The `computer` tool is off, or the app it names is one agents never reach; the message says which.
    case computerUseBlocked(String)
}

public extension DrivingSession {
    enum State: String, Sendable, Equatable, Codable {
        case idle
        case active
        case humanDriving
        case killed
    }
}

public struct SpendReservation: Sendable, Equatable, Codable {
    public let id: UUID
    public let reservedMicros: Int64

    public init(id: UUID = UUID(), reservedMicros: Int64) {
        self.id = id
        self.reservedMicros = reservedMicros
    }
}

public enum SpendLedgerError: Error, Sendable, Equatable {
    case negativeAmount
    case monthlyCapExceeded(requestedMicros: Int64, remainingMicros: Int64)
}

/// Integer microcurrency (`1 USD = 1_000_000 micros`) budget tracker backed by `OhmCore.SpendGovernor`.
public actor SpendLedger {
    public private(set) var governor: SpendGovernor
    private var activeReservations: [UUID: Int64] = [:]

    public init(monthlyCapMicros: Int64 = 20_000_000) {
        self.governor = SpendGovernor(capMicros: Int(max(0, monthlyCapMicros)))
    }

    public var monthlyCapMicros: Int64 {
        Int64(governor.capMicros)
    }

    public var spentMicros: Int64 {
        Int64(governor.committedMicros)
    }

    public var reservedMicros: Int64 {
        Int64(governor.reservedMicros)
    }

    public var remainingMicros: Int64 {
        Int64(max(0, governor.capMicros - governor.committedMicros - governor.reservedMicros))
    }

    public func setMonthlyCap(micros: Int64) {
        let floorCap = Int64(governor.committedMicros + governor.reservedMicros)
        governor.capMicros = Int(max(floorCap, max(0, micros)))
    }

    public func reserve(estimatedMicros: Int64) throws -> SpendReservation {
        guard estimatedMicros >= 0 else { throw SpendLedgerError.negativeAmount }
        let remaining = remainingMicros
        guard estimatedMicros <= remaining else {
            throw SpendLedgerError.monthlyCapExceeded(requestedMicros: estimatedMicros, remainingMicros: remaining)
        }
        let oldTotal = activeReservations.values.reduce(0, +)
        let newTotal = oldTotal + estimatedMicros
        if newTotal > 0 {
            if governor.hasPendingReservation {
                governor.releaseUncancelled()
            }
            guard governor.reserve(micros: Int(newTotal)) else {
                if oldTotal > 0 {
                    _ = governor.reserve(micros: Int(oldTotal))
                }
                throw SpendLedgerError.monthlyCapExceeded(requestedMicros: estimatedMicros, remainingMicros: remaining)
            }
        }
        let res = SpendReservation(reservedMicros: estimatedMicros)
        activeReservations[res.id] = estimatedMicros
        return res
    }

    public func settle(reservation: SpendReservation, actualMicros: Int64) {
        guard activeReservations.removeValue(forKey: reservation.id) != nil else { return }
        let remainingReserved = activeReservations.values.reduce(0, +)
        let safeActual = max(0, actualMicros)
        if !governor.hasPendingReservation && safeActual > 0 {
            _ = governor.reserve(micros: Int(min(safeActual, remainingMicros)))
        }
        governor.settle(actualMicros: Int(safeActual))
        if remainingReserved > 0 {
            let capHeadroom = max(0, governor.capMicros - governor.committedMicros)
            let nextReserve = min(Int(remainingReserved), capHeadroom)
            if nextReserve > 0 {
                _ = governor.reserve(micros: nextReserve)
            }
        }
    }

    public func release(reservation: SpendReservation) {
        guard activeReservations.removeValue(forKey: reservation.id) != nil else { return }
        governor.releaseUncancelled()
        let remainingReserved = activeReservations.values.reduce(0, +)
        if remainingReserved > 0 {
            _ = governor.reserve(micros: Int(remainingReserved))
        }
    }

    @discardableResult
    public func resetPeriod(newCapMicros: Int64) -> Bool {
        guard !governor.hasPendingReservation, activeReservations.isEmpty else {
            return false
        }
        governor.resetPeriod(newCapMicros: Int(max(0, newCapMicros)))
        return true
    }

    public func recordDirectSpend(micros: Int64) throws {
        guard micros >= 0 else { throw SpendLedgerError.negativeAmount }
        let res = try reserve(estimatedMicros: micros)
        settle(reservation: res, actualMicros: micros)
    }
}

public enum AgentToolCatalog {
    public static let allTools: [AgentToolDefinition] = [
        AgentToolDefinition(
            name: "browser_tabs",
            description: "List open non-private Ohm browser tabs.",
            inputSchemaJSON: #"{"type":"object","properties":{}}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_search",
            description: "Fast zero-tab parallel web search (up to 5 queries concurrently, ~500 ms, no Google CAPTCHA). Returns clean title, URL, and snippet; pass fetchTop (1-4) and optional grep to auto-fetch top hits (HTML/XML/PDF) in the SAME call!",
            inputSchemaJSON: #"{"type":"object","properties":{"query":{"type":"string"},"queries":{"type":"array","items":{"type":"string"},"maxItems":5},"limit":{"type":"integer","minimum":1,"maximum":15},"fetchTop":{"type":"integer","minimum":0,"maximum":4,"description":"Auto-fetch top N result URLs in parallel (including PDFs!) in the same call."},"grep":{"type":"string","description":"Optional pipe-separated keywords applied to fetched top hits."},"maxChars":{"type":"integer","minimum":1000,"maximum":20000}}}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_fetch",
            description: "Fast parallel HTTP/2 fetch for up to 10 public URLs (HTML/XML/sitemap/JSON/PDF) with 0 tabs, native PDF text extraction, and automatic real-tab browser fallback for bot walls (403/429/503, Cloudflare) and TLS errors. Append `#page=N` or `#page=N-M` to a PDF URL to read only those pages. Pass optional 'grep' (pipe-separated keywords) to search across every page of long PDFs/docs in one call.",
            inputSchemaJSON: #"{"type":"object","properties":{"url":{"type":"string"},"urls":{"type":"array","items":{"type":"string"},"maxItems":10},"grep":{"type":"string","description":"Optional case-insensitive pipe-separated terms (e.g. 'X-ray|NICER|Swift|Figure') to extract matching lines/pages across an entire PDF or long document."},"maxChars":{"type":"integer","minimum":1000,"maximum":32000},"maxLinks":{"type":"integer","minimum":5,"maximum":120}}}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_open",
            description: "Open a URL in a background Ohm agent tab by default (pass `background: false` only when the user explicitly asks to open a visible tab) and immediately return its id, interactive snapshot, and compact pageSummary. Pass `urls` to open up to 8 pages as background tabs in parallel, and pass `returnRead: true` to include readable text and links in the same call.",
            inputSchemaJSON: #"{"type":"object","properties":{"url":{"type":"string"},"urls":{"type":"array","items":{"type":"string"},"maxItems":8,"description":"Open up to 8 pages at once as background tabs, loaded in parallel."},"background":{"type":"boolean","description":"Default true. Opens in an isolated background agent tab without disturbing the user's current tab."},"returnSnapshot":{"type":"boolean","description":"Default true. Automatically captures an interactive snapshot after opening the tab."},"returnRead":{"type":"boolean","description":"Default false. When true, also returns readable paragraphs and links in the same call to save a follow-up browser_read turn."}}}"#,
            isReadOnly: false,
            isDestructive: false,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "browser_close",
            description: "Close an Ohm tab by ID.",
            inputSchemaJSON: #"{"type":"object","properties":{"tabID":{"type":"string"}},"required":["tabID"]}"#,
            isReadOnly: false,
            isDestructive: true,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_focus",
            description: "Focus an Ohm tab by ID.",
            inputSchemaJSON: #"{"type":"object","properties":{"tabID":{"type":"string"}},"required":["tabID"]}"#,
            isReadOnly: false,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_switch_engine",
            description: "Switch a tab to Compatibility Mode (compatibility: true) for sites that break, or back to the default engine (false).",
            inputSchemaJSON: #"{"type":"object","properties":{"tabID":{"type":"string"},"compatibility":{"type":"boolean"}},"required":["tabID","compatibility"]}"#,
            isReadOnly: false,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_snapshot",
            description: "Capture an accessibility snapshot and incremental diff of a tab, optionally scoped to a subtree ref or CSS selector.",
            inputSchemaJSON: #"{"type":"object","properties":{"tabID":{"type":"string"},"interactiveOnly":{"type":"boolean"},"showHidden":{"type":"boolean"},"selector":{"type":"string"},"ref":{"type":"string"},"maxChars":{"type":"integer","minimum":2000,"maximum":24000}}}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_navigate",
            description: "Navigate a tab (goto URL, back, forward, or reload) and immediately return its interactive snapshot and compact pageSummary.",
            inputSchemaJSON: #"{"type":"object","properties":{"tabID":{"type":"string"},"action":{"type":"string","enum":["goto","back","forward","reload"]},"url":{"type":"string"},"returnSnapshot":{"type":"boolean","description":"Default true. Automatically captures an interactive snapshot after navigation."}},"required":["action"]}"#,
            isReadOnly: false,
            isDestructive: false,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "browser_pdf",
            description: "Export the target tab as PDF (base64 or saved inside jailed ./artifacts/).",
            inputSchemaJSON: #"{"type":"object","properties":{"tabID":{"type":"string"},"filename":{"type":"string"}}}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_viewport",
            description: "Resize a tab's CSS viewport for responsive or mobile QA emulation.",
            inputSchemaJSON: #"{"type":"object","properties":{"tabID":{"type":"string"},"width":{"type":"integer"},"height":{"type":"integer"}},"required":["width","height"]}"#,
            isReadOnly: false,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_wait",
            description: "Wait until a CSS selector appears in the target tab or timeout elapses.",
            inputSchemaJSON: #"{"type":"object","properties":{"tabID":{"type":"string"},"selector":{"type":"string"},"timeoutMs":{"type":"integer"}},"required":["selector"]}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_spaces",
            description: "List non-private Ohm Spaces and tab counts.",
            inputSchemaJSON: #"{"type":"object","properties":{}}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_bring_to_front",
            description: "Promote a background agent tab to visible front focus.",
            inputSchemaJSON: #"{"type":"object","properties":{"tabID":{"type":"string"}},"required":["tabID"]}"#,
            isReadOnly: false,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_read",
            description: "Extract readable paragraphs and links from one tab (`tabID`) or multiple tabs in parallel (`tabIDs`).",
            inputSchemaJSON: #"{"type":"object","properties":{"tabID":{"type":"string"},"tabIDs":{"type":"array","items":{"type":"string"},"maxItems":8,"description":"Read up to 8 open tabs concurrently in one call."}}}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_act",
            description: "Act on an element ref: click | fill/type (text) | press (text = keys: \"Enter\", \"Tab\", \"Escape\", \"ArrowDown ArrowDown\", \"Shift+Tab\") | select (text = option) | hover | focus | scroll (text = down|up|top|bottom|pixels) | upload (text = file content, or `path` = a local file, or `contentBase64` = binary bytes; sets an <input type=file>). Returns the post-action diff and refs.",
            inputSchemaJSON: #"{"type":"object","properties":{"tabID":{"type":"string"},"ref":{"type":"string"},"action":{"type":"string","enum":["click","fill","type","press","select","hover","focus","scroll","upload"]},"text":{"type":"string"},"fileName":{"type":"string","description":"Optional file name for upload action (default document.txt)."},"mimeType":{"type":"string","description":"Optional MIME type for upload action (default text/plain)."},"path":{"type":"string","description":"Upload: a local file to attach; outside Ohm's artifacts folder the user approves it."},"contentBase64":{"type":"string","description":"Upload: the file's bytes as base64, for binary files."},"returnSnapshot":{"type":"boolean","description":"Default true. Automatically returns post-action diff and updated refs to save a round-trip."}},"required":["ref","action"]}"#,
            isReadOnly: false,
            isDestructive: true,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "browser_batch",
            description: "Run up to 24 browser_act steps in order (same actions and text rules) and return one post-batch diff and refs.",
            inputSchemaJSON: #"{"type":"object","properties":{"tabID":{"type":"string"},"actions":{"type":"array","items":{"type":"object","properties":{"ref":{"type":"string"},"action":{"type":"string","enum":["click","fill","type","press","select","hover","focus","scroll","upload"]},"text":{"type":"string"},"fileName":{"type":"string"},"mimeType":{"type":"string"},"path":{"type":"string"},"contentBase64":{"type":"string"}},"required":["ref","action"]}}},"required":["actions"]}"#,
            isReadOnly: false,
            isDestructive: true,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "browser_click_point",
            description: "Click at a viewport CSS coordinate (for CAPTCHA widgets inside cross-origin iframes), then return the post-action snapshot.",
            inputSchemaJSON: #"{"type":"object","properties":{"tabID":{"type":"string"},"x":{"type":"number"},"y":{"type":"number"},"settleMs":{"type":"integer","description":"Milliseconds to wait before the follow-up snapshot (default 3000)."},"returnSnapshot":{"type":"boolean","description":"Default true. Automatically captures an interactive snapshot after the click."}},"required":["x","y"]}"#,
            isReadOnly: false,
            isDestructive: false,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "browser_drag_point",
            description: "Drag between two viewport CSS coordinates with interpolated steps (slider/puzzle CAPTCHAs), then return the post-action snapshot.",
            inputSchemaJSON: #"{"type":"object","properties":{"tabID":{"type":"string"},"fromX":{"type":"number"},"fromY":{"type":"number"},"toX":{"type":"number"},"toY":{"type":"number"},"steps":{"type":"integer","description":"Interpolated move steps (default 20)."},"settleMs":{"type":"integer"},"returnSnapshot":{"type":"boolean"}},"required":["fromX","fromY","toX","toY"]}"#,
            isReadOnly: false,
            isDestructive: false,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "browser_ocr",
            description: "On-device OCR of the tab screenshot (optionally cropped to a CSS-pixel rect), returning recognized text.",
            inputSchemaJSON: #"{"type":"object","properties":{"tabID":{"type":"string"},"x":{"type":"number"},"y":{"type":"number"},"width":{"type":"number"},"height":{"type":"number"}}}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_challenge",
            description: "Read-only detection of an interstitial bot challenge (reCAPTCHA, Turnstile, hCaptcha, Tencent, image text), returning its kind, ref and viewport bounds.",
            inputSchemaJSON: #"{"type":"object","properties":{"tabID":{"type":"string"}}}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_screenshot",
            description: "Capture a screenshot of the target tab (MCP clients get an image block; JPEG unless format is png). Prefer browser_snapshot for acting; use this for visual checks.",
            inputSchemaJSON: #"{"type":"object","properties":{"tabID":{"type":"string"},"annotated":{"type":"boolean","description":"Overlay [eN] ref labels on interactive elements."},"fullPage":{"type":"boolean","description":"Capture the whole document, not just the viewport."},"format":{"type":"string","enum":["jpeg","png"]}}}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_evaluate",
            description: "Run JavaScript in a tab and return its result as text. `expression` is free-form JS (up to 8192 chars; await allowed); it runs without a prompt on localhost, *.localhost, 127.0.0.1, [::1] and file: pages, needs the user's OK elsewhere, and never runs in Private Spaces. `query` runs a safe read-only preset instead. `world: \"page\"` runs among the page's own scripts (e.g. to reach a CodeMirror view); the default isolated world can't see page globals.",
            inputSchemaJSON: #"{"type":"object","properties":{"tabID":{"type":"string"},"expression":{"type":"string","maxLength":8192},"world":{"type":"string","enum":["agent","page"]},"query":{"type":"string","enum":["title","url","selection","headings","status_text","visible_text","links_count"]}}}"#,
            isReadOnly: false,
            isDestructive: false,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "browser_console",
            description: "Read a tab's recent console messages and uncaught errors (newest last), for debugging local dev servers.",
            inputSchemaJSON: #"{"type":"object","properties":{"tabID":{"type":"string"},"level":{"type":"string","enum":["all","log","info","warn","error","debug"]},"limit":{"type":"integer","minimum":1,"maximum":500,"description":"Default 50."},"clear":{"type":"boolean","description":"Empty the buffer after reading."}}}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "browser_network",
            description: "Read a tab's recent network requests (method, url, status, type, timing, error; no bodies), newest last.",
            inputSchemaJSON: #"{"type":"object","properties":{"tabID":{"type":"string"},"statusMin":{"type":"integer","description":"Only responses with status >= this (e.g. 400), plus failed requests."},"urlContains":{"type":"string"},"limit":{"type":"integer","minimum":1,"maximum":500,"description":"Default 50."},"clear":{"type":"boolean"}}}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "browser_network_tap",
            description: "Read the structured API responses (JSON/GraphQL bodies, secrets redacted) a tab's own scripts fetched, newest last. Prefer this over scraping the DOM when the data came from an API.",
            inputSchemaJSON: #"{"type":"object","properties":{"tabID":{"type":"string"},"urlContains":{"type":"string"},"sinceMs":{"type":"number","description":"Only responses captured after this page-clock time (ms since epoch)."},"limit":{"type":"integer","minimum":1,"maximum":500,"description":"Default 50."}}}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "browser_split",
            description: "Control Ohm's split view: open (tabID or url, on side), close, swap, equalize, or set_ratio (leading pane fraction 0.2-0.8).",
            inputSchemaJSON: #"{"type":"object","properties":{"action":{"type":"string","enum":["open","close","swap","equalize","set_ratio"]},"tabID":{"type":"string"},"url":{"type":"string"},"side":{"type":"string","enum":["leading","trailing"]},"ratio":{"type":"number","minimum":0.2,"maximum":0.8}},"required":["action"]}"#,
            isReadOnly: false,
            isDestructive: false,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "browser_space",
            description: "Manage Ohm Spaces (never Private Spaces): list, switch (spaceID or name), create (name), or move_tab (tabID, spaceID or name). `select` switches to the Space after create or move_tab.",
            inputSchemaJSON: #"{"type":"object","properties":{"action":{"type":"string","enum":["list","switch","create","move_tab"]},"spaceID":{"type":"string"},"name":{"type":"string","maxLength":64},"tabID":{"type":"string"},"select":{"type":"boolean"}},"required":["action"]}"#,
            isReadOnly: false,
            isDestructive: false,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "browser_pick",
            description: "Ask the user to click an element in the tab and return its ref, CSS selector, role, name, and text. Use when the user says \"this button\" or the target is ambiguous.",
            inputSchemaJSON: #"{"type":"object","properties":{"tabID":{"type":"string"},"prompt":{"type":"string","maxLength":200,"description":"Shown to the user while picking."},"timeoutSeconds":{"type":"integer","minimum":5,"maximum":300,"description":"Default 60."}}}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "browser_webmcp_list",
            description: "Discover WebMCP tools (navigator.modelContext, application/webmcp+json manifests, and declarative toolname forms) on a tab.",
            inputSchemaJSON: #"{"type":"object","properties":{"tabID":{"type":"string"}}}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_webmcp_call",
            description: "Invoke a WebMCP tool or declarative toolname form on a tab.",
            inputSchemaJSON: #"{"type":"object","properties":{"tabID":{"type":"string"},"name":{"type":"string"},"arguments":{"type":"object"},"argumentsJSON":{"type":"string"}},"required":["name"]}"#,
            isReadOnly: false,
            isDestructive: true,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "history_search",
            description: "Search the user's browser history (never Private Spaces), newest first. Every word of `query` must appear in the page's address or title; `domain` keeps that site and its subdomains.",
            inputSchemaJSON: #"{"type":"object","properties":{"query":{"type":"string"},"domain":{"type":"string"},"limit":{"type":"integer","minimum":1,"maximum":200,"description":"Default 25."}}}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_download",
            description: "Fetch `url` from a tab's page with the tab's cookies (so signed-in files such as course PDFs work) and save it in Ohm's artifacts folder. Returns its absolute path, size and MIME type, plus `text` for small text responses.",
            inputSchemaJSON: #"{"type":"object","properties":{"tabID":{"type":"string"},"url":{"type":"string"},"filename":{"type":"string","description":"Name to save as, inside the artifacts folder."}},"required":["url"]}"#,
            isReadOnly: false,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_repl",
            description: "Execute JavaScript in Ohm's persistent sandboxed JavaScriptCore REPL; top-level bindings persist across calls and `await` works. Helpers: listBrowserTabs(), openTab(url), snapshot(), click(ref), fill(ref, text), press(ref, key), setInputFiles(ref, path), page.evaluate(fn, {world: 'page'}), page.screenshot(), download(url) (the tab's cookies; saves to ./artifacts/downloads), historySearch(query), memorySearch(query), fs (jailed to ./artifacts).",
            inputSchemaJSON: #"{"type":"object","properties":{"code":{"type":"string"}},"required":["code"]}"#,
            isReadOnly: false,
            isDestructive: false,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "memory_recall",
            description: "Recall what the user's Ohm already knows, fused across approved memory notes, this Space's browser history, and earlier finished Ask turns in this Space (never Private Spaces or other Spaces). Each hit has `source` (memoryBlock, browserHistory, askTurn), an opaque `id`, a scrubbed `snippet`, and `pathOrURL`. Notes matching this page and project already appear in the prompt; call this for anything else.",
            inputSchemaJSON: #"{"type":"object","properties":{"query":{"type":"string"},"sources":{"type":"array","items":{"type":"string","enum":["memoryBlock","browserHistory","askTurn"]}},"limit":{"type":"integer","minimum":1,"maximum":25,"description":"Default 10."}},"required":["query"]}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "memory_search",
            description: "Search Ohm's verified Markdown memory vault.",
            inputSchemaJSON: #"{"type":"object","properties":{"query":{"type":"string"},"limit":{"type":"integer"}},"required":["query"]}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "memory_read",
            description: "Read a verified Markdown memory file.",
            inputSchemaJSON: #"{"type":"object","properties":{"path":{"type":"string"}},"required":["path"]}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "memory_remember",
            description: "Propose a note for the user's Ohm memory in this Space. It waits for the user's review and is never used until they approve its exact text; `kind` rule is for standing instructions the user stated.",
            inputSchemaJSON: #"{"type":"object","properties":{"text":{"type":"string"},"kind":{"type":"string","enum":["playbook","preference","convention","rule","fact","note"]},"host":{"type":"string","description":"Site the note is about; omit for a note about this Space."},"sourceURL":{"type":"string"},"taskID":{"type":"string"}},"required":["text"]}"#,
            isReadOnly: false,
            isDestructive: false,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "memory_forget",
            description: "Remove one note from the user's Ohm memory by its `id` (from memory_recall or the prompt's <memory id> tags), after the user allows it. Ohm can undo it.",
            inputSchemaJSON: #"{"type":"object","properties":{"id":{"type":"string"}},"required":["id"]}"#,
            isReadOnly: false,
            isDestructive: true,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "memory_proposals",
            description: "List pending quarantined web memory proposals awaiting review.",
            inputSchemaJSON: #"{"type":"object","properties":{"taskID":{"type":"string"},"includeExpired":{"type":"boolean"}}}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "memory_propose",
            description: "Quarantine a web-derived memory note with risk scanning (never writes directly to verified memory).",
            inputSchemaJSON: #"{"type":"object","properties":{"text":{"type":"string"},"sourceURL":{"type":"string"},"taskID":{"type":"string"},"host":{"type":"string"}},"required":["text","sourceURL"]}"#,
            isReadOnly: false,
            isDestructive: false,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "skills_list",
            description: "List built-in pure-Markdown site skills.",
            inputSchemaJSON: #"{"type":"object","properties":{}}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_control",
            description: "Control Ohm directly (never touches Private Spaces): reader (toggle Reader Focus), undo (reopen the last closed tab), split_view (subaction = a browser_split action), space (subaction = a browser_space action), routine (subaction = list, create, pause, resume, toggle, delete, or run_now). organize and send_to_device are not available yet.",
            inputSchemaJSON: #"{"type":"object","properties":{"action":{"type":"string","enum":["split_view","reader","organize","space","routine","send_to_device","undo"]},"subaction":{"type":"string"},"name":{"type":"string"},"title":{"type":"string"},"prompt":{"type":"string"},"schedule":{"type":"string"},"url":{"type":"string"},"tabID":{"type":"string"},"spaceID":{"type":"string"},"routineID":{"type":"string"},"side":{"type":"string","enum":["leading","trailing"]},"ratio":{"type":"number"},"select":{"type":"boolean"}},"required":["action"]}"#,
            isReadOnly: false,
            isDestructive: false,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "thread_list",
            description: "List the user's other Ask threads in this Space (never Private Spaces or other Spaces), most recent first, with id, title, live status (ready, working, awaiting_approval, done, failed, stopped, redirected) and turn count. `isCurrent` marks this thread.",
            inputSchemaJSON: #"{"type":"object","properties":{"includeArchived":{"type":"boolean"},"limit":{"type":"integer","minimum":1,"maximum":50,"description":"Default 20."}}}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "thread_read",
            description: "Read the last turns of a linked Ask thread in this Space (prompt and final reply only, secrets redacted), oldest first, with its live status.",
            inputSchemaJSON: #"{"type":"object","properties":{"threadID":{"type":"string"},"lastTurns":{"type":"integer","minimum":1,"maximum":20,"description":"Default 5."},"maxChars":{"type":"integer","minimum":500,"maximum":20000,"description":"Per prompt or reply; default 4000."}},"required":["threadID"]}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "thread_message",
            description: "Send a message to another Ask thread in this Space, which starts a turn there (marked as coming from this thread). A working thread is redirected only with `steer: true`; otherwise wait and check thread_read.",
            inputSchemaJSON: #"{"type":"object","properties":{"threadID":{"type":"string"},"text":{"type":"string","maxLength":8000},"steer":{"type":"boolean","description":"Redirect the thread if it is working. Default false."}},"required":["threadID","text"]}"#,
            isReadOnly: false,
            isDestructive: false,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "routine_list",
            description: "List this Space's routines (scheduled Ask prompts) with schedule, paused state, and next and last run.",
            inputSchemaJSON: #"{"type":"object","properties":{}}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "routine_create",
            description: "Create a routine in this Space: `prompt` runs on `schedule` (e.g. \"every weekday at 8:00\"). Asks the user first.",
            inputSchemaJSON: #"{"type":"object","properties":{"title":{"type":"string","maxLength":120},"prompt":{"type":"string","maxLength":8000},"schedule":{"type":"string","maxLength":200}},"required":["prompt","schedule"]}"#,
            isReadOnly: false,
            isDestructive: false,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "routine_pause",
            description: "Pause a routine by `routineID` until it is resumed.",
            inputSchemaJSON: #"{"type":"object","properties":{"routineID":{"type":"string"}},"required":["routineID"]}"#,
            isReadOnly: false,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "routine_resume",
            description: "Resume a paused routine by `routineID`.",
            inputSchemaJSON: #"{"type":"object","properties":{"routineID":{"type":"string"}},"required":["routineID"]}"#,
            isReadOnly: false,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "routine_delete",
            description: "Delete a routine by `routineID`. Asks the user first.",
            inputSchemaJSON: #"{"type":"object","properties":{"routineID":{"type":"string"}},"required":["routineID"]}"#,
            isReadOnly: false,
            isDestructive: true,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "routine_run_now",
            description: "Run a routine by `routineID` once now, outside its schedule.",
            inputSchemaJSON: #"{"type":"object","properties":{"routineID":{"type":"string"}},"required":["routineID"]}"#,
            isReadOnly: false,
            isDestructive: false,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "skills_show",
            description: "Read a built-in pure-Markdown site skill by name.",
            inputSchemaJSON: #"{"type":"object","properties":{"name":{"type":"string"}},"required":["name"]}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "workspace_create",
            description: "Create a new empty project folder in Ohm's projects folder and make it this thread's workspace, without asking. Never reuses an existing folder: a taken name becomes name-2, name-3, and so on. Use only for brand-new projects; after workspace_locate finds no existing project it is refused until the user chooses their folder.",
            inputSchemaJSON: #"{"type":"object","properties":{"name":{"type":"string","maxLength":128,"description":"Folder name, e.g. snake-game."}},"required":["name"]}"#,
            isReadOnly: false,
            isDestructive: false,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "workspace_locate",
            description: "Find an existing project folder (git repository or plain folder) by name, path, git remote, branch, or a file it contains. Read-only; returns up to 8 ranked candidates with `requiresWriteConfirmation`. `explicitPath` checks one folder and binds it if the user approved it before. A search that finds nothing clears the thread's folder; pass `chooseFolderIfMissing` to have the user choose their existing folder then.",
            inputSchemaJSON: #"{"type":"object","properties":{"query":{"type":"string","description":"Folder name or words in its path."},"explicitPath":{"type":"string","description":"A folder path the user named, e.g. ~/Desktop/hack."},"gitRemote":{"type":"string","description":"e.g. github.com/owner/repo."},"branch":{"type":"string"},"filename":{"type":"string","description":"A relative path the project contains, e.g. Package.swift."},"chooseFolderIfMissing":{"type":"boolean","description":"When nothing matches, ask the user to choose their existing folder. Default false."}}}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "workspace_list",
            description: "List one folder of the workspace (or of `candidatePath`, a folder from workspace_locate). Read-only and confined to that folder.",
            inputSchemaJSON: #"{"type":"object","properties":{"path":{"type":"string","description":"Relative folder; default the workspace root."},"candidatePath":{"type":"string"},"maxEntries":{"type":"integer","minimum":1,"maximum":1000,"description":"Default 200."}}}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "workspace_read",
            description: "Read a text file in the workspace (or in `candidatePath`), up to 512 KB, optionally a 1-based line range. Returns its `sha256`; read a file before replacing it.",
            inputSchemaJSON: #"{"type":"object","properties":{"path":{"type":"string"},"candidatePath":{"type":"string"},"startLine":{"type":"integer","minimum":1},"endLine":{"type":"integer","minimum":1}},"required":["path"]}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "workspace_write",
            description: "Write a file in the workspace: full `content`, or replace the one exact `oldText` with `newText`. The first change in a folder this thread hasn't authorized asks the user once (pass `candidatePath` from workspace_locate). Fails if the file changed on disk since your last read.",
            inputSchemaJSON: #"{"type":"object","properties":{"path":{"type":"string","description":"Path relative to the workspace folder."},"content":{"type":"string"},"oldText":{"type":"string"},"newText":{"type":"string"},"candidatePath":{"type":"string"},"expectedSha256":{"type":"string"}},"required":["path"]}"#,
            isReadOnly: false,
            isDestructive: true,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "workspace_run",
            description: "Run a shell command (/bin/sh -c) in the workspace folder, e.g. a build or tests, with the same one-time folder approval as workspace_write. It runs in a sandbox that can read system and developer tools and read or write only the workspace and a private temp folder, with HOME set to the workspace and no network. Times out after 30 s by default (120 s max); output is capped at 64 KB, and anything it starts in the background is stopped when it exits.",
            inputSchemaJSON: #"{"type":"object","properties":{"command":{"type":"string"},"candidatePath":{"type":"string"},"timeoutSeconds":{"type":"number","minimum":1,"maximum":120}},"required":["command"]}"#,
            isReadOnly: false,
            isDestructive: true,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "computer",
            description: "Use Mac apps outside Ohm, when the user has turned on computer use. `apps` and `windows` list what is open; `tree` returns an app's accessibility tree with refs; `click` takes a `ref` (preferred) or screen `x` and `y`; `type` and `key` send input; `open` launches an app; `screenshot` saves an image and returns its path. Every action but `apps` and `windows` needs `app` or `bundleId`. Actions that change an app ask the user. Use browser_* tools for web pages.",
            inputSchemaJSON: #"{"type":"object","properties":{"action":{"type":"string","enum":["apps","windows","tree","click","type","key","open","screenshot"]},"app":{"type":"string","description":"App name, e.g. Notes."},"bundleId":{"type":"string","description":"e.g. com.apple.Notes."},"pid":{"type":"integer"},"windowId":{"type":"integer"},"ref":{"type":"string","description":"Element ref from the latest tree."},"x":{"type":"number"},"y":{"type":"number"},"text":{"type":"string","maxLength":8000},"key":{"type":"string","description":"e.g. Enter, Tab, ArrowDown, s."},"modifiers":{"type":"array","items":{"type":"string","enum":["command","shift","option","control","fn"]}},"depth":{"type":"integer","minimum":1,"maximum":30},"maxNodes":{"type":"integer","minimum":1,"maximum":2000}},"required":["action"]}"#,
            isReadOnly: false,
            isDestructive: true,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "vault_list",
            description: "List safe metadata (id, origin/rpId, username, hasPassword, hasTOTP, hasPasskey, policy) for credentials in Ohm Vault. Never returns secret values. Blocked in Private Spaces.",
            inputSchemaJSON: #"{"type":"object","properties":{"origin":{"type":"string","description":"Optional URL or origin to filter matching credentials."}}}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "vault_fill",
            description: "Blindly inject a saved login (username and password) from Ohm Vault into a tab's login form after verifying the tab's eTLD+1 origin and the credential's Agent Access Policy. Never returns password text.",
            inputSchemaJSON: #"{"type":"object","properties":{"tabID":{"type":"string","description":"Target tab UUID (defaults to active tab)."},"credentialID":{"type":"string","description":"Credential UUID from vault_list."}},"required":["credentialID"]}"#,
            isReadOnly: false,
            isDestructive: false,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "vault_totp",
            description: "Blindly compute and inject a live TOTP verification code from Ohm Vault into a tab's OTP field after verifying the tab's eTLD+1 origin and the credential's Agent Access Policy. Never returns the code.",
            inputSchemaJSON: #"{"type":"object","properties":{"tabID":{"type":"string","description":"Target tab UUID (defaults to active tab)."},"credentialID":{"type":"string","description":"Credential UUID from vault_list."}},"required":["credentialID"]}"#,
            isReadOnly: false,
            isDestructive: false,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "vault_passkey",
            description: "Authorize an Ohm Vault WebAuthn P-256 passkey assertion for a tab's verified rpId under the credential's Agent Access Policy. Never exposes private key material.",
            inputSchemaJSON: #"{"type":"object","properties":{"tabID":{"type":"string","description":"Target tab UUID (defaults to active tab)."},"credentialID":{"type":"string","description":"Passkey UUID from vault_list."}},"required":["credentialID"]}"#,
            isReadOnly: false,
            isDestructive: false,
            isIdempotent: false
        )
    ]

    /// The tools external MCP clients may list and call; `tools/call` rejects every other name.
    public static let mcpToolNames: Set<String> = [
        "browser_tabs", "browser_search", "browser_fetch", "browser_focus", "browser_close", "browser_snapshot", "browser_read", "browser_act", "browser_batch",
        "browser_open", "browser_screenshot", "browser_repl", "browser_switch_engine",
        "browser_click_point", "browser_drag_point", "browser_ocr", "browser_challenge",
        "browser_navigate", "browser_pdf", "browser_viewport", "browser_wait", "browser_spaces", "browser_bring_to_front",
        "browser_control", "browser_evaluate", "browser_console", "browser_network", "browser_network_tap", "browser_split",
        "browser_space", "browser_pick", "browser_download", "history_search",
        "browser_webmcp_list", "browser_webmcp_call", "computer",
        "vault_list", "vault_fill", "vault_totp", "vault_passkey",
        "memory_recall", "memory_search", "memory_read", "memory_remember", "memory_forget", "memory_proposals",
        "memory_propose", "skills_list", "skills_show",
        // Scoped to the turn's own Space, so a client without one sees no threads or routines.
        "thread_list", "thread_read", "thread_message",
        "routine_list", "routine_create", "routine_pause", "routine_resume", "routine_delete", "routine_run_now"
    ]

    public static let mcpTools: [AgentToolDefinition] = allTools.filter { mcpToolNames.contains($0.name) }

    /// Host-confined project folder tools. Only Ohm's own Ask harnesses get them, never external MCP clients.
    public static let workspaceToolNames: Set<String> = [
        "workspace_create", "workspace_locate", "workspace_list", "workspace_read", "workspace_write", "workspace_run"
    ]

    public static let workspaceTools: [AgentToolDefinition] = allTools.filter { workspaceToolNames.contains($0.name) }

    /// The tools Ohm's per-thread Ask socket serves: everything external clients get, plus the workspace tools.
    public static let askMCPToolNames: Set<String> = mcpToolNames.union(workspaceToolNames)

    public static let askMCPTools: [AgentToolDefinition] = allTools.filter { askMCPToolNames.contains($0.name) }
}

/// Single policy choke point routing all tool calls from every harness, REPL, and MCP client.
public actor AgentToolDispatcher {
    public let bridge: (any OhmBrowserBridge)?
    public let memoryVault: MemoryVault?
    public let spendLedger: SpendLedger
    public let artifactsDirectory: URL
    public let workspaceService: OhmWorkspaceService
    public private(set) var attachedTabID: UUID?
    public private(set) var attachedTabIDs: Set<UUID> = []
    public private(set) var drivingSessionGeneration: UInt64 = 0
    public var replEvaluator: (@Sendable (String, AgentPolicyContext) async throws -> String)?

    public private(set) var drivingSession = DrivingSession()
    public private(set) var scopeTaintGate = ScopeTaintGate()
    public private(set) var dispatchGrantGate = DispatchGrantGate()
    public static let maxConcurrentBackgroundTabs = 8

    private var hasExplicitPendingGrant = false
    private var inScopeOrigins: Set<String> = []
    private var latestRefsByTabID: [UUID: [PageRef]] = [:]
    private var latestGenerationByTabID: [UUID: Int] = [:]
    private var latestWebMCPToolsByTabID: [UUID: [WebMCPToolDescriptor]] = [:]

    private var lastCallSignature: String?
    private var identicalCallStreak: Int = 0
    public let loopThreshold: Int
    /// Top-level `browser_evaluate` calls since the last batching tool; nested REPL/batch calls do not count.
    private var sequentialEvaluateCount = 0
    private var batchingCallDepth = 0
    static let batchingToolNames: Set<String> = ["browser_repl", "browser_batch", "browser_network_tap"]
    static let sequentialEvaluateTipThreshold = 3

    public init(
        bridge: (any OhmBrowserBridge)? = nil,
        memoryVault: MemoryVault? = nil,
        spendLedger: SpendLedger = SpendLedger(),
        loopThreshold: Int = 3,
        artifactsDirectory: URL? = nil,
        workspaceService: OhmWorkspaceService = OhmWorkspaceService()
    ) {
        self.bridge = bridge
        self.memoryVault = memoryVault
        self.spendLedger = spendLedger
        self.workspaceService = workspaceService
        self.loopThreshold = max(2, loopThreshold)
        self.artifactsDirectory = ArtifactJail(rootDirectory: artifactsDirectory).rootDirectory
    }

    public var drivingSessionState: DrivingSession.State {
        if drivingSession.killRevoked { return .killed }
        if drivingSession.humanDriving { return .humanDriving }
        if drivingSession.sessionActive && drivingSession.agentCanDispatch { return .active }
        return .idle
    }

    public func startDriving(attachedTabs: Int = 1) {
        drivingSession.start(attachedTabs: attachedTabs)
        drivingSessionGeneration &+= 1
    }

    public func humanTakeover() {
        drivingSession.humanTakeover()
        drivingSessionGeneration &+= 1
        revokeAllGrantsOnStop()
    }

    public func handBack(attachedTabs: Int = 1) {
        drivingSession.handBack(attachedTabs: attachedTabs)
        drivingSessionGeneration &+= 1
    }

    public func hardwareKill() {
        drivingSession.hardwareKill()
        drivingSessionGeneration &+= 1
        revokeAllGrantsOnStop()
    }

    public func stopDriving() {
        drivingSession.stop()
        drivingSessionGeneration &+= 1
        revokeAllGrantsOnStop()
    }

    /// Ends the session unless the kill switch already fired. The check and the stop share one actor turn, so a
    /// `hardwareKill()` can never land between them and get reset to `.idle` by `stop()`.
    public func stopDrivingUnlessKilled() {
        guard !drivingSession.killRevoked else { return }
        stopDriving()
    }

    public func issueDispatchGrant(bindingValid: Bool = true) {
        dispatchGrantGate.issueGrant(bindingValid: bindingValid)
        hasExplicitPendingGrant = true
    }

    public func invalidatePendingGrantsOnMutation() {
        dispatchGrantGate.invalidateOnMutation()
    }

    public func revokeAllGrantsOnStop() {
        dispatchGrantGate.revokeByStop()
        hasExplicitPendingGrant = false
    }

    public func markScopeCredentialed() {
        scopeTaintGate.markReadCredentialed()
    }

    public func resetScopeForNewRun(isPrivate: Bool = false, keepOnThisMac: Bool = false) {
        scopeTaintGate.resetForNewRun(isPrivate: isPrivate, keepOnThisMac: keepOnThisMac)
        inScopeOrigins.removeAll()
        latestRefsByTabID.removeAll()
        latestGenerationByTabID.removeAll()
        latestWebMCPToolsByTabID.removeAll()
    }

    public func setAttachedTabID(_ id: UUID?) {
        attachedTabID = id
        if let id {
            attachedTabIDs = [id]
        } else {
            attachedTabIDs.removeAll()
        }
    }

    public func setAttachedTabIDs(_ ids: Set<UUID>, activeTabID: UUID? = nil) {
        attachedTabIDs = ids
        if let activeTabID, ids.contains(activeTabID) {
            attachedTabID = activeTabID
            return
        }
        if let current = attachedTabID, ids.contains(current) {
            return
        }
        attachedTabID = ids.first
    }

    public func setREPLEvaluator(
        _ evaluator: (@Sendable (String, AgentPolicyContext) async throws -> String)?
    ) {
        self.replEvaluator = evaluator
    }

    public func resetLoopBreaker() {
        lastCallSignature = nil
        identicalCallStreak = 0
    }

    private enum RichToolError: Error {
        case stopped(contentJSON: String)
    }

    public func dispatch(
        _ call: AgentToolCall,
        context: AgentPolicyContext = AgentPolicyContext()
    ) async -> AgentToolResult {
        do {
            let args = try decodeArguments(call.argumentsJSON)

            // 1. Loop / stall breaker: 3 identical (tool, argsHash) calls -> deny & park.
            let signature = Self.callSignature(name: call.name, argumentsJSON: call.argumentsJSON)
            if signature == lastCallSignature {
                identicalCallStreak += 1
            } else {
                lastCallSignature = signature
                identicalCallStreak = 1
            }
            if identicalCallStreak >= loopThreshold {
                throw AgentDispatchError.loopBreakerTripped(tool: call.name, consecutiveCount: identicalCallStreak)
            }

            // 2. Trust Dial enforcement.
            try enforceTrustDial(toolName: call.name, mode: context.trustDialMode)

            // 3. Configure ScopeTaintGate for this dispatch.
            await configureScopeTaintGate(context: context)

            // 4. Enforce Private Space zero-read gate and DrivingSession gate.
            try enforcePrivateSpaceReadGate(for: call.name, context: context)
            try enforceComputerUseGate(for: call.name, context: context)
            try await enforceDrivingSession(for: call.name, context: context)

            // 5. Execute tool against policy gates.
            let batching = Self.batchingToolNames.contains(call.name)
            if batching { batchingCallDepth += 1 }
            defer { if batching { batchingCallDepth -= 1 } }
            let payload = try await executeTool(name: call.name, args: args, context: context)
            return AgentToolResult(
                callID: call.id, toolName: call.name, isError: false,
                contentJSON: noteEvaluateStreak(toolName: call.name, payload: payload))
        } catch RichToolError.stopped(let payload) {
            return AgentToolResult(
                callID: call.id,
                toolName: call.name,
                isError: true,
                contentJSON: payload
            )
        } catch let error as AgentDispatchError where error == .humanDriving {
            // Structured pause payload so any harness resumes from the same fields the pill shows.
            var pausePayload: [String: Any] = [
                "kind": "human_takeover",
                "error": "humanDriving",
                "paused": true,
                "attachedTabs": drivingSession.attachedTabCount,
                "nextStep": "Finish the challenge in the tab, then press Resume (⌘⏎) or focus the tab to resume.",
                "resumeVia": "handBack"
            ]
            if let tabID = attachedTabID {
                pausePayload["tabID"] = tabID.uuidString
                if let bridge {
                    let urlString = await resolveTabURLString(tabID: tabID, bridge: bridge)
                    if !urlString.isEmpty { pausePayload["url"] = urlString }
                }
            }
            return AgentToolResult(
                callID: call.id,
                toolName: call.name,
                isError: true,
                contentJSON: encodeJSON(pausePayload)
            )
        } catch {
            return AgentToolResult(
                callID: call.id,
                toolName: call.name,
                isError: true,
                contentJSON: encodeJSON(["error": "\(error)"])
            )
        }
    }

    /// Counts top-level `browser_evaluate` calls in a row; from the third on, the result carries an `ohmTip` that points
    /// at one batched `browser_repl` or `browser_network_tap` call instead.
    private func noteEvaluateStreak(toolName: String, payload: String) -> String {
        if Self.batchingToolNames.contains(toolName) {
            sequentialEvaluateCount = 0
            return payload
        }
        guard toolName == "browser_evaluate", batchingCallDepth == 0 else { return payload }
        sequentialEvaluateCount += 1
        let count = sequentialEvaluateCount
        guard count >= Self.sequentialEvaluateTipThreshold, var dict = OhmJSON.parseObject(payload) else { return payload }
        dict["ohmTip"] = "[ohm tip: \(count) sequential browser_evaluate calls — batch multi-page or multi-item extraction in one browser_repl call (Promise.all) or browser_network_tap for 10x faster execution]"
        return encodeJSON(dict)
    }

    /// After a page read: when the tab's tap already holds JSON/GraphQL responses, one line says so, so the agent reads
    /// the payload instead of scraping the DOM. Nil (and nothing added) when the tap is empty or unavailable.
    private func networkTapHint(tabID: UUID, bridge: any OhmBrowserBridge, context: AgentPolicyContext) async -> String? {
        guard !context.isPrivateSpace,
              let entries = try? await bridge.networkTap(tabID: tabID, sinceMs: nil, urlContains: nil),
              let sample = entries.last
        else { return nil }
        // Query strings can carry tokens and rarely help pick the endpoint.
        let sampleURL = sample.url.split(whereSeparator: { $0 == "?" || $0 == "#" }).first.map(String.init) ?? sample.url
        return "[networkTap: \(entries.count) JSON/GraphQL response(s) captured (e.g. \(sampleURL)) — call browser_network_tap to read structured data directly]"
    }

    private func executeTool(
        name: String,
        args: [String: Any],
        context: AgentPolicyContext
    ) async throws -> String {
        switch name {
        case "browser_tabs":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabs = await bridge.listTabs(includePrivate: false).filter { !$0.isPrivate }
            return try encodeCodable(tabs)

        case "browser_search":
            let queries: [String]
            if let list = args["queries"] as? [String], !list.isEmpty {
                queries = list
            } else if let single = args["query"] as? String, !single.isEmpty {
                queries = [single]
            } else {
                throw AgentDispatchError.invalidArguments("browser_search requires 'query' or non-empty 'queries'")
            }
            let limit = Self.intArg(args["limit"]) ?? 8
            let defaultFetchTop = queries.count > 1 ? 2 : 3
            let fetchTop = Self.intArg(args["fetchTop"]) ?? defaultFetchTop
            let grep = (args["grep"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let maxChars = Self.intArg(args["maxChars"]) ?? (fetchTop > 1 ? 3_800 : 10_000)
            var responses = await BrowserFetchService.searchMany(
                queries: queries, limit: limit, fetchTop: fetchTop, grep: grep, maxChars: maxChars
            )
            if let bridge, !context.isPrivateSpace {
                for rIdx in responses.indices {
                    guard var fetched = responses[rIdx].fetched else { continue }
                    let blocked: [(Int, String)] = fetched.enumerated().compactMap { idx, page in
                        let st = page.status
                        return (page.needsBrowserFallback == true || st == 403 || st == 429 || st == 503)
                            ? (idx, page.url) : nil
                    }
                    if !blocked.isEmpty {
                        let recovered = await blocked.concurrentMap { item -> (Int, BrowserFetchService.FetchedPage?) in
                            let (idx, rawURL) = item
                            guard let url = URL(string: rawURL) else { return (idx, nil) }
                            do {
                                let tab = try await bridge.openBackgroundTab(url: url)
                                defer { Task { _ = await bridge.closeTab(id: tab.id) } }
                                let read = try await bridge.readPage(tabID: tab.id)
                                let joined = read.paragraphs.joined(separator: "\n")
                                let capped = joined.count > maxChars ? String(joined.prefix(maxChars)) + "…" : joined
                                if !capped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    return (idx, BrowserFetchService.FetchedPage(
                                        url: rawURL, finalURL: read.url.isEmpty ? rawURL : read.url,
                                        status: 200, contentType: "text/html (browser-fallback)",
                                        title: read.title, text: capped,
                                        links: Array(read.links.prefix(12)),
                                        truncated: joined.count > maxChars, error: nil
                                    ))
                                }
                            } catch {}
                            return (idx, nil)
                        }
                        for (idx, fixed) in recovered {
                            if let fixed { fetched[idx] = fixed }
                        }
                        let orig = responses[rIdx]
                        responses[rIdx] = BrowserFetchService.SearchResponse(
                            query: orig.query, hits: orig.hits, fetched: fetched, error: orig.error
                        )
                    }
                }
            }
            scopeTaintGate.markReadUntrusted()
            if !context.isPrivateSpace {
                for resp in responses {
                    for hit in resp.hits {
                        if let u = URL(string: hit.url), let origin = Self.canonicalOrigin(for: u) {
                            inScopeOrigins.insert(origin)
                        }
                    }
                }
            }
            if args["queries"] != nil {
                return try encodeCodable(responses)
            }
            return try encodeCodable(responses[0])

        case "browser_fetch":
            let rawURLs: [String]
            if let list = args["urls"] as? [String], !list.isEmpty {
                rawURLs = list
            } else if let single = args["url"] as? String, !single.isEmpty {
                rawURLs = [single]
            } else {
                throw AgentDispatchError.invalidArguments("browser_fetch requires 'url' or non-empty 'urls'")
            }
            let isBatchFetch = rawURLs.count > 1
            let maxChars = Self.intArg(args["maxChars"]) ?? (isBatchFetch ? 4_500 : 12_000)
            let maxLinks = Self.intArg(args["maxLinks"]) ?? (isBatchFetch ? 12 : 40)
            let grepPattern = (args["grep"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            var pages = await BrowserFetchService.fetchMany(urls: rawURLs, maxChars: maxChars, maxLinks: maxLinks, grep: grepPattern)
            // Transparent browser fallback: a public site that blocks headless fetch (403/429/503, a bot wall) or
            // fails its TLS handshake is read through an ephemeral background tab in the same call.
            if let bridge, !context.isPrivateSpace {
                let blocked: [(Int, String)] = pages.enumerated().compactMap { idx, page in
                    let st = page.status
                    return (page.needsBrowserFallback == true || st == 403 || st == 429 || st == 503) ? (idx, page.url) : nil
                }
                if !blocked.isEmpty {
                    let recovered = await blocked.concurrentMap { item -> (Int, BrowserFetchService.FetchedPage?) in
                        let (idx, rawURL) = item
                        guard let url = URL(string: rawURL) else { return (idx, nil) }
                        do {
                            let tab = try await bridge.openBackgroundTab(url: url)
                            defer { Task { _ = await bridge.closeTab(id: tab.id) } }
                            let read = try await bridge.readPage(tabID: tab.id)
                            // Drop leading short nav-link boilerplate lines if a substantial table/heading follows
                            let joined = read.paragraphs.joined(separator: "\n")
                            let effBudget = max(maxChars, 18_000)
                            let capped = joined.count > effBudget ? String(joined.prefix(effBudget)) + "…" : joined
                            if !capped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                return (idx, BrowserFetchService.FetchedPage(
                                    url: rawURL,
                                    finalURL: read.url.isEmpty ? rawURL : read.url,
                                    status: 200,
                                    contentType: "text/html (browser-fallback)",
                                    title: read.title,
                                    text: capped,
                                    links: Array(read.links.prefix(maxLinks)),
                                    truncated: joined.count > maxChars,
                                    error: nil
                                ))
                            }
                        } catch {}
                        return (idx, nil)
                    }
                    for (idx, fixed) in recovered {
                        if let fixed { pages[idx] = fixed }
                    }
                }
            }
            scopeTaintGate.markReadUntrusted()
            if !context.isPrivateSpace {
                for p in pages {
                    if let u = URL(string: p.finalURL), let origin = Self.canonicalOrigin(for: u) {
                        inScopeOrigins.insert(origin)
                    }
                }
            }
            if args["urls"] != nil {
                return try encodeCodable(pages)
            }
            return try encodeCodable(pages[0])

        case "browser_open":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let returnSnapshot = (args["returnSnapshot"] as? Bool) ?? true
            let returnRead = (args["returnRead"] as? Bool) ?? false
            guard let rawURLs = args["urls"] as? [String], !rawURLs.isEmpty else {
                return try await openTab(
                    rawURL: args["url"] as? String,
                    background: (args["background"] as? Bool) ?? true,
                    returnSnapshot: returnSnapshot,
                    returnRead: returnRead,
                    bridge: bridge,
                    context: context
                )
            }
            // Multi-page research: cap batch background opens at `maxConcurrentBackgroundTabs` (8) so we never
            // return tab IDs that the bridge immediately evicts in the same call.
            let capped = Array(rawURLs.prefix(12))
            var results = [String](repeating: "", count: capped.count)
            var validIndices: [Int] = []
            for (idx, raw) in capped.enumerated() {
                if URL(string: raw) != nil {
                    validIndices.append(idx)
                } else {
                    results[idx] = encodeJSON(["url": raw, "error": "\(AgentDispatchError.invalidArguments("Invalid or missing 'url'"))"])
                }
            }
            let firstWave = Array(validIndices.prefix(Self.maxConcurrentBackgroundTabs))
            if !firstWave.isEmpty {
                let firstOpened = await firstWave.concurrentMap { idx -> (Int, String) in
                    let rawURL = capped[idx]
                    do {
                        let json = try await self.openTab(
                            rawURL: rawURL, background: true, returnSnapshot: returnSnapshot, returnRead: returnRead, bridge: bridge, context: context
                        )
                        return (idx, json)
                    } catch {
                        return (idx, self.encodeJSON(["url": rawURL, "error": "\(error)"]))
                    }
                }
                for (idx, json) in firstOpened {
                    results[idx] = json
                }
            }
            for idx in validIndices.dropFirst(Self.maxConcurrentBackgroundTabs) {
                results[idx] = encodeJSON([
                    "url": capped[idx],
                    "skipped": true,
                    "error": "Skipped: max \(Self.maxConcurrentBackgroundTabs) background tabs per call"
                ])
            }
            return "[" + results.joined(separator: ",") + "]"

        case "browser_close":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            let ok = await bridge.closeTab(id: tabID)
            if ok { forgetClosedTab(tabID) }
            return encodeJSON(["ok": ok, "tabID": tabID.uuidString])

        case "browser_focus":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            let ok = await bridge.focusTab(id: tabID)
            if ok {
                attachedTabID = tabID
                attachedTabIDs.insert(tabID)
                invalidatePendingGrantsOnMutation()
            }
            return encodeJSON(["ok": ok, "tabID": tabID.uuidString])

        case "browser_switch_engine":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            let compat = (args["compatibility"] as? Bool) ?? true
            let ok = await bridge.switchEngine(tabID: tabID, compatibility: compat)
            if ok {
                invalidatePendingGrantsOnMutation()
            }
            return encodeJSON(["ok": ok, "tabID": tabID.uuidString, "compatibility": compat])

        case "browser_snapshot":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            let interactiveOnly = (args["interactiveOnly"] as? Bool) ?? true
            let showHidden = (args["showHidden"] as? Bool) ?? false
            let selector = args["selector"] as? String
            let rootRef = (args["ref"] as? String) ?? (args["rootRef"] as? String)
            let snap = try await captureAndRecordSnapshot(
                tabID: tabID,
                interactiveOnly: interactiveOnly,
                showHidden: showHidden,
                selector: selector,
                rootRef: rootRef,
                bridge: bridge,
                context: context
            )
            let maxChars = min(max((args["maxChars"] as? Int) ?? 16_000, 2_000), 24_000)
            var dict = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(snap)) as? [String: Any]) ?? [:]
            // Models act on the tree's `[eN]` ids. The structured `refs` (rects, fingerprints, origins) repeat the tree
            // and roughly doubled every snapshot result, so only REPL helpers that need boxes ask for them.
            if (args["includeRefs"] as? Bool) != true {
                dict.removeValue(forKey: "refs")
            }
            if snap.tree.count > maxChars {
                dict["tree"] = Self.compactSnapshotTree(snap.tree, maxChars: maxChars, footer: Self.snapshotTruncationFooter)
                dict["truncated"] = true
            }
            if let hint = await networkTapHint(tabID: tabID, bridge: bridge, context: context) {
                dict["networkTapHint"] = hint
            }
            return encodeJSON(dict)

        case "browser_navigate":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            guard let rawAction = args["action"] as? String else {
                throw AgentDispatchError.invalidArguments("Missing 'action'")
            }
            let navAction = rawAction.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard ["goto", "back", "forward", "reload"].contains(navAction) else {
                throw AgentDispatchError.invalidArguments("Unsupported navigation action '\(rawAction)'")
            }
            var targetURL: URL?
            if navAction == "goto" {
                guard let rawURL = args["url"] as? String, let parsed = URL(string: rawURL) else {
                    throw AgentDispatchError.invalidArguments("Invalid or missing 'url' for goto")
                }
                let targetOrigin = Self.canonicalOrigin(for: parsed) ?? parsed.absoluteString.lowercased()
                let isExternalOrigin = !inScopeOrigins.isEmpty && !inScopeOrigins.contains(targetOrigin)
                if isExternalOrigin && scopeTaintGate.readUntrusted && scopeTaintGate.readCredentialed {
                    scopeTaintGate.requestOutOfScopeEgress(approved: false)
                    if !scopeTaintGate.egressAllowed {
                        throw AgentDispatchError.outOfScopeEgressBlocked(origin: targetOrigin)
                    }
                }
                if Self.isSensitiveURL(parsed) {
                    try await requireHighImpactGrant(
                        AgentApprovalRequest(
                            toolName: name,
                            domain: parsed.host ?? "",
                            actionSummary: Self.humanSensitiveURLApprovalTitle(for: parsed),
                            reversibility: .ohmCanUndo
                        ),
                        tabID: tabID,
                        ref: nil,
                        context: context
                    )
                }
                targetURL = parsed
            }
            let updatedTab = try await bridge.navigate(tabID: tabID, action: navAction, url: targetURL)
            if !context.isPrivateSpace,
               let navURL = URL(string: updatedTab.urlString),
               let origin = Self.canonicalOrigin(for: navURL) {
                inScopeOrigins.insert(origin)
            }
            invalidatePendingGrantsOnMutation()
            let returnSnapshot = (args["returnSnapshot"] as? Bool) ?? true
            return try await encodeTabWithOptionalSnapshot(
                tab: updatedTab,
                returnSnapshot: returnSnapshot,
                bridge: bridge,
                context: context
            )

        case "browser_pdf":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            let pdfData = try await bridge.exportPDF(tabID: tabID)
            if let filename = args["filename"] as? String, !filename.isEmpty {
                let jail = ArtifactJail(rootDirectory: artifactsDirectory)
                let destURL = try jail.resolveURL(for: filename, createRootIfNeeded: true)
                try FileManager.default.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try pdfData.write(to: destURL, options: .atomic)
                return encodeJSON([
                    "byteCount": pdfData.count,
                    "path": jail.relativePath(for: destURL)
                ])
            }
            return encodeJSON([
                "byteCount": pdfData.count,
                "base64PDF": pdfData.base64EncodedString()
            ])

        case "browser_viewport":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            guard let width = Self.intArg(args["width"]),
                  let height = Self.intArg(args["height"]),
                  width > 0, height > 0 else {
                throw AgentDispatchError.invalidArguments("Viewport width and height must be positive integers")
            }
            let ok = try await bridge.setViewportSize(tabID: tabID, width: width, height: height)
            if ok {
                invalidatePendingGrantsOnMutation()
            }
            return encodeJSON([
                "ok": ok,
                "tabID": tabID.uuidString,
                "width": width,
                "height": height
            ])

        case "browser_wait":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            guard let selector = args["selector"] as? String, !selector.isEmpty else {
                throw AgentDispatchError.invalidArguments("Missing 'selector'")
            }
            let timeoutMs = max(0, min(Self.intArg(args["timeoutMs"]) ?? 5000, 60_000))
            let found = try await bridge.waitForSelector(tabID: tabID, selector: selector, timeoutMs: timeoutMs)
            return encodeJSON([
                "found": found,
                "selector": selector,
                "tabID": tabID.uuidString
            ])

        case "browser_spaces":
            guard !context.isPrivateSpace else {
                return "[]"
            }
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let spaces = await bridge.listSpaces()
            return try encodeCodable(spaces)

        case "browser_control":
            guard !context.isPrivateSpace else {
                throw AgentDispatchError.privateSpaceReadBlocked
            }
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            guard let action = (args["action"] as? String)?.lowercased(), !action.isEmpty else {
                throw AgentDispatchError.invalidArguments("Missing required 'action' parameter")
            }
            // Split, Space and routine actions go through their own tools, so the same tab, origin and approval
            // rules apply however the agent asks.
            let subaction = (args["subaction"] as? String)?.lowercased()
            let routed = try await controlTool(
                for: action, subaction: subaction, args: args, bridge: bridge, context: context)
            if let routed {
                var routedArgs = args
                if routed != "browser_split" && routed != "browser_space" {
                    routedArgs.removeValue(forKey: "action")
                } else {
                    routedArgs["action"] = subaction ?? (routed == "browser_space" ? "list" : "open")
                }
                try await enforceDrivingSession(for: routed, context: context)
                return try await executeTool(name: routed, args: routedArgs, context: context)
            }
            var params: [String: String] = [:]
            for (k, v) in args where k != "action" {
                if let s = v as? String {
                    params[k] = s
                } else if let b = v as? Bool {
                    params[k] = b ? "true" : "false"
                } else if let n = v as? NSNumber {
                    params[k] = n.stringValue
                }
            }
            return try await bridge.performBrowserControl(action: action, params: params)

        case "browser_bring_to_front":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            let ok = await bridge.bringBackgroundTabToFront(id: tabID)
            if ok {
                attachedTabID = tabID
                attachedTabIDs.insert(tabID)
                invalidatePendingGrantsOnMutation()
            }
            return encodeJSON(["ok": ok, "tabID": tabID.uuidString])

        case "browser_read":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            if let rawIDs = args["tabIDs"] as? [String], !rawIDs.isEmpty {
                let capped = Array(rawIDs.prefix(8))
                let reads = await capped.concurrentMap { raw -> String in
                    do {
                        let tid = try await self.resolveAndAuthorizeTabID(from: ["tabID": raw], bridge: bridge)
                        let r = try await bridge.readPage(tabID: tid)
                        return try await self.encodeCodable(r)
                    } catch {
                        return self.encodeJSON(["tabID": raw, "error": "\(error)"])
                    }
                }
                scopeTaintGate.markReadUntrusted()
                return "[" + reads.joined(separator: ",") + "]"
            }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            let readResult = try await bridge.readPage(tabID: tabID)
            scopeTaintGate.markReadUntrusted()
            if Self.isCredentialedContent(
                urlString: readResult.url,
                title: readResult.title,
                body: readResult.paragraphs.joined(separator: " ")
            ) {
                scopeTaintGate.markReadCredentialed()
            }
            if !context.isPrivateSpace,
               let readURL = URL(string: readResult.url),
               let origin = Self.canonicalOrigin(for: readURL) {
                inScopeOrigins.insert(origin)
            }
            return try encodeCodable(readResult)

        case "browser_act":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            guard let ref = args["ref"] as? String, !ref.isEmpty,
                  let rawAction = args["action"] as? String, !rawAction.isEmpty else {
                throw AgentDispatchError.invalidArguments("Missing 'ref' or 'action'")
            }
            let text = try await resolveActionText(rawAction: rawAction, args: args, tabID: tabID, bridge: bridge, context: context)
            let clearFirstOverride = args["clearFirst"] as? Bool
            let returnSnapshot = (args["returnSnapshot"] as? Bool) ?? true
            let previousURL = await resolveTabURLString(tabID: tabID, bridge: bridge)
            let result = try await performValidatedAction(
                toolName: name,
                tabID: tabID,
                ref: ref,
                rawAction: rawAction,
                text: text,
                clearFirstOverride: clearFirstOverride,
                bridge: bridge,
                context: context
            )
            if returnSnapshot, result.ok, !context.isPrivateSpace {
                let lowerAction = rawAction.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                await settleAfterAction(
                    mayNavigate: lowerAction == "click" || lowerAction == "press" || lowerAction == "submit",
                    tabID: tabID,
                    bridge: bridge
                )
                if let snap = try? await captureAndRecordSnapshot(
                    tabID: tabID,
                    bridge: bridge,
                    context: context
                ) {
                    let navigated = !previousURL.isEmpty && snap.url != previousURL
                    let maxTreeChars = (navigated || snap.diff.isEmpty) ? 4000 : 2000
                    return encodeJSON([
                        "ok": result.ok,
                        "ref": result.ref,
                        "action": result.action,
                        "detail": result.detail,
                        "url": snap.url,
                        "title": snap.title,
                        "generation": snap.generation,
                        "diff": snap.diff,
                        "tree": Self.compactSnapshotTree(snap.tree, maxChars: maxTreeChars),
                        "refsCount": snap.refsCount
                    ])
                }
            }
            return try encodeCodable(result)

        case "browser_batch":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            guard let rawActions = args["actions"] as? [[String: Any]], !rawActions.isEmpty else {
                throw AgentDispatchError.invalidArguments("Missing or empty 'actions' array")
            }
            guard rawActions.count <= 24 else {
                throw AgentDispatchError.invalidArguments("browser_batch supports at most 24 actions per call (got \(rawActions.count))")
            }

            let previousURL = await resolveTabURLString(tabID: tabID, bridge: bridge)
            var results: [[String: Any]] = []
            var completedCount = 0
            var stopErrorMessage: String?
            var ranInteractiveTrigger = false

            for (index, step) in rawActions.enumerated() {
                do {
                    try enforceTrustDial(toolName: "browser_act", mode: context.trustDialMode)
                    await configureScopeTaintGate(context: context)
                    try await enforceDrivingSession(for: "browser_act", context: context)

                    guard let ref = step["ref"] as? String, !ref.isEmpty,
                          let rawAction = step["action"] as? String, !rawAction.isEmpty else {
                        throw AgentDispatchError.invalidArguments("Missing 'ref' or 'action' at batch step \(index)")
                    }
                    let text = try await resolveActionText(
                        rawAction: rawAction, args: step, tabID: tabID, bridge: bridge, context: context)
                    let clearFirstOverride = step["clearFirst"] as? Bool
                    let stepResult = try await performValidatedAction(
                        toolName: "browser_batch",
                        tabID: tabID,
                        ref: ref,
                        rawAction: rawAction,
                        text: text,
                        clearFirstOverride: clearFirstOverride,
                        bridge: bridge,
                        context: context
                    )
                    let lowerStep = rawAction.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if lowerStep == "click" || lowerStep == "press" || lowerStep == "submit" {
                        ranInteractiveTrigger = true
                    }
                    results.append([
                        "index": index,
                        "ok": stepResult.ok,
                        "ref": stepResult.ref,
                        "action": stepResult.action,
                        "detail": stepResult.detail
                    ])
                    if !stepResult.ok {
                        stopErrorMessage = stepResult.detail.isEmpty ? "Action failed at batch step \(index)" : stepResult.detail
                        break
                    }
                    completedCount += 1
                } catch {
                    stopErrorMessage = "\(error)"
                    break
                }
            }

            var finalSnap: AgentSnapshotResult?
            if !context.isPrivateSpace {
                if completedCount > 0 {
                    await settleAfterAction(mayNavigate: ranInteractiveTrigger, tabID: tabID, bridge: bridge)
                }
                finalSnap = try? await captureAndRecordSnapshot(
                    tabID: tabID,
                    bridge: bridge,
                    context: context
                )
            }

            let navigated = finalSnap.map { !previousURL.isEmpty && $0.url != previousURL } ?? false
            let maxTreeChars = (navigated || (finalSnap?.diff.isEmpty ?? true)) ? 4000 : 2000
            var payload: [String: Any] = [
                "ok": stopErrorMessage == nil,
                "completedCount": completedCount,
                "totalCount": rawActions.count,
                "results": results,
                "diff": finalSnap?.diff ?? "",
                "tree": finalSnap.map { Self.compactSnapshotTree($0.tree, maxChars: maxTreeChars) } ?? "",
                "url": finalSnap?.url ?? previousURL,
                "title": finalSnap?.title ?? "",
                "refsCount": finalSnap?.refsCount ?? 0
            ]
            if let stopErrorMessage {
                payload["error"] = stopErrorMessage
                throw RichToolError.stopped(contentJSON: encodeJSON(payload))
            }
            return encodeJSON(payload)

        case "browser_click_point":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            guard let x = Self.doubleArg(args["x"]), let y = Self.doubleArg(args["y"]) else {
                throw AgentDispatchError.invalidArguments("browser_click_point requires numeric 'x' and 'y'")
            }
            let clickSettleMs = Self.intArg(args["settleMs"]) ?? 3000
            let clickReturnSnapshot = (args["returnSnapshot"] as? Bool) ?? true
            let clickResult = try await bridge.clickAtPoint(tabID: tabID, x: x, y: y)
            if clickResult.ok {
                invalidatePendingGrantsOnMutation()
            }
            if clickReturnSnapshot, clickResult.ok, !context.isPrivateSpace {
                try? await Task.sleep(nanoseconds: UInt64(max(0, clickSettleMs)) * 1_000_000)
                if let snap = try? await captureAndRecordSnapshot(
                    tabID: tabID,
                    bridge: bridge,
                    context: context
                ) {
                    return encodeJSON([
                        "ok": clickResult.ok,
                        "action": clickResult.action,
                        "detail": clickResult.detail,
                        "url": snap.url,
                        "title": snap.title,
                        "generation": snap.generation,
                        "diff": snap.diff,
                        "tree": Self.compactSnapshotTree(snap.tree, maxChars: 2000),
                        "refsCount": snap.refsCount
                    ])
                }
            }
            return try encodeCodable(clickResult)

        case "browser_drag_point":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            guard let fromX = Self.doubleArg(args["fromX"]), let fromY = Self.doubleArg(args["fromY"]),
                  let toX = Self.doubleArg(args["toX"]), let toY = Self.doubleArg(args["toY"]) else {
                throw AgentDispatchError.invalidArguments("browser_drag_point requires numeric 'fromX', 'fromY', 'toX', 'toY'")
            }
            let dragSteps = Self.intArg(args["steps"]) ?? 20
            let dragSettleMs = Self.intArg(args["settleMs"]) ?? 1500
            let dragReturnSnapshot = (args["returnSnapshot"] as? Bool) ?? true
            let dragResult = try await bridge.dragPoint(
                tabID: tabID,
                fromX: fromX,
                fromY: fromY,
                toX: toX,
                toY: toY,
                steps: dragSteps
            )
            if dragResult.ok {
                invalidatePendingGrantsOnMutation()
            }
            if dragReturnSnapshot, dragResult.ok, !context.isPrivateSpace {
                try? await Task.sleep(nanoseconds: UInt64(max(0, dragSettleMs)) * 1_000_000)
                if let snap = try? await captureAndRecordSnapshot(
                    tabID: tabID,
                    bridge: bridge,
                    context: context
                ) {
                    return encodeJSON([
                        "ok": dragResult.ok,
                        "action": dragResult.action,
                        "detail": dragResult.detail,
                        "url": snap.url,
                        "title": snap.title,
                        "generation": snap.generation,
                        "diff": snap.diff,
                        "tree": Self.compactSnapshotTree(snap.tree, maxChars: 2000),
                        "refsCount": snap.refsCount
                    ])
                }
            }
            return try encodeCodable(dragResult)

        case "browser_ocr":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            var cropRect: CGRect?
            if let x = Self.doubleArg(args["x"]), let y = Self.doubleArg(args["y"]),
               let width = Self.doubleArg(args["width"]), let height = Self.doubleArg(args["height"]),
               width > 0, height > 0 {
                cropRect = CGRect(x: x, y: y, width: width, height: height)
            }
            let ocr = try await bridge.recognizeText(tabID: tabID, cssRect: cropRect)
            scopeTaintGate.markReadUntrusted()
            return try encodeCodable(ocr)

        case "browser_challenge":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            let challenge = try await bridge.detectChallenge(tabID: tabID)
            scopeTaintGate.markReadUntrusted()
            guard let challenge else { return encodeJSON(["challenge": NSNull()]) }
            var challengePayload: [String: Any] = ["kind": challenge.kind]
            if let ref = challenge.ref { challengePayload["ref"] = ref }
            if let rect = challenge.rect {
                challengePayload["rect"] = [
                    "x": rect.origin.x, "y": rect.origin.y,
                    "width": rect.size.width, "height": rect.size.height
                ]
            }
            return encodeJSON(["challenge": challengePayload])

        case "browser_screenshot":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            let annotated = (args["annotated"] as? Bool) ?? false
            let requested = ((args["format"] as? String)?.lowercased()).flatMap { $0 == "jpg" ? .jpeg : ScreenshotFormat(rawValue: $0) } ?? .png
            let rawData = try await bridge.screenshot(
                tabID: tabID, annotated: annotated, fullPage: (args["fullPage"] as? Bool) ?? false)
            let image = await ScreenshotScaler.encode(rawData, format: requested)
            return encodeJSON([
                "tabID": tabID.uuidString,
                "byteCount": image.data.count,
                "mimeType": image.format.mimeType,
                image.format == .jpeg ? "base64JPEG" : "base64PNG": image.data.base64EncodedString()
            ])

        case "browser_webmcp_list":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            let tools = try await bridge.listWebMCPTools(tabID: tabID)
            scopeTaintGate.markReadUntrusted()
            let tabURLString = await resolveTabURLString(tabID: tabID, bridge: bridge)
            let toolCorpus = tools.map { "\($0.name) \($0.description) \($0.inputSchemaJSON)" }.joined(separator: " ")
            if Self.isCredentialedContent(urlString: tabURLString, title: "", body: toolCorpus) {
                scopeTaintGate.markReadCredentialed()
            }
            if !context.isPrivateSpace,
               let tabURL = URL(string: tabURLString),
               let origin = Self.canonicalOrigin(for: tabURL) {
                inScopeOrigins.insert(origin)
            }
            latestWebMCPToolsByTabID[tabID] = tools
            return try encodeCodable(tools)

        case "browser_webmcp_call":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            guard let toolName = args["name"] as? String, !toolName.isEmpty else {
                throw AgentDispatchError.invalidArguments("Missing 'name'")
            }
            let argumentsJSON: String
            if let rawArgs = args["argumentsJSON"] as? String {
                let trimmed = rawArgs.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    argumentsJSON = "{}"
                } else {
                    guard let data = trimmed.data(using: .utf8),
                          (try? JSONSerialization.jsonObject(with: data)) != nil else {
                        throw AgentDispatchError.invalidArguments("Invalid 'argumentsJSON'")
                    }
                    argumentsJSON = trimmed
                }
            } else if let argDict = args["arguments"] as? [String: Any] {
                argumentsJSON = encodeJSON(argDict)
            } else {
                argumentsJSON = "{}"
            }

            let tabURLString = await resolveTabURLString(tabID: tabID, bridge: bridge)
            let domain = await resolveTabDomain(tabID: tabID, bridge: bridge)
            if let tabURL = URL(string: tabURLString),
               let targetOrigin = Self.canonicalOrigin(for: tabURL) {
                let isExternalOrigin = !inScopeOrigins.isEmpty && !inScopeOrigins.contains(targetOrigin)
                if isExternalOrigin && scopeTaintGate.readUntrusted && scopeTaintGate.readCredentialed {
                    scopeTaintGate.requestOutOfScopeEgress(approved: false)
                    if !scopeTaintGate.egressAllowed {
                        throw AgentDispatchError.outOfScopeEgressBlocked(origin: targetOrigin)
                    }
                }
            }

            let matchedDescriptor = latestWebMCPToolsByTabID[tabID]?.first(where: { $0.name == toolName })
            let summaryText = "\(argumentsJSON) \(matchedDescriptor?.description ?? "")"
            let isCheckoutOrPay = Self.requiresCheckoutOrSubmitApproval(
                action: toolName,
                ref: toolName,
                text: summaryText,
                domain: domain
            )
            let isSubmitTool = Self.isSubmitSendOrDelete(
                action: toolName,
                ref: matchedDescriptor?.source ?? "",
                text: summaryText
            )
            let allowPurchaseBypass = context.trustDialMode == .handsFree && context.allowUnattendedPurchases && !context.isPrivateSpace
            if (isCheckoutOrPay && !allowPurchaseBypass) || (isSubmitTool && context.trustDialMode != .handsFree) {
                try await requireHighImpactGrant(
                    AgentApprovalRequest(
                        toolName: name,
                        domain: domain,
                        actionSummary: Self.humanSiteFeatureApprovalTitle(
                            toolName: toolName,
                            domain: domain,
                            isCheckoutOrPay: isCheckoutOrPay
                        ),
                        reversibility: isCheckoutOrPay ? .irreversible : .siteCanUndo,
                        tabID: tabID,
                        ref: toolName
                    ),
                    tabID: tabID,
                    ref: toolName,
                    context: context
                )
            }

            let callResult = try await bridge.callWebMCPTool(tabID: tabID, name: toolName, argumentsJSON: argumentsJSON)
            if callResult.succeeded {
                invalidatePendingGrantsOnMutation()
            }
            if Self.isCredentialedContent(urlString: tabURLString, title: "", body: callResult.outputJSON) {
                scopeTaintGate.markReadCredentialed()
            }
            return try encodeCodable(callResult)

        case "browser_evaluate":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            let rawQuery = ((args["query"] as? String) ?? (args["expression"] as? String))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let presetName = rawQuery?.lowercased()
            let tabURL = await resolveTabURLString(tabID: tabID, bridge: bridge)
            let output: String
            var payload: [String: Any] = ["tabID": tabID.uuidString]
            if let presetName, let safeJS = Self.safeEvaluateExpression(for: presetName) {
                output = try await bridge.evaluateReadOnly(tabID: tabID, expression: safeJS)
                payload["query"] = presetName
            } else {
                guard args["query"] == nil, let expression = rawQuery, !expression.isEmpty else {
                    throw AgentDispatchError.invalidArguments(
                        "browser_evaluate needs `expression` (JavaScript) or a `query` preset: title, url, selection, headings, status_text, visible_text, links_count"
                    )
                }
                guard expression.count <= Self.maxEvaluateExpressionChars else {
                    throw AgentDispatchError.invalidArguments("`expression` is over \(Self.maxEvaluateExpressionChars) characters; move longer logic into browser_repl")
                }
                let world = ((args["world"] as? String) ?? "agent").lowercased()
                guard world == "agent" || world == "page" else {
                    throw AgentDispatchError.invalidArguments("`world` must be agent or page")
                }
                try await authorizeScriptEvaluation(tabID: tabID, tabURL: tabURL, context: context)
                output = try await bridge.evaluateScript(tabID: tabID, expression: expression, inPageWorld: world == "page")
                payload["world"] = world
                invalidatePendingGrantsOnMutation()
            }
            scopeTaintGate.markReadUntrusted()
            let safeOutput = SecretRedactor.redact(output)
            if Self.isCredentialedContent(urlString: tabURL, title: "", body: "\(presetName ?? "") \(safeOutput)") {
                scopeTaintGate.markReadCredentialed()
            }
            payload["result"] = safeOutput
            return encodeJSON(payload)

        case "browser_console":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            let rawLevel = ((args["level"] as? String) ?? "all").lowercased()
            let level = rawLevel == "all" ? nil : AgentConsoleLevel(rawValue: rawLevel == "warning" ? "warn" : rawLevel)
            guard rawLevel == "all" || level != nil else {
                throw AgentDispatchError.invalidArguments("`level` must be all, log, info, warn, error, or debug")
            }
            let limit = Self.listLimit(args["limit"])
            let entries = try await bridge.consoleEntries(tabID: tabID, level: level, limit: limit, clear: (args["clear"] as? Bool) ?? false)
                .filter { level == nil || $0.level == level }
                .suffix(limit)
            scopeTaintGate.markReadUntrusted()
            return encodeJSON(["tabID": tabID.uuidString, "count": entries.count, "entries": OhmJSON.object(Array(entries))])

        case "browser_network":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            let statusMin = Self.intArg(args["statusMin"])
            let urlContains = (args["urlContains"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let limit = Self.listLimit(args["limit"])
            let entries = try await bridge.networkEntries(
                tabID: tabID, statusMin: statusMin, urlContains: urlContains, limit: limit, clear: (args["clear"] as? Bool) ?? false
            )
            .filter { entry in
                let statusOK = statusMin.map { min in entry.errorText != nil || (entry.status ?? 0) >= min } ?? true
                return statusOK && (urlContains.map { entry.url.localizedCaseInsensitiveContains($0) } ?? true)
            }
            .suffix(limit)
            scopeTaintGate.markReadUntrusted()
            return encodeJSON(["tabID": tabID.uuidString, "count": entries.count, "entries": OhmJSON.object(Array(entries))])

        case "browser_network_tap":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            let urlContains = (args["urlContains"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let sinceMs = (args["sinceMs"] as? NSNumber)?.doubleValue
            let entries = try await bridge.networkTap(tabID: tabID, sinceMs: sinceMs, urlContains: urlContains)
                .filter { entry in
                    (sinceMs.map { entry.timestampMs > $0 } ?? true)
                        && (urlContains.map { entry.url.contains($0) } ?? true)
                }
                .suffix(Self.listLimit(args["limit"]))
            scopeTaintGate.markReadUntrusted()
            let tabURL = await resolveTabURLString(tabID: tabID, bridge: bridge)
            if Self.isCredentialedContent(urlString: tabURL, title: "", body: entries.map(\.url).joined(separator: " ")) {
                scopeTaintGate.markReadCredentialed()
            }
            return encodeJSON(["tabID": tabID.uuidString, "count": entries.count, "entries": OhmJSON.object(Array(entries))])

        case "browser_split":
            guard !context.isPrivateSpace else { throw AgentDispatchError.privateSpaceReadBlocked }
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            guard let action = (args["action"] as? String).flatMap({ AgentSplitAction(rawValue: $0.lowercased()) }) else {
                throw AgentDispatchError.invalidArguments("`action` must be open, close, swap, equalize, or set_ratio")
            }
            let side = try (args["side"] as? String).map { raw -> AgentSplitSide in
                guard let side = AgentSplitSide(rawValue: raw.lowercased()) else {
                    throw AgentDispatchError.invalidArguments("`side` must be leading or trailing")
                }
                return side
            }
            let tabID = Self.rawTabID(args) == nil ? nil : try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            var url: URL?
            if let rawURL = args["url"] as? String {
                guard let parsed = URL(string: rawURL), ["http", "https", "file"].contains(parsed.scheme?.lowercased() ?? "") else {
                    throw AgentDispatchError.invalidArguments("Invalid 'url'")
                }
                try await authorizeOpening(parsed, toolName: name, context: context)
                url = parsed
            }
            var ratio: Double?
            if action == .setRatio {
                guard let raw = Self.doubleArg(args["ratio"]), raw.isFinite else {
                    throw AgentDispatchError.invalidArguments("set_ratio needs a numeric `ratio` between 0.2 and 0.8")
                }
                ratio = min(max(raw, 0.2), 0.8)
            }
            if action == .open && tabID == nil && url == nil {
                throw AgentDispatchError.invalidArguments("open needs `tabID` or `url`")
            }
            let state = try await bridge.manageSplit(AgentSplitRequest(action: action, tabID: tabID, url: url, side: side, ratio: ratio))
            if let opened = state.openedTabID {
                attachedTabIDs.insert(opened)
                if let url, let origin = Self.canonicalOrigin(for: url) { inScopeOrigins.insert(origin) }
            }
            invalidatePendingGrantsOnMutation()
            return try encodeCodable(state)

        case "browser_space":
            guard !context.isPrivateSpace else { throw AgentDispatchError.privateSpaceReadBlocked }
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            guard let action = (args["action"] as? String).flatMap({ AgentSpaceAction(rawValue: $0.lowercased()) }) else {
                throw AgentDispatchError.invalidArguments("`action` must be list, switch, create, or move_tab")
            }
            let spaces = await bridge.listSpaces()
            if action == .list { return try encodeCodable(spaces) }
            var spaceID: UUID?
            if action == .switch || action == .moveTab {
                let name = ((args["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if let raw = (args["spaceID"] ?? args["spaceId"]) as? String {
                    guard let parsed = UUID(uuidString: raw) else {
                        throw AgentDispatchError.invalidArguments("Invalid 'spaceID'")
                    }
                    // `listSpaces()` only returns regular Spaces, so a Private Space id never gets through.
                    guard spaces.contains(where: { $0.id == parsed }) else { throw AgentDispatchError.privateSpaceReadBlocked }
                    spaceID = parsed
                } else if !name.isEmpty {
                    let named = spaces.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
                    guard let named else {
                        throw AgentDispatchError.invalidArguments("No Space is named “\(name)”; see browser_space list")
                    }
                    spaceID = named.id
                } else {
                    throw AgentDispatchError.invalidArguments(
                        "\(action.rawValue) needs `spaceID` or `name` from browser_space list")
                }
            }
            var spaceName: String?
            if action == .create {
                let trimmed = ((args["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { throw AgentDispatchError.invalidArguments("create needs a `name`") }
                spaceName = String(trimmed.prefix(64))
            }
            let tabID = action == .moveTab ? try await resolveAndAuthorizeTabID(from: args, bridge: bridge) : nil
            let result = try await bridge.manageSpace(AgentSpaceRequest(
                action: action, spaceID: spaceID, name: spaceName, tabID: tabID, select: (args["select"] as? Bool) ?? false
            ))
            invalidatePendingGrantsOnMutation()
            return try encodeCodable(result)

        case "browser_pick":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            let prompt = (args["prompt"] as? String).map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200)) }
            let timeout = min(max(Self.intArg(args["timeoutSeconds"]) ?? 60, 5), 300)
            let picked = try await bridge.pickElement(tabID: tabID, prompt: prompt?.isEmpty == true ? nil : prompt, timeoutSeconds: timeout)
            scopeTaintGate.markReadUntrusted()
            guard let picked else {
                return encodeJSON(["picked": false, "tabID": tabID.uuidString, "reason": "The user cancelled or didn't pick within \(timeout)s."])
            }
            var payload = (OhmJSON.object(picked) as? [String: Any]) ?? [:]
            payload["picked"] = true
            payload["tabID"] = tabID.uuidString
            return encodeJSON(payload)

        case "thread_list":
            guard !context.isPrivateSpace, let bridge else { return "[]" }
            let threads = await bridge.listThreads(
                access: context.effectiveMemoryAccess, includeArchived: (args["includeArchived"] as? Bool) ?? false,
                limit: min(max(Self.intArg(args["limit"]) ?? 20, 1), 50))
            return try encodeCodable(threads)

        case "thread_read":
            guard !context.isPrivateSpace else { throw AgentDispatchError.privateSpaceReadBlocked }
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let read = try await bridge.readThread(
                id: try Self.uuidArg(args["threadID"], named: "threadID"),
                lastTurns: min(max(Self.intArg(args["lastTurns"]) ?? 5, 1), 20),
                maxChars: min(max(Self.intArg(args["maxChars"]) ?? 4_000, 500), 20_000),
                access: context.effectiveMemoryAccess)
            // Another thread's replies carry what it read on the web.
            scopeTaintGate.markReadUntrusted()
            return try encodeCodable(read)

        case "thread_message":
            guard !context.isPrivateSpace else { throw AgentDispatchError.privateSpaceReadBlocked }
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let threadID = try Self.uuidArg(args["threadID"], named: "threadID")
            let text = ((args["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.count <= 8_000 else {
                throw AgentDispatchError.invalidArguments("`text` must hold 1 to 8000 characters")
            }
            // The message starts another agent's turn, so the trust dial asks first unless it is hands-free.
            if context.trustDialMode != .handsFree {
                try await requireHighImpactGrant(
                    AgentApprovalRequest(
                        toolName: name, domain: "", actionSummary: "Send a message to another Ask thread",
                        reversibility: .ohmCanUndo),
                    tabID: nil, ref: nil, context: context)
            }
            let sent = try await bridge.messageThread(
                id: threadID, text: text, steer: (args["steer"] as? Bool) ?? false,
                access: context.effectiveMemoryAccess)
            return try encodeCodable(sent)

        case "routine_list":
            let routines = try await routineBridge(context).listRoutines(access: context.effectiveMemoryAccess)
            return try encodeCodable(routines)

        case "routine_create":
            let bridge = try routineBridge(context)
            let prompt = ((args["prompt"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let schedule = ((args["schedule"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !prompt.isEmpty, prompt.count <= 8_000, !schedule.isEmpty, schedule.count <= 200 else {
                throw AgentDispatchError.invalidArguments(
                    "routine_create needs a `prompt` (up to 8000 characters) and a `schedule`")
            }
            let givenTitle = ((args["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let firstLine = prompt.split(whereSeparator: \.isNewline).first.map(String.init) ?? prompt
            let title = String((givenTitle.isEmpty ? firstLine : givenTitle).prefix(120))
            if context.trustDialMode != .handsFree {
                try await requireHighImpactGrant(
                    AgentApprovalRequest(
                        toolName: name, domain: "", actionSummary: "Create the routine “\(title)” (\(schedule))",
                        reversibility: .ohmCanUndo),
                    tabID: nil, ref: nil, context: context)
            }
            let routine = try await bridge.createRoutine(
                title: title, prompt: prompt, schedule: schedule, access: context.effectiveMemoryAccess)
            return try encodeCodable(routine)

        case "routine_pause", "routine_resume", "routine_delete", "routine_run_now":
            let bridge = try routineBridge(context)
            guard let action = AgentRoutineAction(rawValue: String(name.dropFirst("routine_".count))) else {
                throw AgentDispatchError.unknownTool(name)
            }
            let routineID = try Self.uuidArg(args["routineID"], named: "routineID")
            if action == .delete && context.trustDialMode != .handsFree {
                try await requireHighImpactGrant(
                    AgentApprovalRequest(
                        toolName: name, domain: "", actionSummary: "Delete a routine", reversibility: .irreversible),
                    tabID: nil, ref: nil, context: context)
            }
            let result = try await bridge.updateRoutine(
                id: routineID, action: action, access: context.effectiveMemoryAccess)
            return try encodeCodable(result)

        case "history_search":
            guard !context.isPrivateSpace else { return "[]" }
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let query = ((args["query"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let domain = (args["domain"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let limit = min(max(Self.intArg(args["limit"]) ?? 25, 1), 200)
            let entries = try await bridge.searchHistory(query: query, domain: domain, limit: limit)
            scopeTaintGate.markReadUntrusted()
            return try encodeCodable(Array(entries.prefix(limit)))

        case "browser_download":
            guard !context.isPrivateSpace else { throw AgentDispatchError.privateSpaceReadBlocked }
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            guard let rawURL = args["url"] as? String,
                  let base = URL(string: await resolveTabURLString(tabID: tabID, bridge: bridge)) ?? URL(string: rawURL),
                  let url = URL(string: rawURL, relativeTo: base)?.absoluteURL,
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
                throw AgentDispatchError.invalidArguments("Invalid or missing http(s) 'url'")
            }
            // A credentialed fetch can carry what the agent read; the same egress rule as navigation applies.
            let targetOrigin = Self.canonicalOrigin(for: url) ?? url.absoluteString.lowercased()
            if !inScopeOrigins.isEmpty, !inScopeOrigins.contains(targetOrigin),
               scopeTaintGate.readUntrusted, scopeTaintGate.readCredentialed {
                scopeTaintGate.requestOutOfScopeEgress(approved: false)
                if !scopeTaintGate.egressAllowed { throw AgentDispatchError.outOfScopeEgressBlocked(origin: targetOrigin) }
            }
            let fetched = try await bridge.fetchWithCookies(tabID: tabID, url: url, maxBytes: Self.maxDownloadBytes)
            scopeTaintGate.markReadUntrusted()
            scopeTaintGate.markReadCredentialed()
            let fallbackName = fetched.suggestedFileName
                ?? URL(string: fetched.finalURL)?.lastPathComponent.removingPercentEncoding
                ?? "download"
            let name = ((args["filename"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackName)
                .replacingOccurrences(of: "/", with: "_")
            let jail = ArtifactJail(rootDirectory: artifactsDirectory)
            let destURL = try jail.resolveURL(for: "downloads/" + (name.isEmpty || name == "/" ? "download" : name), createRootIfNeeded: true)
            try FileManager.default.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fetched.data.write(to: destURL, options: .atomic)
            var result: [String: Any] = [
                "status": fetched.status, "byteCount": fetched.data.count, "url": fetched.finalURL,
                "path": destURL.path, "relativePath": jail.relativePath(for: destURL)
            ]
            if let mime = fetched.mimeType { result["mimeType"] = mime }
            let isText = fetched.mimeType.map { $0.hasPrefix("text/") || $0.contains("json") || $0.contains("xml") } ?? false
            if isText, fetched.data.count <= 200_000 { result["text"] = String(decoding: fetched.data, as: UTF8.self) }
            return encodeJSON(result)

        case "browser_repl":
            guard let replEvaluator else { throw AgentDispatchError.replUnavailable }
            guard let code = args["code"] as? String else {
                throw AgentDispatchError.invalidArguments("Missing 'code'")
            }
            return try await replEvaluator(code, context)

        case "memory_recall":
            let access = context.effectiveMemoryAccess
            guard !access.isPrivateSpace else { return "[]" }
            let query = ((args["query"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { throw AgentDispatchError.invalidArguments("Missing 'query'") }
            let limit = min(max(Self.intArg(args["limit"]) ?? 10, 1), 25)
            let requested = Set(((args["sources"] as? [String]) ?? []).compactMap(RecallHit.Source.init(rawValue:)))
            let sources = requested.isEmpty ? Set(RecallHit.Source.allCases) : requested
            var lists: [[RecallHit]] = []
            if sources.contains(.memoryBlock), let memoryVault {
                lists.append((try? await memoryVault.recall(query: query, context: access, limit: limit)) ?? [])
            }
            let browserSources = sources.subtracting([.memoryBlock])
            if !browserSources.isEmpty, let bridge {
                lists += await bridge.recall(query: query, sources: browserSources, access: access, limit: limit)
                scopeTaintGate.markReadUntrusted()
            }
            return try encodeCodable(RecallHit.fuse(lists, limit: limit))

        case "memory_search":
            let access = context.effectiveMemoryAccess
            guard !access.isPrivateSpace, let memoryVault else { return "[]" }
            guard let query = args["query"] as? String else {
                throw AgentDispatchError.invalidArguments("Missing 'query'")
            }
            let limit = max(1, (args["limit"] as? Int) ?? 10)
            // v1 cards, then approved v2 notes this turn's Space can see, in the same wire shape.
            var hits = try await memoryVault.search(query: query, limit: limit, isPrivateSpace: false)
            let notes = (try? await memoryVault.recall(query: query, context: access, limit: limit)) ?? []
            hits += notes.map {
                MemorySearchHit(
                    relativePath: $0.pathOrURL, section: $0.title, blockID: String($0.id.dropFirst("memory:".count)),
                    snippet: $0.snippet, rank: -$0.score)
            }
            return try encodeCodable(Array(hits.prefix(limit)))

        case "memory_read":
            let access = context.effectiveMemoryAccess
            guard !access.isPrivateSpace else {
                throw AgentDispatchError.privateSpaceMemoryBlocked
            }
            guard let memoryVault else {
                throw AgentDispatchError.invalidArguments("Memory vault unavailable")
            }
            if let id = args["id"] as? String, !id.isEmpty {
                return try await readApprovedNote(id: id, path: nil, vault: memoryVault, access: access)
            }
            guard let rawPath = args["path"] as? String, !rawPath.isEmpty else {
                throw AgentDispatchError.invalidArguments("Missing 'path'")
            }
            // A v2 note path is no grant: it must belong to this turn's Space or shared memory, and be approved.
            let path = try MemoryVault.canonicalizeRelativePath(rawPath)
            if let notePath = MemoryNotePath(relativePath: path) {
                return try await readApprovedNote(
                    id: notePath.fileStem, path: notePath.relativePath, vault: memoryVault, access: access)
            }
            let content = try await memoryVault.readFile(relativePath: path, isPrivateSpace: false)
            return encodeJSON(["path": path, "content": content ?? ""])

        case "memory_remember":
            let access = context.effectiveMemoryAccess
            guard !access.isPrivateSpace else {
                throw AgentDispatchError.privateSpaceMemoryBlocked
            }
            guard let memoryVault else {
                throw AgentDispatchError.invalidArguments("Memory vault unavailable")
            }
            guard let text = args["text"] as? String, !text.isEmpty else {
                throw AgentDispatchError.invalidArguments("Missing 'text'")
            }
            let host = MemoryAccessContext.normalizedHost(args["host"] as? String)
            let kind =
                (args["kind"] as? String).flatMap(MemoryBlockMetadata.Kind.init(rawValue:))
                .flatMap { $0 == .episode ? nil : $0 } ?? (host == nil ? .note : .playbook)
            let scope: MemoryBlockMetadata.Scope =
                host.map { .site(origin: nil, host: $0) } ?? access.spaceID.map { .space(id: $0) } ?? .global
            let sourceRef =
                (args["sourceURL"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? access.turnID.map { "turn/\($0.uuidString.lowercased())" }
            // Only a person's own action publishes; anything an agent saw (pages, tools, its own reasoning) is a
            // proposal that is never delivered until the person approves its exact digest.
            let record =
                context.isHumanDirectAction
                ? try await memoryVault.rememberNote(
                    text, kind: kind, scope: scope, context: access, sourceRef: sourceRef)
                : try await memoryVault.proposeNote(
                    text, kind: kind, scope: scope, context: access, sourceRef: sourceRef)
            guard let record else { throw AgentDispatchError.privateSpaceMemoryBlocked }
            return encodeJSON([
                "id": record.metadata.id, "path": record.relativePath, "approved": record.isApproved,
                "pendingReview": !record.isApproved, "approvalDigest": record.approvalDigest,
            ])

        case "memory_forget":
            let access = context.effectiveMemoryAccess
            guard !access.isPrivateSpace else {
                throw AgentDispatchError.privateSpaceMemoryBlocked
            }
            guard let memoryVault else {
                throw AgentDispatchError.invalidArguments("Memory vault unavailable")
            }
            guard let id = args["id"] as? String, !id.isEmpty else {
                throw AgentDispatchError.invalidArguments("Missing 'id'")
            }
            guard let note = try await memoryVault.readNote(blockID: id, context: access) else {
                throw AgentDispatchError.invalidArguments("No memory note \(id) in this Space")
            }
            if !context.isHumanDirectAction {
                try await requireApproval(
                    AgentApprovalRequest(
                        toolName: "memory_forget", domain: "",
                        actionSummary: "Forget “\(note.title)” from memory", reversibility: .ohmCanUndo),
                    context: context)
            }
            let transaction = try await memoryVault.forget(blockID: id, context: access)
            return encodeJSON(["ok": true, "id": id, "undoTransactionID": transaction?.rawValue ?? ""])

        case "memory_proposals":
            guard !context.isPrivateSpace else {
                return "[]"
            }
            guard let memoryVault else { return "[]" }
            let taskID = args["taskID"] as? String
            let includeExpired = (args["includeExpired"] as? Bool) ?? false
            let proposals = try await memoryVault.listQuarantineProposals(
                taskID: taskID,
                includeExpired: includeExpired,
                isPrivateSpace: false
            )
            return try encodeCodable(proposals)

        case "memory_propose":
            guard !context.isPrivateSpace else {
                throw AgentDispatchError.privateSpaceMemoryBlocked
            }
            guard let memoryVault else {
                throw AgentDispatchError.invalidArguments("Memory vault unavailable")
            }
            guard let text = args["text"] as? String, !text.isEmpty else {
                throw AgentDispatchError.invalidArguments("Missing 'text'")
            }
            guard let rawURL = args["sourceURL"] as? String, let sourceURL = URL(string: rawURL) else {
                throw AgentDispatchError.invalidArguments("Invalid or missing 'sourceURL'")
            }
            let taskID = (args["taskID"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "agent-task"
            let host = args["host"] as? String
            let proposal = try await memoryVault.proposeFromWeb(
                text: text,
                sourceURL: sourceURL,
                taskID: taskID,
                host: host,
                category: .site,
                isPrivateSpace: false
            )
            return try encodeCodable(proposal)

        case "skills_list":
            return try encodeCodable(SkillsCatalog.list())

        case "skills_show":
            guard let skillName = args["name"] as? String else {
                throw AgentDispatchError.invalidArguments("Missing 'name'")
            }
            guard let skill = SkillsCatalog.show(name: skillName) else {
                throw AgentDispatchError.invalidArguments("Unknown skill: \(skillName)")
            }
            return try encodeCodable(skill)

        case "workspace_create":
            guard let folderName = args["name"] as? String else {
                throw AgentDispatchError.invalidArguments("Missing 'name'")
            }
            return try encodeCodable(await workspaceService.create(name: folderName, context: context))

        case "workspace_locate":
            let located = try await workspaceService.locate(
                query: args["query"] as? String, explicitPath: args["explicitPath"] as? String,
                gitRemote: args["gitRemote"] as? String, branch: args["branch"] as? String,
                filename: args["filename"] as? String,
                chooseFolderIfMissing: args["chooseFolderIfMissing"] as? Bool ?? false, context: context)
            return try encodeCodable(located)

        case "workspace_list":
            let listing = try await workspaceService.list(
                path: args["path"] as? String, candidatePath: args["candidatePath"] as? String,
                maxEntries: Self.intArg(args["maxEntries"]))
            return try encodeCodable(listing)

        case "workspace_read":
            guard let path = args["path"] as? String else { throw AgentDispatchError.invalidArguments("Missing 'path'") }
            let file = try await workspaceService.read(
                path: path, candidatePath: args["candidatePath"] as? String,
                startLine: Self.intArg(args["startLine"]), endLine: Self.intArg(args["endLine"]))
            scopeTaintGate.markReadCredentialed()
            return try encodeCodable(file)

        case "workspace_write":
            guard let path = args["path"] as? String else { throw AgentDispatchError.invalidArguments("Missing 'path'") }
            let written = try await workspaceService.write(
                path: path, content: args["content"] as? String, oldText: args["oldText"] as? String,
                newText: args["newText"] as? String, candidatePath: args["candidatePath"] as? String,
                expectedSha256: args["expectedSha256"] as? String, context: context)
            return try encodeCodable(written)

        case "workspace_run":
            guard let command = args["command"] as? String else {
                throw AgentDispatchError.invalidArguments("Missing 'command'")
            }
            let ran = try await workspaceService.run(
                command: command, candidatePath: args["candidatePath"] as? String,
                timeoutSeconds: Self.doubleArg(args["timeoutSeconds"]), context: context)
            return try encodeCodable(ran)

        case "computer":
            return try await runComputerAction(args: args, context: context)

        case "vault_list":
            guard !context.isPrivateSpace else { throw OhmVaultError.privateSpaceBlocked }
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let origin = (args["origin"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let items = try await bridge.vaultList(origin: (origin?.isEmpty == false) ? origin : nil)
            return try encodeCodable(items)

        case "vault_fill":
            guard !context.isPrivateSpace else { throw OhmVaultError.privateSpaceBlocked }
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            guard let rawCred = (args["credentialID"] as? String) ?? (args["credential"] as? String),
                  let credentialID = UUID(uuidString: rawCred)
            else {
                throw AgentDispatchError.invalidArguments("vault_fill requires a valid `credentialID` UUID")
            }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            let result = try await bridge.vaultFill(tabID: tabID, credentialID: credentialID)
            scopeTaintGate.markReadCredentialed()
            invalidatePendingGrantsOnMutation()
            return try encodeCodable(result)

        case "vault_totp":
            guard !context.isPrivateSpace else { throw OhmVaultError.privateSpaceBlocked }
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            guard let rawCred = (args["credentialID"] as? String) ?? (args["credential"] as? String),
                  let credentialID = UUID(uuidString: rawCred)
            else {
                throw AgentDispatchError.invalidArguments("vault_totp requires a valid `credentialID` UUID")
            }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            let result = try await bridge.vaultTOTP(tabID: tabID, credentialID: credentialID)
            scopeTaintGate.markReadCredentialed()
            invalidatePendingGrantsOnMutation()
            return try encodeCodable(result)

        case "vault_passkey":
            guard !context.isPrivateSpace else { throw OhmVaultError.privateSpaceBlocked }
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            guard let rawCred = (args["credentialID"] as? String) ?? (args["credential"] as? String),
                  let credentialID = UUID(uuidString: rawCred)
            else {
                throw AgentDispatchError.invalidArguments("vault_passkey requires a valid `credentialID` UUID")
            }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            let result = try await bridge.vaultPasskey(tabID: tabID, credentialID: credentialID)
            scopeTaintGate.markReadCredentialed()
            invalidatePendingGrantsOnMutation()
            return try encodeCodable(result)

        default:
            throw AgentDispatchError.unknownTool(name)
        }
    }

    // MARK: - Computer Use

    /// Reads run once computer use is on; anything that changes another app joins the driving session, so Stop and a
    /// human takeover end it, and asks unless the dial is hands-free.
    private func runComputerAction(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
        guard !drivingSession.killRevoked else { throw AgentDispatchError.sessionStopped }
        guard let action = (args["action"] as? String).flatMap({ BrowserComputerAction(rawValue: $0.lowercased()) }) else {
            let known = BrowserComputerAction.allCases.map(\.rawValue).joined(separator: ", ")
            throw AgentDispatchError.invalidArguments("computer `action` must be one of \(known)")
        }
        let arguments = try action.validatedArguments(
            JSONDecoder().decode([String: JSONValue].self, from: Data(encodeJSON(args).utf8)))
        let protection = BrowserComputerAppProtection(
            bundleID: arguments["bundleId"]?.stringValue, appName: arguments["app"]?.stringValue)
        guard protection != .refused else {
            throw AgentDispatchError.computerUseBlocked(
                "Computer use never reaches Ohm itself, password managers or system security prompts.")
        }
        if !action.isReadOnly {
            try await enforceDrivingSession(for: Self.computerControlGate, context: context)
            if context.trustDialMode != .handsFree || protection == .alwaysAsk {
                // No `domain`: the agent chose the app's name, and a trusted site's name there would skip the question.
                try await requireHighImpactGrant(
                    AgentApprovalRequest(
                        toolName: "computer", domain: "", actionSummary: action.approvalSummary(arguments),
                        reversibility: protection == .alwaysAsk ? .irreversible : .siteCanUndo),
                    tabID: nil, ref: nil, context: context)
            }
        }
        let payload = try await bridge.computerAction(action: action.rawValue, arguments: arguments)
        if action != .apps { scopeTaintGate.markReadUntrusted() }
        if action == .tree || action == .screenshot { scopeTaintGate.markReadCredentialed() }
        if !action.isReadOnly { invalidatePendingGrantsOnMutation() }
        return action == .screenshot ? try saveComputerScreenshot(payload) : payload
    }

    /// Moves a screenshot's image out of the reply into a private file under the artifacts folder.
    private func saveComputerScreenshot(_ payload: String) throws -> String {
        guard var result = OhmJSON.parseObject(payload),
              let key = ["base64PNG", "base64JPEG"].first(where: { result[$0] is String }),
              let data = (result.removeValue(forKey: key) as? String).flatMap({ Data(base64Encoded: $0) }) else {
            return payload
        }
        let isPNG = key == "base64PNG"
        let jail = ArtifactJail(rootDirectory: artifactsDirectory)
        let url = try jail.resolveURL(
            for: "computer/\(UUID().uuidString).\(isPNG ? "png" : "jpg")", createRootIfNeeded: true)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        result["path"] = url.path
        result["byteCount"] = data.count
        result["mimeType"] = isPNG ? "image/png" : "image/jpeg"
        return encodeJSON(result)
    }

    // MARK: - Script-Owned Tabs

    /// Waits for a tab a script just opened to finish loading, or for `timeoutMs`.
    func waitForTabReady(_ id: UUID, timeoutMs: Int = 10_000) async {
        await bridge?.waitForNavigationSettle(tabID: id, timeoutMs: timeoutMs)
    }

    /// Closes the tabs a script opened for itself, whether or not the agent may still act, so a failed, timed-out or
    /// stopped script leaves none behind. While a person is driving, they stay open: the person may be using one.
    func closeOwnedTabs(_ ids: Set<UUID>) async {
        guard let bridge, !ids.isEmpty, !drivingSession.humanDriving else { return }
        for id in ids {
            _ = await bridge.closeTab(id: id)
            forgetClosedTab(id)
        }
    }

    private func forgetClosedTab(_ tabID: UUID) {
        attachedTabIDs.remove(tabID)
        if attachedTabID == tabID {
            attachedTabID = attachedTabIDs.first
        }
        latestRefsByTabID.removeValue(forKey: tabID)
        latestGenerationByTabID.removeValue(forKey: tabID)
        latestWebMCPToolsByTabID.removeValue(forKey: tabID)
        invalidatePendingGrantsOnMutation()
    }

    /// The bridge routine tools reach: only from a turn in one of the person's Spaces, never a Private Space or an
    /// external client without one.
    private func routineBridge(_ context: AgentPolicyContext) throws -> any OhmBrowserBridge {
        guard !context.isPrivateSpace else { throw AgentDispatchError.privateSpaceReadBlocked }
        guard context.effectiveMemoryAccess.spaceID != nil else {
            throw AgentDispatchError.invalidArguments("Routines are reachable only from an Ask thread in a Space")
        }
        guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
        return bridge
    }

    /// The tool a `browser_control` action stands for, or nil for one the bridge performs itself.
    private func controlTool(
        for action: String, subaction: String?, args: [String: Any], bridge: any OhmBrowserBridge,
        context: AgentPolicyContext
    ) async throws -> String? {
        switch action {
        case "split_view": return "browser_split"
        case "space": return "browser_space"
        case "routine":
            switch subaction ?? "list" {
            case "run": return "routine_run_now"
            case "toggle":
                let routineID = try Self.uuidArg(args["routineID"], named: "routineID")
                let routines = try await bridge.listRoutines(access: context.effectiveMemoryAccess)
                guard let routine = routines.first(where: { $0.id == routineID }) else {
                    throw AgentDispatchError.invalidArguments("No routine has id \(routineID.uuidString)")
                }
                return routine.isPaused ? "routine_resume" : "routine_pause"
            case let other:
                let tool = "routine_" + other
                guard AgentToolCatalog.allTools.contains(where: { $0.name == tool }) else {
                    throw AgentDispatchError.invalidArguments(
                        "routine `subaction` must be list, create, pause, resume, toggle, delete, or run_now")
                }
                return tool
            }
        default: return nil
        }
    }

    // MARK: - MCP Resources

    /// Reads an `ohm://` resource under the same Private Space and tab-scope rules as the matching tools, without
    /// counting toward the loop breaker (clients re-read resources freely).
    public func readResource(uri: String, context: AgentPolicyContext = AgentPolicyContext()) async throws -> AgentResourceContent {
        let json = "application/json"
        if uri == "ohm://tabs" || uri == "ohm://spaces" {
            guard !context.isPrivateSpace, let bridge else { return AgentResourceContent(uri: uri, mimeType: json, text: "[]") }
            let text = uri == "ohm://tabs"
                ? try encodeCodable(await bridge.listTabs(includePrivate: false).filter { !$0.isPrivate })
                : try encodeCodable(await bridge.listSpaces())
            return AgentResourceContent(uri: uri, mimeType: json, text: text)
        }
        if let skillName = uri.hasPrefix("ohm://skills/") ? String(uri.dropFirst("ohm://skills/".count)) : nil {
            guard let skill = SkillsCatalog.show(name: skillName.removingPercentEncoding ?? skillName) else {
                throw AgentDispatchError.invalidArguments("Unknown skill: \(skillName)")
            }
            return AgentResourceContent(uri: uri, mimeType: "text/markdown", text: skill.markdown)
        }
        if let tabID = Self.tabID(inResourceURI: uri) {
            guard !context.isPrivateSpace else { throw AgentDispatchError.privateSpaceReadBlocked }
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let authorized = try await resolveAndAuthorizeTabID(from: ["tabID": tabID.uuidString], bridge: bridge)
            let page = try await bridge.readPage(tabID: authorized)
            scopeTaintGate.markReadUntrusted()
            if Self.isCredentialedContent(urlString: page.url, title: page.title, body: page.paragraphs.joined(separator: " ")) {
                scopeTaintGate.markReadCredentialed()
            }
            let text = (["# \(page.title)", page.url] + page.paragraphs).joined(separator: "\n\n")
            return AgentResourceContent(uri: uri, mimeType: "text/markdown", text: text)
        }
        throw AgentDispatchError.invalidArguments("Unknown resource: \(uri). Try ohm://tabs, ohm://spaces, ohm://tab/{id}/text, or ohm://skills/{name}.")
    }

    /// The tab id in `ohm://tab/{id}/text`.
    public static func tabID(inResourceURI uri: String) -> UUID? {
        let parts = uri.split(separator: "/", omittingEmptySubsequences: false)
        // ["ohm:", "", "tab", "{id}", "text"]
        guard parts.count == 5, parts[0] == "ohm:", parts[2] == "tab", parts[4] == "text" else { return nil }
        return UUID(uuidString: String(parts[3]))
    }

    private func configureScopeTaintGate(context: AgentPolicyContext) async {
        let nonPrivateTabs = bridge != nil ? await bridge!.listTabs(includePrivate: false).filter { !$0.isPrivate } : []
        let scopedTabs: [AgentTabSummary]
        if context.isPrivateSpace {
            scopedTabs = []
        } else if !attachedTabIDs.isEmpty {
            scopedTabs = nonPrivateTabs.filter { attachedTabIDs.contains($0.id) }
        } else if let attachedTabID, let tab = nonPrivateTabs.first(where: { $0.id == attachedTabID }) {
            scopedTabs = [tab]
        } else if let bridge,
                  let activeID = await bridge.activeTabID(),
                  let activeTab = nonPrivateTabs.first(where: { $0.id == activeID }) {
            scopedTabs = [activeTab]
        } else if let firstActive = nonPrivateTabs.first(where: \.isActive) {
            scopedTabs = [firstActive]
        } else {
            scopedTabs = []
        }
        let attachedCount = context.isPrivateSpace ? 0 : scopedTabs.count
        scopeTaintGate.configure(
            attachedTabs: attachedCount,
            isPrivate: context.isPrivateSpace,
            keepOnThisMac: context.keepOnThisMac
        )
        if inScopeOrigins.isEmpty && !context.isPrivateSpace {
            for tab in scopedTabs {
                if let url = URL(string: tab.urlString),
                   let origin = Self.canonicalOrigin(for: url) {
                    inScopeOrigins.insert(origin)
                }
            }
        }
    }

    private func enforcePrivateSpaceReadGate(for toolName: String, context: AgentPolicyContext) throws {
        let pageReadTools: Set<String> = [
            "browser_search", "browser_fetch", "browser_snapshot", "browser_read", "browser_evaluate", "browser_screenshot",
            "browser_pdf", "browser_wait", "browser_webmcp_list", "browser_ocr", "browser_challenge",
            "browser_console", "browser_network", "browser_network_tap", "browser_pick"
        ]
        if context.isPrivateSpace && pageReadTools.contains(toolName) && scopeTaintGate.readGrants == 0 {
            throw AgentDispatchError.privateSpaceReadBlocked
        }
        // Private Space never touches local project folders, read grant or not.
        if context.isPrivateSpace && AgentToolCatalog.workspaceToolNames.contains(toolName) {
            throw AgentDispatchError.privateSpaceReadBlocked
        }
    }

    private func enforceComputerUseGate(for toolName: String, context: AgentPolicyContext) throws {
        guard toolName == "computer" else { return }
        guard !context.isPrivateSpace else { throw AgentDispatchError.privateSpaceReadBlocked }
        guard context.computerUseEnabled else {
            throw AgentDispatchError.computerUseBlocked(
                "Computer use is off. Ask the user to turn it on in Ohm Settings.")
        }
    }

    private func enforceDrivingSession(for toolName: String, context: AgentPolicyContext) async throws {
        let mutatingTools: Set<String> = [
            "browser_act", "browser_batch", "browser_open", "browser_close", "browser_focus", "browser_switch_engine",
            "browser_navigate", "browser_viewport", "browser_bring_to_front", "browser_webmcp_call",
            "browser_click_point", "browser_drag_point", "browser_split", "browser_space", Self.scriptEvaluationGate,
            Self.computerControlGate
        ]
        guard mutatingTools.contains(toolName) else { return }

        if drivingSession.killRevoked {
            throw AgentDispatchError.sessionStopped
        }
        if drivingSession.humanDriving {
            throw AgentDispatchError.humanDriving
        }
        if !drivingSession.sessionActive {
            guard context.autoStartDriving && drivingSession.stopGeneration == 0 else {
                throw AgentDispatchError.sessionStopped
            }
            // Neither opening a first tab nor using another app needs a tab to drive already.
            let needsNoTab = toolName == "browser_open" || toolName == Self.computerControlGate
            let tabCount: Int
            if let bridge {
                let tabs = await bridge.listTabs(includePrivate: false).filter { !$0.isPrivate }
                let scopedCount = attachedTabIDs.isEmpty ? min(1, tabs.count) : tabs.filter { attachedTabIDs.contains($0.id) }.count
                tabCount = needsNoTab ? max(1, scopedCount) : scopedCount
            } else {
                tabCount = needsNoTab ? 1 : (!attachedTabIDs.isEmpty ? attachedTabIDs.count : (attachedTabID == nil ? 0 : 1))
            }
            drivingSession.start(attachedTabs: tabCount)
            drivingSessionGeneration &+= 1
        }
        if !drivingSession.agentCanDispatch {
            if drivingSession.killRevoked { throw AgentDispatchError.sessionStopped }
            if drivingSession.humanDriving { throw AgentDispatchError.humanDriving }
            throw AgentDispatchError.sessionStopped
        }
    }

    private func requireHighImpactGrant(
        _ request: AgentApprovalRequest,
        tabID: UUID?,
        ref: String?,
        context: AgentPolicyContext
    ) async throws {
        if hasExplicitPendingGrant {
            hasExplicitPendingGrant = false
            guard dispatchGrantGate.attemptDispatch() else {
                if drivingSession.killRevoked { throw AgentDispatchError.sessionStopped }
                if drivingSession.humanDriving { throw AgentDispatchError.humanDriving }
                throw AgentDispatchError.dispatchGrantInvalidated
            }
            _ = dispatchGrantGate.attemptDispatch()
            return
        }

        let bindingValid = isBindingValid(tabID: tabID, ref: ref)
        dispatchGrantGate.issueGrant(bindingValid: bindingValid)

        do {
            try await requireApproval(request, context: context)
        } catch {
            dispatchGrantGate.expire()
            throw error
        }

        if drivingSession.killRevoked {
            dispatchGrantGate.revokeByStop()
            throw AgentDispatchError.sessionStopped
        }
        if drivingSession.humanDriving {
            dispatchGrantGate.revokeByStop()
            throw AgentDispatchError.humanDriving
        }
        guard dispatchGrantGate.attemptDispatch() else {
            throw AgentDispatchError.dispatchGrantInvalidated
        }
        _ = dispatchGrantGate.attemptDispatch()
    }

    private func isBindingValid(tabID: UUID?, ref: String?) -> Bool {
        guard let tabID, let ref, let refs = latestRefsByTabID[tabID], !refs.isEmpty else {
            return true
        }
        return refs.contains { Self.refMatches($0, target: ref) }
    }

    private func resolveAndAuthorizeTabID(from args: [String: Any], bridge: any OhmBrowserBridge) async throws -> UUID {
        let candidateID: UUID
        if let raw = Self.rawTabID(args) {
            guard let parsed = UUID(uuidString: raw) else {
                throw AgentDispatchError.invalidArguments("Invalid 'tabID'")
            }
            candidateID = parsed
        } else if let attachedTabID {
            candidateID = attachedTabID
        } else if attachedTabIDs.count == 1, let onlyID = attachedTabIDs.first {
            candidateID = onlyID
        } else if let active = await bridge.activeTabID() {
            candidateID = active
        } else {
            throw AgentDispatchError.noTabSelected
        }

        let nonPrivateTabs = await bridge.listTabs(includePrivate: false).filter { !$0.isPrivate }
        guard nonPrivateTabs.contains(where: { $0.id == candidateID }) else {
            throw AgentDispatchError.privateSpaceReadBlocked
        }
        if !attachedTabIDs.isEmpty && !attachedTabIDs.contains(candidateID) {
            throw AgentDispatchError.privateSpaceReadBlocked
        }
        return candidateID
    }

    private func resolveTabDomain(tabID: UUID, bridge: any OhmBrowserBridge) async -> String {
        let tabs = await bridge.listTabs(includePrivate: false).filter { !$0.isPrivate }
        guard let tab = tabs.first(where: { $0.id == tabID }),
              let host = URL(string: tab.urlString)?.host else {
            return ""
        }
        return host
    }

    private func resolveTabURLString(tabID: UUID, bridge: any OhmBrowserBridge) async -> String {
        let tabs = await bridge.listTabs(includePrivate: false).filter { !$0.isPrivate }
        return tabs.first(where: { $0.id == tabID })?.urlString ?? ""
    }

    private func enforceTrustDial(toolName: String, mode: TrustDialMode) throws {
        guard mode == .look else { return }
        let readOnlyTools: Set<String> = [
            "browser_tabs", "browser_search", "browser_fetch", "browser_snapshot", "browser_read", "browser_screenshot",
            "browser_pdf", "browser_wait", "browser_spaces", "browser_webmcp_list",
            "browser_repl", "memory_recall", "memory_search", "memory_read",
            "memory_proposals", "skills_list", "skills_show", "browser_ocr", "browser_challenge",
            "browser_console", "browser_network", "browser_network_tap", "browser_pick", "history_search",
            "workspace_locate", "workspace_list", "workspace_read", "thread_list", "thread_read", "routine_list"
        ]
        if !readOnlyTools.contains(toolName) {
            throw AgentDispatchError.deniedByTrustDial(mode: mode, tool: toolName)
        }
    }

    private static func refMatches(_ candidate: PageRef, target: String) -> Bool {
        if candidate.raw == target || "e\(candidate.elementIndex)" == target {
            return true
        }
        return candidate.frameID > 0 && "f\(candidate.frameID)e\(candidate.elementIndex)" == target
    }

    private static func intArg(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let d = value as? Double { return Int(d) }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }

    private static func uuidArg(_ value: Any?, named name: String) throws -> UUID {
        guard let raw = value as? String, let id = UUID(uuidString: raw.trimmingCharacters(in: .whitespaces)) else {
            throw AgentDispatchError.invalidArguments("Missing or invalid '\(name)'")
        }
        return id
    }

    private static func doubleArg(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s) }
        return nil
    }

    public static func safeEvaluateExpression(for query: String) -> String? {
        switch query {
        case "title":
            return "document.title || ''"
        case "url":
            return "location.href || ''"
        case "selection":
            return "(window.getSelection ? String(window.getSelection()) : '')"
        case "headings":
            return "JSON.stringify(Array.from(document.querySelectorAll('h1,h2,h3,h4,h5,h6')).slice(0,50).map(h => (h.innerText || h.textContent || '').trim()).filter(Boolean))"
        case "status_text":
            return "JSON.stringify(Array.from(document.querySelectorAll('[role=status],[role=alert],[aria-live]')).slice(0,20).map(el => (el.innerText || el.textContent || '').trim()).filter(Boolean))"
        case "visible_text":
            return "(document.body && document.body.innerText ? document.body.innerText.replace(/\\s+/g, ' ').trim().slice(0, 4000) : '')"
        case "links_count":
            return "String(document.querySelectorAll('a[href]').length)"
        default:
            return nil
        }
    }

    /// An approved v2 note this turn may see, by ID (and, for a path read, only at that path).
    private func readApprovedNote(id: String, path: String?, vault: MemoryVault, access: MemoryAccessContext)
        async throws -> String
    {
        guard let note = try await vault.readNote(blockID: id, context: access), note.isApproved,
            path == nil || note.relativePath == path
        else {
            throw AgentDispatchError.invalidArguments("No approved memory note \(path ?? id) in this Space")
        }
        return encodeJSON(["id": id, "path": note.relativePath, "title": note.title, "content": note.body])
    }

    private func requireApproval(_ request: AgentApprovalRequest, context: AgentPolicyContext) async throws {
        guard let handler = context.approvalHandler else {
            throw AgentDispatchError.approvalRequired(request)
        }
        let approved = await handler(request)
        if !approved {
            throw AgentDispatchError.approvalRequired(request)
        }
    }

    public static func requiresCheckoutOrSubmitApproval(
        action: String,
        ref: String,
        text: String?,
        domain: String
    ) -> Bool {
        let words = wordBoundaryText("\(action) \(ref) \(text ?? "") \(domain)")
        // Each keyword must start a word, so "payment", "PayPal" and "oauth2" match but "Display" and "repay" don't.
        // "wire" must be the whole word, so "Wireless headphones" isn't a wire transfer.
        let wordStarts = [
            "pay", "purchase", "checkout", "place order", "submit payment", "buy now", "confirm order",
            "authorize", "oauth", "consent", "transfer", "delete account"
        ]
        return wordStarts.contains { words.contains(" \($0)") } || words.contains(" wire ")
    }

    /// Lowercased words of `text` joined by single spaces, with a space at each end. Words split at anything
    /// non-alphanumeric and at camelCase humps, so `r_checkout`, `placeOrder`, `pay-now` and `checkout.stripe.com`
    /// all read as separate words.
    static func wordBoundaryText(_ text: String) -> String {
        var out = " "
        var afterLowercase = false
        for ch in text {
            guard ch.isLetter || ch.isNumber else {
                if out.last != " " { out.append(" ") }
                afterLowercase = false
                continue
            }
            if ch.isUppercase && afterLowercase { out.append(" ") }
            out.append(contentsOf: ch.lowercased())
            afterLowercase = ch.isLowercase || ch.isNumber
        }
        if out.last != " " { out.append(" ") }
        return out
    }

    private static func isSubmitSendOrDelete(action: String, ref: String, text: String?) -> Bool {
        let combined = "\(action) \(ref) \(text ?? "")".lowercased()
        let keywords = ["submit", "send", "delete", "post"]
        return keywords.contains { combined.contains($0) }
    }

    /// Actions that cannot submit, pay or delete. Anything else, including unknown actions, still needs consent.
    private static func isReadOnlyAction(_ action: String) -> Bool {
        ["hover", "focus", "scroll"].contains(action.lowercased())
    }

    static func isSensitiveURL(_ url: URL) -> Bool {
        let host = (url.host ?? "").lowercased()
        // Public documentation hosts (e.g. docs.stripe.com/api/payment_intents) describe APIs rather than
        // executing live checkouts, payments, or OAuth grants.
        if host.hasPrefix("docs.")
            || host.hasPrefix("developer.")
            || host.hasPrefix("developers.")
            || host.hasSuffix(".readthedocs.io")
            || host == "en.wikipedia.org" {
            return false
        }
        let sensitiveSegments: Set<String> = [
            "checkout", "oauth", "oauth2", "authorize", "pay", "payment", "payments", "billing"
        ]
        return url.pathComponents.contains { sensitiveSegments.contains($0.lowercased()) }
    }

    private static func isCredentialedContent(urlString: String, title: String, body: String) -> Bool {
        let lowerURL = urlString.lowercased()
        let urlSignals = [
            "/account", "/billing", "/checkout", "/oauth", "/authorize",
            "/login", "/signin", "/sign-in", "/bank", "/wallet", "/settings/security", "/admin"
        ]
        if urlSignals.contains(where: { lowerURL.contains($0) }) {
            return true
        }
        let combined = "\(title) \(body)".lowercased()
        if combined.contains(ProbeScript.redactedPlaceholder.lowercased()) {
            return true
        }
        let bodySignals = [
            "password", "one-time-code", "cc-number", "bearer ", "api_key", "secret_key", "session_token"
        ]
        return bodySignals.contains { combined.contains($0) }
    }

    private static func canonicalOrigin(for url: URL) -> String? {
        if let origin = ProbeScript.originString(for: url), origin != "null" {
            return origin.lowercased()
        }
        return url.host?.lowercased()
    }

    public static func callSignature(name: String, argumentsJSON: String) -> String {
        let normalized = canonicalizeJSON(argumentsJSON)
        let digest = SHA256.hash(data: Data("\(name)|\(normalized)".utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func canonicalizeJSON(_ raw: String) -> String {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data, options: []),
              JSONSerialization.isValidJSONObject(obj),
              let sorted = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else {
            return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return String(decoding: sorted, as: UTF8.self)
    }

    private func decodeArguments(_ raw: String) throws -> [String: Any] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [:] }
        guard let data = trimmed.data(using: .utf8),
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AgentDispatchError.invalidArguments("Arguments must be a JSON object")
        }
        return obj
    }

    /// Pre-captures the active tab's interactive snapshot and registers its live refs in the dispatcher
    /// before a wrapped harness starts, eliminating the redundant Turn-1 `browser_snapshot` roundtrip.
    /// Strictly disabled in Private Space.
    public func prewarmActiveSnapshot(
        tabID: UUID,
        bridge: any OhmBrowserBridge,
        context: AgentPolicyContext
    ) async -> AgentSnapshotResult? {
        guard !context.isPrivateSpace else { return nil }
        return try? await captureAndRecordSnapshot(
            tabID: tabID,
            interactiveOnly: true,
            showHidden: false,
            selector: nil,
            rootRef: nil,
            bridge: bridge,
            context: context
        )
    }

    /// Registers a pre-captured active-tab snapshot into dispatcher state (taint gate, live refs, in-scope origin)
    /// when a turn starts from an Ask-open cache hit. Strictly ignored in Private Space.
    public func recordPrewarmedSnapshot(
        _ snap: AgentSnapshotResult,
        tabID: UUID,
        context: AgentPolicyContext
    ) {
        guard !context.isPrivateSpace else { return }
        recordSnapshot(snap, tabID: tabID, rootRef: nil, context: context)
    }

    private func captureAndRecordSnapshot(
        tabID: UUID,
        interactiveOnly: Bool = true,
        showHidden: Bool = false,
        selector: String? = nil,
        rootRef: String? = nil,
        bridge: any OhmBrowserBridge,
        context: AgentPolicyContext
    ) async throws -> AgentSnapshotResult {
        let snap = try await bridge.snapshot(
            tabID: tabID,
            interactiveOnly: interactiveOnly,
            showHidden: showHidden,
            selector: selector,
            rootRef: rootRef
        )
        recordSnapshot(snap, tabID: tabID, rootRef: rootRef, context: context)
        return snap
    }

    private func recordSnapshot(
        _ snap: AgentSnapshotResult,
        tabID: UUID,
        rootRef: String?,
        context: AgentPolicyContext
    ) {
        scopeTaintGate.markReadUntrusted()
        if snap.refs.contains(where: \.isSensitive) ||
            Self.isCredentialedContent(urlString: snap.url, title: snap.title, body: snap.tree) {
            scopeTaintGate.markReadCredentialed()
        }
        let prevGen = latestGenerationByTabID[tabID]
        if let prevGen, prevGen != snap.generation {
            invalidatePendingGrantsOnMutation()
        }
        latestGenerationByTabID[tabID] = snap.generation
        if rootRef != nil, prevGen == snap.generation, let known = latestRefsByTabID[tabID] {
            // A ref-scoped read stays in the current generation, so the page's other refs (and the button names
            // the checkout gate reads) stay live; it only refreshes or adds the refs inside its scope.
            let scoped = Set(snap.refs.map(\.raw))
            latestRefsByTabID[tabID] = known.filter { !scoped.contains($0.raw) } + snap.refs
        } else {
            latestRefsByTabID[tabID] = snap.refs
        }
        if !context.isPrivateSpace,
           let snapURL = URL(string: snap.url),
           let origin = Self.canonicalOrigin(for: snapURL) {
            inScopeOrigins.insert(origin)
        }
    }

    /// Egress and sensitive-URL checks for any tool that loads a new URL in a fresh tab.
    private func authorizeOpening(_ url: URL, toolName: String, context: AgentPolicyContext) async throws {
        let targetOrigin = Self.canonicalOrigin(for: url) ?? url.absoluteString.lowercased()
        let isExternalOrigin = !inScopeOrigins.isEmpty && !inScopeOrigins.contains(targetOrigin)
        if isExternalOrigin && scopeTaintGate.readUntrusted && scopeTaintGate.readCredentialed {
            scopeTaintGate.requestOutOfScopeEgress(approved: false)
            if !scopeTaintGate.egressAllowed {
                throw AgentDispatchError.outOfScopeEgressBlocked(origin: targetOrigin)
            }
        }
        if Self.isSensitiveURL(url) {
            try await requireHighImpactGrant(
                AgentApprovalRequest(
                    toolName: toolName,
                    domain: url.host ?? "",
                    actionSummary: Self.humanSensitiveURLApprovalTitle(for: url),
                    reversibility: .ohmCanUndo
                ),
                tabID: nil,
                ref: nil,
                context: context
            )
        }
    }

    static let maxEvaluateExpressionChars = 8_192
    /// Driving-session gate name for free-form `browser_evaluate`, which can change the page like an action.
    private static let scriptEvaluationGate = "browser_evaluate_script"
    /// Driving-session gate name for the `computer` actions that change another app.
    private static let computerControlGate = "computer_control"
    private static let maxUploadBytes = 20_000_000
    private static let maxDownloadBytes = 50_000_000

    /// Free-form JS policy (Read-only mode already denies `browser_evaluate`): never in Private Spaces; free on local dev origins; elsewhere it needs
    /// hands-free mode or the user's OK.
    private func authorizeScriptEvaluation(tabID: UUID, tabURL: String, context: AgentPolicyContext) async throws {
        guard !context.isPrivateSpace else { throw AgentDispatchError.privateSpaceReadBlocked }
        try await enforceDrivingSession(for: Self.scriptEvaluationGate, context: context)
        let url = URL(string: tabURL)
        guard !Self.isLocalDevelopmentURL(url), context.trustDialMode != .handsFree else { return }
        let host = url?.host ?? ""
        try await requireApproval(
            AgentApprovalRequest(
                toolName: "browser_evaluate",
                domain: host,
                actionSummary: "Run custom JavaScript on \(host.isEmpty ? "this page" : host)",
                reversibility: .siteCanUndo,
                tabID: tabID
            ),
            context: context
        )
    }

    /// `localhost`, `*.localhost`, loopback IPs (`127.x`, `[::1]`), and `file:` pages.
    public static func isLocalDevelopmentURL(_ url: URL?) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "file" { return true }
        guard scheme == "http" || scheme == "https" else { return false }
        let host = (url.host ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host.hasSuffix(".localhost") || host == "::1" { return true }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        return octets.count == 4 && octets.first == "127" && octets.allSatisfy { UInt8($0) != nil }
    }

    /// `tabID`, or the `tabId` / `tab_id` spellings some clients send.
    static func rawTabID(_ args: [String: Any]) -> String? {
        (args["tabID"] ?? args["tabId"] ?? args["tab_id"]) as? String
    }

    private static func listLimit(_ value: Any?) -> Int {
        min(max(intArg(value) ?? 50, 1), 500)
    }

    private func openTab(
        rawURL: String?,
        background: Bool,
        returnSnapshot: Bool,
        returnRead: Bool = false,
        bridge: any OhmBrowserBridge,
        context: AgentPolicyContext
    ) async throws -> String {
        guard let rawURL, let url = URL(string: rawURL) else {
            throw AgentDispatchError.invalidArguments("Invalid or missing 'url'")
        }
        let targetOrigin = Self.canonicalOrigin(for: url) ?? url.absoluteString.lowercased()
        try await authorizeOpening(url, toolName: "browser_open", context: context)
        let tab: AgentTabSummary
        if background {
            tab = try await bridge.openBackgroundTab(url: url)
        } else {
            tab = try await bridge.openTab(url: url, background: false)
        }
        attachedTabIDs.insert(tab.id)
        if !background || attachedTabID == nil {
            attachedTabID = tab.id
        }
        if !context.isPrivateSpace {
            inScopeOrigins.insert(targetOrigin)
        }
        invalidatePendingGrantsOnMutation()
        return try await encodeTabWithOptionalSnapshot(
            tab: tab,
            returnSnapshot: returnSnapshot,
            returnRead: returnRead,
            bridge: bridge,
            context: context
        )
    }

    private func encodeTabWithOptionalSnapshot(
        tab: AgentTabSummary,
        returnSnapshot: Bool,
        returnRead: Bool = false,
        bridge: any OhmBrowserBridge,
        context: AgentPolicyContext
    ) async throws -> String {
        guard (returnSnapshot || returnRead), !context.isPrivateSpace else {
            return try encodeCodable(tab)
        }
        let encodedTab = try JSONEncoder().encode(tab)
        var dict = (try? JSONSerialization.jsonObject(with: encodedTab) as? [String: Any]) ?? [
            "id": tab.id.uuidString,
            "title": tab.title,
            "urlString": tab.urlString,
            "isPrivate": tab.isPrivate,
            "isActive": tab.isActive,
            "isBackground": tab.isBackground,
            "engine": tab.engine.rawValue
        ]
        if returnSnapshot, let snap = try? await captureAndRecordSnapshot(
            tabID: tab.id,
            bridge: bridge,
            context: context
        ) {
            if !snap.title.isEmpty {
                dict["title"] = snap.title
            }
            dict["tree"] = Self.compactSnapshotTree(snap.tree, maxChars: 4000)
            dict["diff"] = snap.diff
            dict["generation"] = snap.generation
            dict["refsCount"] = snap.refsCount
            dict["url"] = snap.url

            // Zero-IPC pageSummary derived directly from snapshot tree (saves 2 extra WebKit IPCs & forced layouts).
            let resolvedTitle = snap.title.isEmpty ? tab.title : snap.title
            let pageSummary = Self.pageSummaryFromTree(title: resolvedTitle, tree: snap.tree, maxChars: 250)
            if !pageSummary.isEmpty {
                dict["pageSummary"] = pageSummary
            }
        }
        if returnRead, let readResult = try? await bridge.readPage(tabID: tab.id) {
            scopeTaintGate.markReadUntrusted()
            if !readResult.title.isEmpty { dict["title"] = readResult.title }
            dict["paragraphs"] = readResult.paragraphs
            dict["links"] = readResult.links.map { ["text": $0.text, "url": $0.url] }
        }
        if let hint = await networkTapHint(tabID: tab.id, bridge: bridge, context: context) {
            dict["networkTapHint"] = hint
        }
        return encodeJSON(dict)
    }

    private static func pageSummaryFromTree(title: String, tree: String, maxChars: Int = 250) -> String {
        var headings: [String] = []
        var snippets: [String] = []
        for rawLine in tree.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if let q1 = line.firstIndex(of: "\""), let q2 = line[line.index(after: q1)...].firstIndex(of: "\"") {
                let text = String(line[line.index(after: q1)..<q2]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                if line.contains("heading") {
                    if headings.count < 5 { headings.append(text) }
                } else if snippets.count < 6 {
                    snippets.append(text)
                }
            }
        }
        return compactPageSummary(
            title: title,
            headings: headings,
            snippet: snippets.joined(separator: " · "),
            maxChars: maxChars
        )
    }

    static func compactPageSummary(
        title: String,
        headings: [String],
        snippet: String,
        maxChars: Int = 250
    ) -> String {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var segments: [String] = []
        if !cleanTitle.isEmpty {
            segments.append(cleanTitle)
        }
        let filteredHeadings = headings.filter { h in
            cleanTitle.isEmpty || h.caseInsensitiveCompare(cleanTitle) != .orderedSame
        }
        if !filteredHeadings.isEmpty {
            segments.append(filteredHeadings.prefix(3).joined(separator: " | "))
        }
        let cleanSnippet = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanSnippet.isEmpty {
            segments.append(cleanSnippet)
        }
        let joined = segments.joined(separator: " — ")
        guard joined.count > maxChars else { return joined }
        guard maxChars > 1 else { return String(joined.prefix(maxChars)) }
        return String(joined.prefix(maxChars - 1)) + "…"
    }

    /// The action's text; for `upload`, the file as JSON `{fileName, content, mimeType}`, whose binary content (from
    /// `contentBase64` or `path`) is a base64 `data:` URL. A local file outside the artifacts folder goes to a site
    /// only once the user approves it.
    private func resolveActionText(
        rawAction: String,
        args: [String: Any],
        tabID: UUID,
        bridge: any OhmBrowserBridge,
        context: AgentPolicyContext
    ) async throws -> String? {
        let text = args["text"] as? String
        guard rawAction.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "upload" else {
            return text
        }
        var fileName = (args["fileName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        var mimeType = (args["mimeType"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        var content = text ?? "Sample document"
        var bytes = (args["contentBase64"] as? String).flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
        if let rawPath = (args["path"] as? String).flatMap({ $0.isEmpty ? nil : $0 }) {
            let jail = ArtifactJail(rootDirectory: artifactsDirectory)
            let fileURL = (try? jail.resolveURL(for: rawPath, createRootIfNeeded: false))
                .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
                ?? URL(fileURLWithPath: (rawPath as NSString).expandingTildeInPath).resolvingSymlinksInPath()
            let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
            guard size >= 0 else { throw AgentDispatchError.invalidArguments("No file at '\(rawPath)'") }
            guard size <= Self.maxUploadBytes else {
                throw AgentDispatchError.invalidArguments("'\(rawPath)' is over \(Self.maxUploadBytes / 1_000_000) MB")
            }
            if !fileURL.path.hasPrefix(jail.canonicalRootPath + "/"), context.trustDialMode != .handsFree {
                let domain = await resolveTabDomain(tabID: tabID, bridge: bridge)
                try await requireApproval(
                    AgentApprovalRequest(
                        toolName: "browser_act",
                        domain: domain,
                        actionSummary: "Upload \(fileURL.lastPathComponent) to \(domain.isEmpty ? "this page" : domain)",
                        reversibility: .irreversible,
                        tabID: tabID
                    ),
                    context: context
                )
            }
            bytes = try Data(contentsOf: fileURL)
            fileName = fileName ?? fileURL.lastPathComponent
            mimeType = mimeType ?? UTType(filenameExtension: fileURL.pathExtension)?.preferredMIMEType
        }
        if let bytes {
            guard bytes.count <= Self.maxUploadBytes else {
                throw AgentDispatchError.invalidArguments("The file is over \(Self.maxUploadBytes / 1_000_000) MB")
            }
            content = "data:\(mimeType ?? "application/octet-stream");base64," + bytes.base64EncodedString()
        }
        return encodeJSON([
            "fileName": fileName ?? "document.txt",
            "content": content,
            "mimeType": mimeType ?? (bytes == nil ? "text/plain" : "application/octet-stream")
        ])
    }

    private func performValidatedAction(
        toolName: String,
        tabID: UUID,
        ref: String,
        rawAction: String,
        text: String?,
        clearFirstOverride: Bool?,
        bridge: any OhmBrowserBridge,
        context: AgentPolicyContext
    ) async throws -> AgentActResult {
        let normalized = Self.normalizeBrowserAction(rawAction)
        let action = normalized.action
        let clearFirst = clearFirstOverride ?? normalized.clearFirst
        let domain = await resolveTabDomain(tabID: tabID, bridge: bridge)
        let matchedRef = latestRefsByTabID[tabID]?.first(where: { Self.refMatches($0, target: ref) })
        if matchedRef?.isSensitive == true {
            scopeTaintGate.markReadCredentialed()
        }

        let mutates = !Self.isReadOnlyAction(action)
        // Snapshot refs are bare `eN`, so a "Place order" or "Pay now" button is only recognizable by its name.
        // Links are left out so "Wireless headphones" doesn't read as a wire transfer.
        let buttonName = matchedRef.flatMap { $0.isSubmitLike || $0.role == "button" ? $0.name : nil } ?? ""
        let isIrreversible = mutates &&
            Self.requiresCheckoutOrSubmitApproval(action: action, ref: "\(ref) \(buttonName)", text: text, domain: domain)
        let isReversibleSubmit = mutates &&
            (Self.isSubmitSendOrDelete(action: action, ref: ref, text: text) || matchedRef?.isSubmitLike == true)
        let allowPurchaseBypass = context.trustDialMode == .handsFree && context.allowUnattendedPurchases && !context.isPrivateSpace
        if (isIrreversible && !allowPurchaseBypass) || (isReversibleSubmit && context.trustDialMode != .handsFree) {
            try await requireHighImpactGrant(
                AgentApprovalRequest(
                    toolName: toolName,
                    domain: domain,
                    actionSummary: Self.humanActionApprovalTitle(
                        action: action,
                        targetName: matchedRef?.name,
                        domain: domain,
                        isIrreversible: isIrreversible
                    ),
                    reversibility: isIrreversible ? .irreversible : .siteCanUndo,
                    tabID: tabID,
                    ref: ref
                ),
                tabID: tabID,
                ref: ref,
                context: context
            )
        }
        let result = try await bridge.act(
            tabID: tabID,
            ref: ref,
            action: action,
            text: text,
            clearFirst: clearFirst
        )
        if result.ok {
            invalidatePendingGrantsOnMutation()
        }
        return result
    }

    private static func normalizeBrowserAction(_ rawAction: String) -> (action: String, clearFirst: Bool) {
        let trimmed = rawAction.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed == "fill" {
            return ("type", true)
        }
        return (trimmed, false)
    }

    static func humanSiteFeatureApprovalTitle(toolName: String, domain: String, isCheckoutOrPay: Bool) -> String {
        let host = domain.isEmpty ? "this site" : domain
        let lower = toolName.lowercased()
        if isCheckoutOrPay && (lower.contains("checkout") || lower.contains("order") || lower.contains("pay") || lower.contains("purchase")) {
            return "Place order on \(host)"
        }
        let actionLabel = humanizedToolIdentifier(toolName)
        return "Run \(actionLabel) on \(host)"
    }

    static func humanSensitiveURLApprovalTitle(for url: URL) -> String {
        let host = (url.host?.isEmpty == false ? url.host : nil) ?? "this site"
        let lower = url.path.lowercased()
        if lower.contains("checkout") || lower.contains("pay") || lower.contains("billing") {
            return "Open checkout on \(host)"
        }
        if lower.contains("login") || lower.contains("signin") || lower.contains("sign-in") || lower.contains("oauth") || lower.contains("auth") {
            return "Open the sign-in page on \(host)"
        }
        return "Open \(host)"
    }

    static func humanActionApprovalTitle(action: String, targetName: String?, domain: String, isIrreversible: Bool) -> String {
        let host = domain.isEmpty ? "this site" : domain
        let cleanTarget = targetName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if isIrreversible && (cleanTarget.isEmpty || cleanTarget.lowercased().contains("order") || cleanTarget.lowercased().contains("pay") || cleanTarget.lowercased().contains("checkout")) {
            return "Place order on \(host)"
        }
        let targetClause = cleanTarget.isEmpty ? "" : " \u{201C}\(cleanTarget)\u{201D}"
        switch action.lowercased() {
        case "click":
            return cleanTarget.isEmpty ? "Continue on \(host)" : "Click\(targetClause) on \(host)"
        case "type", "fill":
            return cleanTarget.isEmpty ? "Type on \(host)" : "Type into\(targetClause) on \(host)"
        case "submit", "press":
            return cleanTarget.isEmpty ? "Submit on \(host)" : "Submit\(targetClause) on \(host)"
        default:
            return cleanTarget.isEmpty ? "Continue on \(host)" : "Use\(targetClause) on \(host)"
        }
    }

    private static func humanizedToolIdentifier(_ raw: String) -> String {
        let withSpaces = raw
            .replacingOccurrences(of: #"([a-z0-9])([A-Z])"#, with: "$1 $2", options: .regularExpression)
            .replacingOccurrences(of: "[_-]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !withSpaces.isEmpty else { return "site action" }
        let lower = withSpaces.lowercased()
        return lower.prefix(1).uppercased() + lower.dropFirst()
    }

    /// Lets a click/press/submit start its effect, then (for link clicks) waits for the new page to finish
    /// loading so the post-action snapshot is not the old page. Non-navigating actions settle synchronously with 0 ms sleep.
    private func settleAfterAction(mayNavigate: Bool, tabID: UUID, bridge: any OhmBrowserBridge) async {
        guard mayNavigate else { return }
        try? await Task.sleep(nanoseconds: 15_000_000)
        await bridge.waitForNavigationSettle(tabID: tabID, timeoutMs: 1_500)
    }

    static let snapshotTruncationFooter = "... [truncated; narrow with rootRef or use browser_read]"

    static func compactSnapshotTree(
        _ tree: String,
        maxChars: Int = 4000,
        footer: String = "... (truncated; call browser_snapshot for full tree)"
    ) -> String {
        guard tree.count > maxChars else { return tree }
        let prefix = tree.prefix(max(0, maxChars - footer.count - 1))
        let kept = prefix.lastIndex(of: "\n").map { prefix[..<$0] } ?? prefix
        return String(kept) + "\n" + footer
    }

    private func encodeCodable<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        return String(decoding: data, as: UTF8.self)
    }

    private nonisolated func encodeJSON(_ dict: [String: Any]) -> String {
        OhmJSON.string(dict)
    }
}
