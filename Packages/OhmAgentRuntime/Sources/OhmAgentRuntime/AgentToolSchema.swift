import CryptoKit
import Foundation
import OhmCore
import OhmMemory
import OhmPageProbe
import Synchronization
import UniformTypeIdentifiers

// MARK: - Types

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

public struct PrefetchedPageExcerpt: Sendable, Equatable {
    public let title: String
    public let url: String
    public let excerpt: String

    public init(title: String, url: String, excerpt: String) {
        self.title = title
        self.url = url
        self.excerpt = excerpt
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

/// What a tool is called, takes and is. What it says it does is in the Ask pack.
public struct AgentToolDefinition: Sendable, Codable, Hashable {
    public let name: String
    public let inputSchemaJSON: String
    public let isReadOnly: Bool
    public let isDestructive: Bool
    public let isIdempotent: Bool

    public init(
        name: String,
        inputSchemaJSON: String,
        isReadOnly: Bool = false,
        isDestructive: Bool = false,
        isIdempotent: Bool = false
    ) {
        self.name = name
        self.inputSchemaJSON = inputSchemaJSON
        self.isReadOnly = isReadOnly
        self.isDestructive = isDestructive
        self.isIdempotent = isIdempotent
    }

    /// The tool with an `intent` the agent may give each call, which the chat shows the person in place of the tool's
    /// name. Ohm only displays it.
    fileprivate var namingItsIntent: AgentToolDefinition {
        guard name.hasPrefix("browser_") else { return self }
        let intent =
            #""intent":{"type":"string","description":"What this step is for, in a few words of the user's language, like 'Finding the order'. The user sees it. No private data."}"#
        let schema = inputSchemaJSON.replacingOccurrences(of: #""properties":{}"#, with: #""properties":{\#(intent)}"#)
            .replacingOccurrences(
                of: #"^\{"type":"object","properties":\{(?!"intent"|\})"#,
                with: #"{"type":"object","properties":{\#(intent),"#, options: .regularExpression)
        return AgentToolDefinition(
            name: name, inputSchemaJSON: schema, isReadOnly: isReadOnly, isDestructive: isDestructive,
            isIdempotent: isIdempotent)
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
    public let detail: String?
    public let scopeTaint: ScopeTaintGate?
    public let sourceOrigin: String?
    public let targetOrigin: String?
    /// What the action does, when its tool and reversibility don't say it.
    public let kind: ProposedBrowserAction.Kind?
    public let opensNewSite: Bool
    public let signedInTextSource: String?
    public let isSwitchedOff: Bool
    /// Why the person is asked, in one sentence.
    public let reason: String?
    /// What the person is asked about another Mac app, for `computer`.
    public var computer: ComputerQuestion?
    /// The Mac app the action works in, for `computer`.
    public var appName: String?

    public init(
        requestID: UUID = UUID(),
        toolName: String,
        domain: String,
        actionSummary: String,
        reversibility: ReversibilityLevel,
        tabID: UUID? = nil,
        ref: String? = nil,
        detail: String? = nil,
        scopeTaint: ScopeTaintGate? = nil,
        sourceOrigin: String? = nil,
        targetOrigin: String? = nil,
        kind: ProposedBrowserAction.Kind? = nil,
        opensNewSite: Bool = false,
        signedInTextSource: String? = nil,
        isSwitchedOff: Bool = false,
        reason: String? = nil
    ) {
        self.requestID = requestID
        self.toolName = toolName
        self.domain = domain
        self.actionSummary = actionSummary
        self.reversibility = reversibility
        self.tabID = tabID
        self.ref = ref
        self.detail = detail
        self.scopeTaint = scopeTaint
        self.sourceOrigin = sourceOrigin
        self.targetOrigin = targetOrigin
        self.kind = kind
        self.opensNewSite = opensNewSite
        self.signedInTextSource = signedInTextSource
        self.isSwitchedOff = isSwitchedOff
        self.reason = reason
    }

    func withScopeContext(taint: ScopeTaintGate, sourceOrigin: String?, reason: String? = nil)
        -> AgentApprovalRequest
    {
        var request = AgentApprovalRequest(
            requestID: requestID,
            toolName: toolName,
            domain: domain,
            actionSummary: actionSummary,
            reversibility: reversibility,
            tabID: tabID,
            ref: ref,
            detail: detail,
            scopeTaint: taint,
            sourceOrigin: sourceOrigin,
            targetOrigin: targetOrigin,
            kind: kind,
            opensNewSite: opensNewSite,
            signedInTextSource: signedInTextSource,
            isSwitchedOff: isSwitchedOff,
            reason: reason ?? self.reason
        )
        request.computer = computer
        request.appName = appName
        return request
    }

    public var proposedAction: ProposedBrowserAction {
        let pageWrite = ["browser_act", "browser_batch"].contains(toolName)
        let kind: ProposedBrowserAction.Kind =
            self.kind ?? (reversibility == .irreversible ? .delete : pageWrite ? .submit : .draft)
        let canonicalTarget =
            targetOrigin.flatMap(Self.canonicalOriginString(from:))
            ?? Self.canonicalOriginString(from: domain)
            ?? domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ProposedBrowserAction(
            kind: kind, origin: canonicalTarget, targetSummary: actionSummary, opensNewSite: opensNewSite,
            signedInTextSource: signedInTextSource, isSwitchedOff: isSwitchedOff)
    }

    private static func canonicalOriginString(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            let url = URL(string: trimmed),
            let origin = ProbeScript.originString(for: url),
            origin != "null"
        else {
            return nil
        }
        return origin.lowercased()
    }
}

public struct AgentPolicyContext: Sendable {
    public let isPrivateSpace: Bool
    public let trustDialMode: TrustDialMode
    public let keepOnThisMac: Bool
    public let allowUnattendedPurchases: Bool
    public let autoStartDriving: Bool
    public let isHumanDirectAction: Bool
    public let computerUseEnabled: Bool
    public let memoryAccess: MemoryAccessContext?
    public let approvalHandler: (@Sendable (AgentApprovalRequest) async -> Bool)?
    public let workspaceApprovalHandler: (@Sendable (WorkspaceApprovalRequest) async -> WorkspaceApprovalDecision)?
    public let onWorkspaceBound: (@Sendable (WorkspaceBindingEvent) async -> Void)?
    /// The person's settings, read again at each action so a change reaches the next one; nil follows
    /// `trustDialMode` and `allowUnattendedPurchases`.
    public let permissions: (@Sendable () async -> AgentPermissions)?
    /// Told about each payment that went ahead because the person turned on payments without asking.
    public let onUnaskedPayment: (@Sendable (AgentApprovalRequest) async -> Void)?
    /// Hears of each saved sign-in an agent used, for the chat to say.
    public let onVaultUsed: (@Sendable (VaultUse) async -> Void)?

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
        onWorkspaceBound: (@Sendable (WorkspaceBindingEvent) async -> Void)? = nil,
        permissions: (@Sendable () async -> AgentPermissions)? = nil,
        onUnaskedPayment: (@Sendable (AgentApprovalRequest) async -> Void)? = nil,
        onVaultUsed: (@Sendable (VaultUse) async -> Void)? = nil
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
        self.permissions = permissions
        self.onUnaskedPayment = onUnaskedPayment
        self.onVaultUsed = onVaultUsed
    }

    func currentPermissions() async -> AgentPermissions {
        if let permissions { return await permissions() }
        return AgentPermissions(mode: trustDialMode, paysWithoutAsking: allowUnattendedPurchases)
    }

    public var effectiveMemoryAccess: MemoryAccessContext {
        if let memoryAccess { return memoryAccess }
        return MemoryAccessContext(spaceID: nil, isPrivateSpace: isPrivateSpace)
    }
}

public enum AgentDispatchError: Error, Sendable, Equatable, CustomStringConvertible, LocalizedError {
    case unknownTool(String)
    case invalidArguments(String)
    case deniedByTrustDial(mode: TrustDialMode, tool: String)
    case privateSpaceMemoryBlocked
    case privateSpaceReadBlocked
    case tabOutOfScope(tabID: UUID)
    case tabTakenOut
    case blockedByPolicy(String)
    case declinedByPerson(AgentApprovalRequest)
    case humanDriving
    case sessionStopped
    case dispatchGrantInvalidated
    case approvalRequired(AgentApprovalRequest)
    case loopBreakerTripped(tool: String, consecutiveCount: Int)
    case noTabSelected
    case replUnavailable
    case computerUseBlocked(String)

    public var description: String {
        switch self {
        case .unknownTool(let name):
            return "Unknown tool '\(name)'. Call tools/list to see the available Ohm tools."
        case .invalidArguments(let detail):
            return detail
        case .deniedByTrustDial(let mode, let tool):
            return
                "'\(tool)' is not allowed in \(mode.title) mode, which never changes anything. The person can choose Ask or Full Access in Settings."
        case .privateSpaceMemoryBlocked:
            return "Sovereign Memory is disabled inside Private Spaces."
        case .privateSpaceReadBlocked:
            return "Private Space tabs and data cannot be read or modified by agents."
        case .tabOutOfScope(let tabID):
            return
                "Tab \(tabID.uuidString) is outside this turn's attached tab scope. Attach it or call browser_tabs to pick an attached tab."
        case .tabTakenOut:
            return
                "The user took this page out of the chat. Tell them: “You took this page out of the chat. Attach it to let me read it.”"
        case .blockedByPolicy(let reason):
            return reason
        case .declinedByPerson(let request):
            return
                "The person declined this: \(request.actionSummary). It didn't time out and the page isn't broken, so don't try it again or another way. Go on without it, or say what you need it for."
        case .humanDriving:
            return "Paused because the user is interacting with the tab. Wait for them to resume."
        case .sessionStopped:
            return "This agent session has been stopped. Start a new turn to continue."
        case .dispatchGrantInvalidated:
            return "A pending action grant was invalidated by a page change. Capture a fresh snapshot and retry."
        case .approvalRequired(let request):
            return
                "Approval required before running '\(request.toolName)': \(request.actionSummary). \(request.reason ?? "") Nobody can answer that here, so it stays blocked."
        case .loopBreakerTripped(let tool, let count):
            return "Stopped after \(count) identical consecutive '\(tool)' calls. Change arguments or inspect state."
        case .noTabSelected:
            return "No active browser tab is selected. Call browser_open or pass a tabID from browser_tabs."
        case .replUnavailable:
            return "The JavaScript REPL is unavailable in this environment."
        case .computerUseBlocked(let detail):
            return detail
        }
    }

    public var errorDescription: String? { description }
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
    case monthlyCapExceeded(requestedMicros: Int64, remainingMicros: Int64)
    case negativeAmount
}

public actor SpendLedger {
    public private(set) var governor: SpendGovernor
    private var activeReservations: [UUID: Int64] = [:]

    public init(monthlyCapMicros: Int64 = 20_000_000) {
        self.governor = SpendGovernor(capMicros: Int(max(0, monthlyCapMicros)))
    }

    public var monthlyCapMicros: Int64 { Int64(governor.capMicros) }
    public var spentMicros: Int64 { Int64(governor.committedMicros) }
    public var reservedMicros: Int64 { Int64(governor.reservedMicros) }
    public var remainingMicros: Int64 {
        Int64(max(0, governor.capMicros - governor.committedMicros - governor.reservedMicros))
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
            if governor.hasPendingReservation { governor.releaseUncancelled() }
            guard governor.reserve(micros: Int(newTotal)) else {
                if oldTotal > 0 { _ = governor.reserve(micros: Int(oldTotal)) }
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
            if nextReserve > 0 { _ = governor.reserve(micros: nextReserve) }
        }
    }

    public func release(reservation: SpendReservation) {
        guard activeReservations.removeValue(forKey: reservation.id) != nil else { return }
        governor.releaseUncancelled()
        let remainingReserved = activeReservations.values.reduce(0, +)
        if remainingReserved > 0 { _ = governor.reserve(micros: Int(remainingReserved)) }
    }

    @discardableResult
    public func resetPeriod(newCapMicros: Int64) -> Bool {
        guard !governor.hasPendingReservation, activeReservations.isEmpty else { return false }
        governor.resetPeriod(newCapMicros: Int(max(0, newCapMicros)))
        return true
    }
}

// MARK: - Lean Tool Catalog

public enum AgentToolCatalog {
    private static let definitions: [AgentToolDefinition] = [
        AgentToolDefinition(
            name: "browser_tabs",
            inputSchemaJSON: #"{"type":"object","properties":{},"additionalProperties":false}"#,
            isReadOnly: true, isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_open",
            inputSchemaJSON:
                #"{"type":"object","properties":{"url":{"type":"string"},"urls":{"type":"array","items":{"type":"string"}},"background":{"type":"boolean","default":true,"description":"false only when the user asked to see the page"},"returnSnapshot":{"type":"boolean","default":true},"returnRead":{"type":"boolean","default":false}}}"#
        ),
        AgentToolDefinition(
            name: "browser_close",
            inputSchemaJSON:
                #"{"type":"object","properties":{"tabID":{"type":"string"}},"additionalProperties":false}"#,
            isDestructive: true
        ),
        AgentToolDefinition(
            name: "browser_focus",
            inputSchemaJSON:
                #"{"type":"object","properties":{"tabID":{"type":"string"}},"required":["tabID"],"additionalProperties":false}"#,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_wait_for_sign_in",
            inputSchemaJSON:
                #"{"type":"object","properties":{"tabID":{"type":"string"}},"additionalProperties":false}"#
        ),
        AgentToolDefinition(
            name: "browser_navigate",
            inputSchemaJSON:
                #"{"type":"object","properties":{"tabID":{"type":"string"},"action":{"type":"string","enum":["goto","back","forward","reload"],"default":"goto"},"url":{"type":"string"},"engine":{"type":"string","enum":["compatibility","default"]}}}"#
        ),
        AgentToolDefinition(
            name: "browser_snapshot",
            inputSchemaJSON:
                #"{"type":"object","properties":{"tabID":{"type":"string"},"interactiveOnly":{"type":"boolean","default":true},"showHidden":{"type":"boolean","default":false},"selector":{"type":"string"},"ref":{"type":"string"}}}"#,
            isReadOnly: true, isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_read",
            inputSchemaJSON:
                #"{"type":"object","properties":{"tabID":{"type":"string"},"tabIDs":{"type":"array","items":{"type":"string"}},"offset":{"type":"integer","minimum":0},"maxChars":{"type":"integer","minimum":1000,"maximum":40000},"hidden":{"type":"boolean","default":false},"fromTop":{"type":"boolean","default":false}}}"#,
            isReadOnly: true, isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_transcript",
            inputSchemaJSON:
                #"{"type":"object","properties":{"tabID":{"type":"string"},"language":{"type":"string"},"offset":{"type":"integer","minimum":0},"maxChars":{"type":"integer","minimum":1000,"maximum":60000}}}"#,
            isReadOnly: true, isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_copy",
            inputSchemaJSON:
                #"{"type":"object","properties":{"tabID":{"type":"string"},"url":{"type":"string"},"returnSnapshot":{"type":"boolean","default":true},"returnRead":{"type":"boolean","default":false}}}"#
        ),
        AgentToolDefinition(
            name: "browser_show",
            inputSchemaJSON:
                #"{"type":"object","properties":{"tabID":{"type":"string"},"place":{"type":"string"},"ref":{"type":"string"},"to":{"type":"string","enum":["top","bottom"]}}}"#,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_act",
            inputSchemaJSON:
                #"{"type":"object","properties":{"tabID":{"type":"string"},"ref":{"type":"string"},"action":{"type":"string","enum":["click","fill","type","press","select","hover","focus","scroll","upload"]},"text":{"type":"string"},"clearFirst":{"type":"boolean"},"fileName":{"type":"string"},"mimeType":{"type":"string"},"contentBase64":{"type":"string"},"path":{"type":"string"},"returnSnapshot":{"type":"boolean","default":true}},"required":["ref","action"]}"#
        ),
        AgentToolDefinition(
            name: "browser_batch",
            inputSchemaJSON:
                #"{"type":"object","properties":{"tabID":{"type":"string"},"actions":{"type":"array","items":{"type":"object","properties":{"ref":{"type":"string"},"action":{"type":"string"},"text":{"type":"string"},"clearFirst":{"type":"boolean"},"fileName":{"type":"string"},"mimeType":{"type":"string"},"contentBase64":{"type":"string"},"path":{"type":"string"}},"required":["ref","action"]}}},"required":["actions"]}"#
        ),
        AgentToolDefinition(
            name: "browser_screenshot",
            inputSchemaJSON:
                #"{"type":"object","properties":{"tabID":{"type":"string"},"annotated":{"type":"boolean","default":false},"format":{"type":"string","enum":["jpeg","png"],"default":"jpeg"}}}"#,
            isReadOnly: true, isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_evaluate",
            inputSchemaJSON:
                #"{"type":"object","properties":{"tabID":{"type":"string"},"query":{"type":"string"},"expression":{"type":"string"}}}"#
        ),
        AgentToolDefinition(
            name: "browser_repl",
            inputSchemaJSON: #"{"type":"object","properties":{"code":{"type":"string"}},"required":["code"]}"#
        ),
        AgentToolDefinition(
            name: "browser_fetch",
            inputSchemaJSON:
                #"{"type":"object","properties":{"url":{"type":"string"},"urls":{"type":"array","items":{"type":"string"}},"grep":{"type":"string"},"maxChars":{"type":"integer"},"maxLinks":{"type":"integer"}}}"#,
            isReadOnly: true, isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_search",
            inputSchemaJSON:
                #"{"type":"object","properties":{"query":{"type":"string"},"queries":{"type":"array","items":{"type":"string"}},"limit":{"type":"integer","default":8},"fetchTop":{"type":"integer"},"grep":{"type":"string"},"maxChars":{"type":"integer"}}}"#,
            isReadOnly: true, isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_console",
            inputSchemaJSON:
                #"{"type":"object","properties":{"tabID":{"type":"string"},"level":{"type":"string"},"limit":{"type":"integer","default":50}}}"#,
            isReadOnly: true, isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_network",
            inputSchemaJSON:
                #"{"type":"object","properties":{"tabID":{"type":"string"},"urlContains":{"type":"string"},"status":{"type":"integer"},"limit":{"type":"integer","default":50}}}"#,
            isReadOnly: true, isIdempotent: true
        ),
        AgentToolDefinition(
            name: "browser_spaces",
            inputSchemaJSON:
                #"{"type":"object","properties":{"space":{"type":"string","description":"ID or name; a new name makes one. Leave out to list."},"name":{"type":"string","description":"Rename it"},"symbol":{"type":"string","description":"SF Symbol"},"color":{"type":"string","enum":["indigo","orange","teal","rose"]},"pages":{"type":"array","items":{"type":"object","properties":{"url":{"type":"string","description":"Address or full file path"},"as":{"type":"string","enum":["pinned","saved","open"],"default":"pinned"},"folder":{"type":"string","description":"Saves it in this folder"},"title":{"type":"string"}},"required":["url"]}},"chat":{"type":"object","properties":{"folder":{"type":"string","description":"Project folder it works in"},"message":{"type":"string","description":"Sent right away"}}},"note":{"type":"string","description":"For memory, in the chat's project or else the Space"}},"additionalProperties":false}"#,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "computer",
            inputSchemaJSON:
                #"{"type":"object","properties":{"action":{"type":"string","enum":["apps","windows","tree","click","type","key","open","screenshot","steps"]},"app":{"type":"string","description":"App name, e.g. Notes."},"bundleId":{"type":"string","description":"e.g. com.apple.Notes."},"pid":{"type":"integer"},"windowId":{"type":"integer"},"ref":{"type":"string","description":"Element ref from the latest tree."},"x":{"type":"number"},"y":{"type":"number"},"text":{"type":"string","maxLength":8000},"key":{"type":"string","description":"e.g. Enter, Tab, ArrowDown, s."},"modifiers":{"type":"array","items":{"type":"string","enum":["command","shift","option","control","fn"]}},"depth":{"type":"integer","minimum":1,"maximum":30},"maxNodes":{"type":"integer","minimum":1,"maximum":2000},"front":{"type":"boolean","description":"Bring the app forward first."},"full":{"type":"boolean"},"picture":{"type":"boolean","description":"For `screenshot`: what matters is only in the picture."},"steps":{"type":"array","maxItems":20,"description":"For `steps`: objects with `action` and that action's own arguments. The app is named once, outside.","items":{"type":"object","properties":{"action":{"type":"string","enum":["click","type","key","tree"]},"ref":{"type":"string"},"x":{"type":"number"},"y":{"type":"number"},"text":{"type":"string"},"key":{"type":"string"},"modifiers":{"type":"array","items":{"type":"string"}},"front":{"type":"boolean"}},"required":["action"]}}},"required":["action"]}"#,
            isReadOnly: false,
            isDestructive: true,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "vault_list",
            inputSchemaJSON:
                #"{"type":"object","properties":{"origin":{"type":"string","description":"Optional URL or origin to filter matching credentials."}}}"#,
            isReadOnly: true,
            isDestructive: false,
            isIdempotent: true
        ),
        AgentToolDefinition(
            name: "vault_fill",
            inputSchemaJSON:
                #"{"type":"object","properties":{"tabID":{"type":"string","description":"Target tab UUID (defaults to active tab)."},"account":{"type":"string","description":"The user name the person asked for, when they named one."},"credentialID":{"type":"string","description":"Credential UUID from vault_list. Leave it out to use the account named, the only one, or the one used last."}}}"#,
            isReadOnly: false,
            isDestructive: false,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "vault_totp",
            inputSchemaJSON:
                #"{"type":"object","properties":{"tabID":{"type":"string","description":"Target tab UUID (defaults to active tab)."},"account":{"type":"string","description":"The user name the person asked for, when they named one."},"credentialID":{"type":"string","description":"Credential UUID from vault_list. Leave it out to use the account named, the only one, or the one used last."}}}"#,
            isReadOnly: false,
            isDestructive: false,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "vault_passkey",
            inputSchemaJSON:
                #"{"type":"object","properties":{"tabID":{"type":"string","description":"Target tab UUID (defaults to active tab)."},"account":{"type":"string","description":"The user name the person asked for, when they named one."},"credentialID":{"type":"string","description":"Passkey UUID from vault_list. Leave it out to use the account named, the only one, or the one used last."}}}"#,
            isReadOnly: false,
            isDestructive: false,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "vault_new_password",
            inputSchemaJSON:
                #"{"type":"object","properties":{"tabID":{"type":"string","description":"Target tab UUID (defaults to active tab)."},"account":{"type":"string","description":"The user name the password is for, if the form doesn't show it."}}}"#,
            isReadOnly: false,
            isDestructive: false,
            isIdempotent: false
        ),
        AgentToolDefinition(
            name: "memory_recall",
            inputSchemaJSON:
                #"{"type":"object","properties":{"query":{"type":"string"},"sources":{"type":"array","items":{"type":"string"}},"limit":{"type":"integer","default":10}},"required":["query"]}"#,
            isReadOnly: true, isIdempotent: true
        ),
        AgentToolDefinition(
            name: "memory_search",
            inputSchemaJSON:
                #"{"type":"object","properties":{"query":{"type":"string"},"limit":{"type":"integer","default":10}},"required":["query"]}"#,
            isReadOnly: true, isIdempotent: true
        ),
        AgentToolDefinition(
            name: "memory_read",
            inputSchemaJSON: #"{"type":"object","properties":{"id":{"type":"string"},"path":{"type":"string"}}}"#,
            isReadOnly: true, isIdempotent: true
        ),
        AgentToolDefinition(
            name: "memory_remember",
            inputSchemaJSON:
                #"{"type":"object","properties":{"text":{"type":"string"},"host":{"type":"string"},"kind":{"type":"string"},"sourceURL":{"type":"string"}},"required":["text"]}"#
        ),
        AgentToolDefinition(
            name: "memory_forget",
            inputSchemaJSON: #"{"type":"object","properties":{"id":{"type":"string"}},"required":["id"]}"#,
            isDestructive: true
        ),
        AgentToolDefinition(
            name: "skills_list",
            inputSchemaJSON: #"{"type":"object","properties":{},"additionalProperties":false}"#,
            isReadOnly: true, isIdempotent: true
        ),
        AgentToolDefinition(
            name: "skills_show",
            inputSchemaJSON: #"{"type":"object","properties":{"name":{"type":"string"}},"required":["name"]}"#,
            isReadOnly: true, isIdempotent: true
        ),
        // Ask-only host-confined project folder tools
        AgentToolDefinition(
            name: "workspace_create",
            inputSchemaJSON: #"{"type":"object","properties":{"name":{"type":"string"}},"required":["name"]}"#
        ),
        AgentToolDefinition(
            name: "workspace_locate",
            inputSchemaJSON:
                #"{"type":"object","properties":{"query":{"type":"string"},"explicitPath":{"type":"string"},"gitRemote":{"type":"string"},"branch":{"type":"string"},"filename":{"type":"string"},"chooseFolderIfMissing":{"type":"boolean"}}}"#,
            isReadOnly: true, isIdempotent: true
        ),
        AgentToolDefinition(
            name: "workspace_list",
            inputSchemaJSON:
                #"{"type":"object","properties":{"path":{"type":"string"},"candidatePath":{"type":"string"},"maxEntries":{"type":"integer"}}}"#,
            isReadOnly: true, isIdempotent: true
        ),
        AgentToolDefinition(
            name: "workspace_read",
            inputSchemaJSON:
                #"{"type":"object","properties":{"path":{"type":"string"},"candidatePath":{"type":"string"},"startLine":{"type":"integer"},"endLine":{"type":"integer"}},"required":["path"]}"#,
            isReadOnly: true, isIdempotent: true
        ),
        AgentToolDefinition(
            name: "workspace_write",
            inputSchemaJSON:
                #"{"type":"object","properties":{"path":{"type":"string"},"content":{"type":"string"},"oldText":{"type":"string"},"newText":{"type":"string"},"candidatePath":{"type":"string"},"expectedSha256":{"type":"string"}},"required":["path"]}"#
        ),
        AgentToolDefinition(
            name: "workspace_run",
            inputSchemaJSON:
                #"{"type":"object","properties":{"command":{"type":"string"},"candidatePath":{"type":"string"},"timeoutSeconds":{"type":"number"}},"required":["command"]}"#,
            isDestructive: true
        ),
    ]

    public static let allTools: [AgentToolDefinition] = definitions.map(\.namingItsIntent)

    public static let mcpToolNames: Set<String> = [
        "browser_tabs", "browser_open", "browser_close", "browser_focus", "browser_wait_for_sign_in",
        "browser_navigate", "browser_snapshot", "browser_read", "browser_transcript", "browser_copy", "browser_show",
        "browser_act",
        "browser_batch", "browser_screenshot", "browser_evaluate", "browser_repl", "browser_fetch", "browser_search",
        "browser_console",
        "browser_network", "browser_spaces", "computer",
        "vault_list", "vault_fill", "vault_totp", "vault_passkey", "vault_new_password",
        "memory_recall", "memory_search", "memory_read", "memory_remember", "memory_forget",
        "skills_list", "skills_show",
    ]

    public static let mcpTools: [AgentToolDefinition] = allTools.filter { mcpToolNames.contains($0.name) }

    public static let workspaceToolNames: Set<String> = [
        "workspace_create", "workspace_locate", "workspace_list", "workspace_read", "workspace_write", "workspace_run",
    ]

    public static let workspaceTools: [AgentToolDefinition] = allTools.filter { workspaceToolNames.contains($0.name) }

    public static let askMCPToolNames: Set<String> = mcpToolNames.union(workspaceToolNames)

    public static let askMCPTools: [AgentToolDefinition] = allTools.filter { askMCPToolNames.contains($0.name) }
}

// MARK: - Policy-Enforcing Tool Dispatcher

/// Single policy choke point routing all tool calls from every harness, REPL, and CLI/MCP client.
public actor AgentToolDispatcher {
    // MARK: - Static Variables

    public static let maxConcurrentBackgroundTabs = 8
    static let maxEvaluateExpressionChars = 8_192
    private static let scriptEvaluationGate = "browser_evaluate_script"
    private static let computerControlGate = "computer_control"
    private static let spaceSetupGate = "browser_spaces setup"
    private static let maxUploadBytes = 20_000_000

    private struct TextRoute: Hashable {
        let source: String
        let target: String
    }

    /// Counts the actions that wait for the person's answer.
    public final class PersonWait: Sendable {
        private let count = Mutex(0)

        public var isWaiting: Bool { count.withLock { $0 > 0 } }

        func begin() { count.withLock { $0 += 1 } }
        func end() { count.withLock { $0 -= 1 } }
    }

    private enum RichToolError: Error {
        case stopped(contentJSON: String)
    }

    // MARK: - Variables

    public let bridge: (any OhmBrowserBridge)?
    public let memoryVault: MemoryVault?
    public let spendLedger: SpendLedger
    public let artifactsDirectory: URL
    public let workspaceService: OhmWorkspaceService
    /// What Ohm tells this dispatcher's agent, or nil for the current pack.
    private let ownPack: AskPack?
    public nonisolated var pack: AskPack { ownPack ?? .current }
    public private(set) var allowedToolNames: Set<String>?
    public private(set) var attachedTabID: UUID?
    public private(set) var attachedTabIDs: Set<UUID> = []
    /// The copies this dispatcher opened that no window shows.
    public private(set) var hiddenCopyIDs: Set<UUID> = []
    /// Copies still loading, which count against the limit, and which turn's work they belong to.
    private var openingCopies = 0
    private var copyGeneration = 0
    public private(set) var drivingSessionGeneration: UInt64 = 0
    public var replEvaluator: (@Sendable (String, AgentPolicyContext) async throws -> String)?
    public private(set) var drivingSession = DrivingSession()
    public private(set) var scopeTaintGate = ScopeTaintGate()
    public private(set) var dispatchGrantGate = DispatchGrantGate()
    public let loopThreshold: Int
    /// Whether an action here waits for the person, which no deadline ends.
    public nonisolated let personWait = PersonWait()

    private var inScopeOrigins: Set<String> = []
    /// Origins the person allowed in this turn, and the sites whose signed-in text they let go to each.
    private var approvedOrigins: Set<String> = []
    private var approvedTextRoutes: Set<TextRoute> = []
    /// Hosts the person named in their own messages, never ones a page named.
    private var namedHosts: Set<String> = []
    /// What the person last asked for, or nil for an agent whose person Ohm doesn't hear, such as a command line one.
    private var personRequest: String?
    /// The person's own tabs they attached, asked for or allowed in this turn. An agent's own tabs aren't listed:
    /// the browser says which those are, since the person can take one over at any time.
    private var grantedTabIDs: Set<UUID> = []
    private var signedInText = SignedInTextLedger()
    private var credentialedOrigins: Set<String> = []
    private var lastReadOrigin: String?
    private var latestRefsByTabID: [UUID: [PageRef]] = [:]
    private var latestGenerationByTabID: [UUID: Int] = [:]
    private var latestTreeByTabID: [UUID: String] = [:]
    private var lastCallSignature: String?
    private var identicalCallStreak: Int = 0
    private var computerUse = ComputerUseSession()
    private var computerTrees = ComputerTreeMemory()
    private var onComputerStopped: (@Sendable () async -> Void)?

    // MARK: - Initializers

    public init(
        bridge: (any OhmBrowserBridge)? = nil,
        memoryVault: MemoryVault? = nil,
        spendLedger: SpendLedger = SpendLedger(),
        artifactsDirectory: URL = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ohm-artifacts", isDirectory: true),
        workspaceService: OhmWorkspaceService? = nil,
        allowedToolNames: Set<String>? = nil,
        loopThreshold: Int = 3,
        pack: AskPack? = nil
    ) {
        self.bridge = bridge
        self.memoryVault = memoryVault
        self.spendLedger = spendLedger
        self.artifactsDirectory = artifactsDirectory
        self.workspaceService = workspaceService ?? OhmWorkspaceService()
        self.allowedToolNames = allowedToolNames
        self.loopThreshold = max(2, loopThreshold)
        self.ownPack = pack
    }

    public func restrictTools(to allowed: Set<String>?) {
        if let existing = allowedToolNames, let allowed {
            allowedToolNames = existing.intersection(allowed)
        } else {
            allowedToolNames = allowed
        }
    }

    // MARK: - Actions - Driving & Scope

    public func startDriving(attachedTabs: Int = 1) {
        drivingSession.start(attachedTabs: max(0, attachedTabs))
        drivingSessionGeneration &+= 1
    }

    public func humanTakeover() {
        drivingSession.humanTakeover()
        dispatchGrantGate.revokeByStop()
    }

    public func handBack(attachedTabs: Int = 1) {
        drivingSession.handBack(attachedTabs: max(0, attachedTabs))
        drivingSessionGeneration &+= 1
    }

    public func hardwareKill() {
        drivingSession.hardwareKill()
        dispatchGrantGate.revokeByStop()
    }

    /// Ends this chat's use of other apps before its next action, until the person asks for something new.
    public func stopComputerUse() { computerUse.stop() }

    /// `action` ends the task as the person stops its use of an app.
    public func setOnComputerStopped(_ action: @escaping @Sendable () async -> Void) { onComputerStopped = action }

    /// The task is over, so nothing uses an app any more.
    public func endComputerUse() async {
        guard computerUse.isInUse else { return }
        computerUse.end()
        await bridge?.endComputerUse(chatID: computerUse.chatID)
    }

    private func stopComputerTask() async {
        computerUse.stop()
        await onComputerStopped?()
    }

    public func invalidatePendingGrantsOnMutation() {
        dispatchGrantGate.invalidateOnMutation()
    }

    /// Starts a turn. `personWords` is what the person wrote in the chat, without any page's text: the sites it names
    /// are in scope, and its text may go anywhere. Every approval of the last turn ends.
    /// `personRequest` is the last thing they asked, which alone says whether they want to see a tab, and with it the
    /// agent keeps to its own tabs and the ones they let it use.
    public func resetScopeForNewRun(
        isPrivate: Bool = false, keepOnThisMac: Bool = false, personWords: String = "", personRequest: String? = nil,
        attachedTabs: Set<UUID> = []
    ) {
        self.personRequest = personRequest
        grantedTabIDs = attachedTabs
        inScopeOrigins.removeAll()
        approvedOrigins.removeAll()
        approvedTextRoutes.removeAll()
        namedHosts = Self.hosts(namedIn: personWords)
        signedInText.begin(personWords: personWords)
        credentialedOrigins.removeAll()
        lastReadOrigin = nil
        computerUse.beginTask()
        computerTrees.beginTask()
        scopeTaintGate = ScopeTaintGate()
        let count = isPrivate ? 0 : (attachedTabIDs.isEmpty ? (attachedTabID == nil ? 0 : 1) : attachedTabIDs.count)
        scopeTaintGate.configure(attachedTabs: count, isPrivate: isPrivate, keepOnThisMac: keepOnThisMac)
    }

    public func setAttachedTabID(_ id: UUID?) {
        attachedTabID = id
        if let id {
            attachedTabIDs.insert(id)
        } else {
            attachedTabIDs.removeAll()
        }
        invalidatePendingGrantsOnMutation()
    }

    public func setAttachedTabID(_ id: UUID?, ifAuthorized: @Sendable () -> Bool) -> Bool {
        guard ifAuthorized() else { return false }
        setAttachedTabID(id)
        return true
    }

    /// Starts over with tab `id`, the one actions go to, and any others the person attached beside it.
    public func replaceAttachedTab(_ id: UUID?, with others: [UUID] = []) {
        attachedTabID = id
        attachedTabIDs = Set([id].compactMap { $0 } + others)
        inScopeOrigins.removeAll()
        invalidatePendingGrantsOnMutation()
    }

    public func setREPLEvaluator(_ evaluator: (@Sendable (String, AgentPolicyContext) async throws -> String)?) {
        replEvaluator = evaluator
    }

    public func resetLoopBreaker() {
        lastCallSignature = nil
        identicalCallStreak = 0
    }

    // MARK: - Actions - Dispatch

    private static let loopBreakerExemptTools: Set<String> = [
        "browser_snapshot", "browser_read", "browser_transcript", "browser_tabs", "browser_console", "browser_network",
        "browser_screenshot", "memory_read", "workspace_read", "vault_list",
    ]

    /// The tabs one call was let into.
    private final class ReachedTabs: Sendable {
        let ids = Mutex<Set<UUID>>([])
    }

    @TaskLocal private static var reachedTabs: ReachedTabs?

    public func dispatch(
        _ call: AgentToolCall,
        context: AgentPolicyContext = AgentPolicyContext()
    ) async -> AgentToolResult {
        do {
            if let allowedToolNames, !allowedToolNames.contains(call.name) {
                throw AgentDispatchError.unknownTool(call.name)
            }
            let args = try decodeArguments(call.argumentsJSON)

            if Self.loopBreakerExemptTools.contains(call.name) {
                resetLoopBreaker()
            } else {
                // The same call under another name for its purpose is still the same call.
                let signature = Self.callSignature(
                    name: call.name, argumentsJSON: OhmJSON.string(args.filter { $0.key != "intent" }))
                if signature == lastCallSignature {
                    identicalCallStreak += 1
                } else {
                    lastCallSignature = signature
                    identicalCallStreak = 1
                }
                if identicalCallStreak >= loopThreshold {
                    throw AgentDispatchError.loopBreakerTripped(tool: call.name, consecutiveCount: identicalCallStreak)
                }
            }

            try enforceTrustDial(toolName: call.name, mode: await context.currentPermissions().mode)
            await configureScopeTaintGate(context: context)
            try enforcePrivateSpaceReadGate(for: call.name, context: context)
            try enforceComputerUseGate(for: call.name, context: context)
            try await enforceDrivingSession(for: call.name, context: context)

            let reached = ReachedTabs()
            let outcome: Result<String, any Error>
            do {
                outcome = .success(
                    try await Self.$reachedTabs.withValue(reached) {
                        try await executeTool(name: call.name, args: args, context: context)
                    })
            } catch {
                outcome = .failure(error)
            }
            // What a call read of a page the person took out meanwhile stays here, a failed one's account included.
            for tabID in reached.ids.withLock({ $0 }) { try await refuseTakenOut(tabID) }
            return AgentToolResult(
                callID: call.id, toolName: call.name, isError: false, contentJSON: try outcome.get())
        } catch RichToolError.stopped(let payload) {
            return AgentToolResult(callID: call.id, toolName: call.name, isError: true, contentJSON: payload)
        } catch let error as AgentDispatchError where error == .humanDriving {
            var pausePayload: [String: Any] = [
                "kind": "human_takeover",
                "error": "humanDriving",
                "paused": true,
                "attachedTabs": drivingSession.attachedTabCount,
                "nextStep": "Finish the interaction in the tab, then press Resume or focus the tab to resume.",
                "resumeVia": "handBack",
            ]
            if let tabID = attachedTabID {
                pausePayload["tabID"] = tabID.uuidString
                if let bridge {
                    let urlString = await resolveTabURLString(tabID: tabID, bridge: bridge)
                    if !urlString.isEmpty { pausePayload["url"] = urlString }
                }
            }
            return AgentToolResult(
                callID: call.id, toolName: call.name, isError: true, contentJSON: encodeJSON(pausePayload))
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            return AgentToolResult(
                callID: call.id, toolName: call.name, isError: true, contentJSON: encodeJSON(["error": message]))
        }
    }

    private func executeTool(name: String, args: [String: Any], context: AgentPolicyContext) async throws -> String {
        switch name {
        case "browser_tabs":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            return try encodeCodable(await bridge.listTabs(includePrivate: false).filter { !$0.isPrivate })

        case "browser_spaces":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            guard args.contains(where: { $0.key != "intent" }) else {
                return try encodeCodable(await bridge.listSpaces())
            }
            return try await executeSpaceSetup(args: args, bridge: bridge, context: context)

        case "browser_search":
            return try await executeSearch(args: args, context: context)

        case "browser_fetch":
            return try await executeFetch(args: args, context: context)

        case "browser_open":
            return try await executeOpen(args: args, context: context)

        case "browser_close":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge, uses: context)
            let ok = await bridge.closeTab(id: tabID)
            if ok { forgetClosedTab(tabID) }
            return encodeJSON(["ok": ok, "tabID": tabID.uuidString])

        case "browser_focus":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge, uses: context)
            guard mayShow() else {
                throw AgentDispatchError.blockedByPolicy(
                    "The user didn't ask to see this tab, so it stays where it is. Go on in the background: clicks, typing, focus, timers and screenshots all work there."
                )
            }
            let ok = await bridge.focusTab(id: tabID)
            if ok { attachedTabID = tabID }
            return encodeJSON(["ok": ok, "tabID": tabID.uuidString])

        case "browser_wait_for_sign_in":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge, uses: context)
            return try await waitForSignIn(tabID: tabID, bridge: bridge, context: context)

        case "browser_navigate":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge, uses: context)
            let action = ((args["action"] as? String) ?? "goto").lowercased()
            if action == "reload",
                let rawEngine = (args["engine"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased(),
                !rawEngine.isEmpty
            {
                let compatibility: Bool
                switch rawEngine {
                case "compatibility": compatibility = true
                case "default": compatibility = false
                default:
                    throw AgentDispatchError.invalidArguments(
                        "browser_navigate reload engine must be 'compatibility' or 'default'")
                }
                let ok = await bridge.switchEngine(tabID: tabID, compatibility: compatibility)
                invalidatePendingGrantsOnMutation()
                let engineName = compatibility ? "compatibility" : "default"
                if ok, let updated = await bridge.listTabs(includePrivate: false).first(where: { $0.id == tabID }) {
                    return encodeJSON([
                        "ok": true,
                        "tabID": updated.id.uuidString,
                        "title": updated.title,
                        "url": updated.urlString,
                        "engine": engineName,
                    ])
                }
                return encodeJSON(["ok": ok, "tabID": tabID.uuidString, "engine": engineName])
            }
            let targetURL: URL?
            if action == "goto" {
                guard let raw = args["url"] as? String, let url = URL(string: raw) else {
                    throw AgentDispatchError.invalidArguments("browser_navigate goto requires a valid 'url'")
                }
                try await authorizeOpening(url, toolName: "browser_navigate", context: context)
                targetURL = url
            } else {
                targetURL = nil
            }
            let result = try await bridge.navigate(tabID: tabID, action: action, url: targetURL)
            invalidatePendingGrantsOnMutation()
            return try encodeCodable(result)

        case "browser_snapshot":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            let snap = try await captureAndRecordSnapshot(
                tabID: tabID,
                interactiveOnly: (args["interactiveOnly"] as? Bool) ?? true,
                showHidden: (args["showHidden"] as? Bool) ?? false,
                selector: args["selector"] as? String,
                rootRef: args["ref"] as? String,
                bridge: bridge,
                context: context
            )
            return try encodeCodable(snap)

        case "browser_read":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let options = Self.readOptions(args)
            if let rawIDs = args["tabIDs"] as? [String], !rawIDs.isEmpty {
                let capped = Array(rawIDs.prefix(Self.maxConcurrentBackgroundTabs))
                var outputs: [[String: Any]] = []
                for rawID in capped {
                    guard let parsed = UUID(uuidString: rawID) else {
                        outputs.append(["tabID": rawID, "error": "Invalid tabID"])
                        continue
                    }
                    do {
                        let authorized = try await resolveAndAuthorizeTabID(
                            from: ["tabID": parsed.uuidString], bridge: bridge)
                        let page = try await bridge.readPage(tabID: authorized, options: options)
                        recordPageRead(page)
                        var output = OhmJSON.object(page) as? [String: Any] ?? [:]
                        output["tabID"] = authorized.uuidString
                        output["cite"] = citation(of: page.url, tabID: authorized, as: Self.passageCitation)
                        outputs.append(output)
                    } catch {
                        outputs.append(["tabID": rawID, "error": "\(error)"])
                    }
                }
                return encodeJSON(["pages": outputs])
            }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            let page = try await bridge.readPage(tabID: tabID, options: options)
            recordPageRead(page)
            var output = OhmJSON.object(page) as? [String: Any] ?? [:]
            output["cite"] = citation(of: page.url, tabID: tabID, as: Self.passageCitation)
            return encodeJSON(output)

        case "browser_transcript":
            return try await executeTranscript(args: args)

        case "browser_copy":
            return try await executeCopy(args: args, context: context)

        case "browser_show":
            return try await executeShow(args: args, context: context)

        case "browser_act":
            return try await executeAct(args: args, context: context)

        case "browser_batch":
            return try await executeBatch(args: args, context: context)

        case "browser_screenshot":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            let annotated = (args["annotated"] as? Bool) ?? false
            let requested =
                ((args["format"] as? String)?.lowercased()).flatMap {
                    $0 == "jpg" ? .jpeg : ScreenshotFormat(rawValue: $0)
                } ?? .png
            let rawData = try await bridge.screenshot(
                tabID: tabID, annotated: annotated, fullPage: (args["fullPage"] as? Bool) ?? false)
            let image = await ScreenshotScaler.encode(rawData, format: requested)
            let tabURL = await resolveTabURLString(tabID: tabID, bridge: bridge)
            recordReadOrigin(Self.strictCanonicalOrigin(forURLString: tabURL))
            return encodeJSON([
                "tabID": tabID.uuidString,
                "byteCount": image.data.count,
                "mimeType": image.format.mimeType,
                image.format == .jpeg ? "base64JPEG" : "base64PNG": image.data.base64EncodedString(),
            ])

        case "browser_evaluate":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let isPreset = args["query"] != nil
            let tabID = try await resolveAndAuthorizeTabID(
                from: args, bridge: bridge, uses: isPreset ? nil : context)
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
                        "browser_evaluate needs `expression` or a `query` preset: title, url, selection, headings, status_text, visible_text, links_count"
                    )
                }
                guard expression.count <= Self.maxEvaluateExpressionChars else {
                    throw AgentDispatchError.invalidArguments(
                        "Expression exceeds \(Self.maxEvaluateExpressionChars) chars")
                }
                let world = ((args["world"] as? String) ?? "agent").lowercased()
                guard world == "agent" || world == "page" else {
                    throw AgentDispatchError.invalidArguments("`world` must be agent or page")
                }
                guard let parsedTabURL = URL(string: tabURL),
                    let approvedOrigin = ProbeScript.originString(for: parsedTabURL),
                    approvedOrigin != "null"
                else {
                    throw AgentDispatchError.invalidArguments(
                        "Cannot run custom JavaScript on a page without a verifiable origin.")
                }
                try await authorizeScriptEvaluation(
                    expression, tabID: tabID, tabURL: tabURL, bridge: bridge, context: context)
                try await checkStillAllowed(name, context: context)
                output = try await bridge.evaluateScript(
                    tabID: tabID,
                    expression: expression,
                    inPageWorld: world == "page",
                    expectedOrigin: approvedOrigin.lowercased()
                )
                payload["world"] = world
                invalidatePendingGrantsOnMutation()
            }
            let tabOrigin = Self.strictCanonicalOrigin(forURLString: tabURL)
            recordReadOrigin(tabOrigin)
            let safeOutput = SecretRedactor.redact(output)
            if Self.isCredentialedContent(urlString: tabURL, title: "", body: "\(presetName ?? "") \(safeOutput)") {
                markCredentialed(origin: tabOrigin)
            }
            recordSignedInText(safeOutput, url: tabURL, origin: tabOrigin, links: [], isSensitive: false)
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
            let entries = try await bridge.consoleEntries(
                tabID: tabID, level: level, limit: limit, clear: (args["clear"] as? Bool) ?? false
            )
            .filter { level == nil || $0.level == level }
            .suffix(limit)
            .map { entry in
                AgentConsoleEntry(
                    level: entry.level,
                    message: Self.redactTelemetry(entry.message),
                    source: entry.source.map(Self.redactTelemetry),
                    timestampMs: entry.timestampMs
                )
            }
            let tabURL = await resolveTabURLString(tabID: tabID, bridge: bridge)
            recordReadOrigin(Self.strictCanonicalOrigin(forURLString: tabURL))
            return encodeJSON([
                "tabID": tabID.uuidString, "count": entries.count, "entries": OhmJSON.object(Array(entries)),
            ])

        case "browser_network":
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            let statusMin = Self.intArg(args["statusMin"] ?? args["status"])
            let urlContains = (args["urlContains"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let limit = Self.listLimit(args["limit"])
            let entries = try await bridge.networkEntries(
                tabID: tabID, statusMin: statusMin, urlContains: nil,
                limit: urlContains == nil ? limit : 500,
                clear: (args["clear"] as? Bool) ?? false
            )
            .map { entry in
                AgentNetworkEntry(
                    method: entry.method,
                    url: Self.redactTelemetry(entry.url),
                    status: entry.status,
                    resourceType: entry.resourceType,
                    mimeType: entry.mimeType,
                    durationMs: entry.durationMs,
                    transferSize: entry.transferSize,
                    errorText: entry.errorText.map(Self.redactTelemetry),
                    timestampMs: entry.timestampMs
                )
            }
            .filter { entry in
                let statusOK = statusMin.map { min in entry.errorText != nil || (entry.status ?? 0) >= min } ?? true
                return statusOK && (urlContains.map { entry.url.localizedCaseInsensitiveContains($0) } ?? true)
            }
            .suffix(limit)
            let tabURL = await resolveTabURLString(tabID: tabID, bridge: bridge)
            recordReadOrigin(Self.strictCanonicalOrigin(forURLString: tabURL))
            return encodeJSON([
                "tabID": tabID.uuidString, "count": entries.count, "entries": OhmJSON.object(Array(entries)),
            ])

        case "browser_repl":
            guard let replEvaluator else { throw AgentDispatchError.replUnavailable }
            guard let code = args["code"] as? String else {
                throw AgentDispatchError.invalidArguments("Missing 'code'")
            }
            return try await replEvaluator(code, context)

        case "computer":
            return try await runComputerAction(args: args, context: context)

        case "memory_recall":
            return try await executeMemoryRecall(args: args, context: context)

        case "memory_search":
            return try await executeMemorySearch(args: args, context: context)

        case "memory_read":
            return try await executeMemoryRead(args: args, context: context)

        case "memory_remember":
            return try await executeMemoryRemember(args: args, context: context)

        case "memory_forget":
            return try await executeMemoryForget(args: args, context: context)

        case "skills_list":
            return try encodeCodable(SkillsCatalog.list(in: pack))

        case "skills_show":
            guard let skillName = args["name"] as? String else {
                throw AgentDispatchError.invalidArguments("Missing 'name'")
            }
            guard let skill = SkillsCatalog.show(name: skillName, in: pack) else {
                throw AgentDispatchError.invalidArguments("Unknown skill: \(skillName)")
            }
            return try encodeCodable(skill)

        case "workspace_create":
            guard let folderName = args["name"] as? String else {
                throw AgentDispatchError.invalidArguments("Missing 'name'")
            }
            return try encodeCodable(await workspaceService.create(name: folderName, context: context))

        case "workspace_locate":
            return try encodeCodable(
                try await workspaceService.locate(
                    query: args["query"] as? String, explicitPath: args["explicitPath"] as? String,
                    gitRemote: args["gitRemote"] as? String, branch: args["branch"] as? String,
                    filename: args["filename"] as? String,
                    chooseFolderIfMissing: args["chooseFolderIfMissing"] as? Bool ?? false, context: context))

        case "workspace_list":
            return try encodeCodable(
                try await workspaceService.list(
                    path: args["path"] as? String, candidatePath: args["candidatePath"] as? String,
                    maxEntries: Self.intArg(args["maxEntries"])))

        case "workspace_read":
            guard let path = args["path"] as? String else {
                throw AgentDispatchError.invalidArguments("Missing 'path'")
            }
            let file = try await workspaceService.read(
                path: path, candidatePath: args["candidatePath"] as? String,
                startLine: Self.intArg(args["startLine"]), endLine: Self.intArg(args["endLine"]))
            scopeTaintGate.markReadCredentialed()
            return try encodeCodable(file)

        case "workspace_write":
            guard let path = args["path"] as? String else {
                throw AgentDispatchError.invalidArguments("Missing 'path'")
            }
            return try encodeCodable(
                try await workspaceService.write(
                    path: path, content: args["content"] as? String, oldText: args["oldText"] as? String,
                    newText: args["newText"] as? String, candidatePath: args["candidatePath"] as? String,
                    expectedSha256: args["expectedSha256"] as? String, context: context))

        case "workspace_run":
            guard let command = args["command"] as? String else {
                throw AgentDispatchError.invalidArguments("Missing 'command'")
            }
            return try encodeCodable(
                try await workspaceService.run(
                    command: command, candidatePath: args["candidatePath"] as? String,
                    timeoutSeconds: Self.doubleArg(args["timeoutSeconds"]), context: context))

        case "vault_list":
            guard !context.isPrivateSpace else { throw OhmVaultError.privateSpaceBlocked }
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let origin = (args["origin"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let items = try await bridge.vaultList(origin: (origin?.isEmpty == false) ? origin : nil)
            return try encodeCodable(items)

        case "vault_fill":
            guard !context.isPrivateSpace else { throw OhmVaultError.privateSpaceBlocked }
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge, uses: context)
            let credentialID = try await vaultCredentialID(from: args, for: .password, tabID: tabID, bridge: bridge)
            let result = try await bridge.vaultFill(tabID: tabID, credentialID: credentialID)
            await finishVaultUse(
                .password, site: result.site, account: result.account, tabID: tabID, bridge: bridge, context: context)
            return try encodeCodable(result)

        case "vault_totp":
            guard !context.isPrivateSpace else { throw OhmVaultError.privateSpaceBlocked }
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge, uses: context)
            let credentialID = try await vaultCredentialID(from: args, for: .code, tabID: tabID, bridge: bridge)
            let result = try await bridge.vaultTOTP(tabID: tabID, credentialID: credentialID)
            await finishVaultUse(
                .code, site: result.site, account: result.account, tabID: tabID, bridge: bridge, context: context)
            return try encodeCodable(result)

        case "vault_passkey":
            guard !context.isPrivateSpace else { throw OhmVaultError.privateSpaceBlocked }
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge, uses: context)
            let credentialID = try await vaultCredentialID(from: args, for: .passkey, tabID: tabID, bridge: bridge)
            let result = try await bridge.vaultPasskey(tabID: tabID, credentialID: credentialID)
            await finishVaultUse(
                .passkey, site: result.rpId, account: result.account, tabID: tabID, bridge: bridge, context: context)
            return try encodeCodable(result)

        case "vault_new_password":
            guard !context.isPrivateSpace else { throw OhmVaultError.privateSpaceBlocked }
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge, uses: context)
            let result = try await bridge.vaultNewPassword(tabID: tabID, account: args["account"] as? String)
            await finishVaultUse(
                .newPassword, site: result.site, account: result.account, tabID: tabID, bridge: bridge,
                context: context)
            return try encodeCodable(result)

        default:
            throw AgentDispatchError.unknownTool(name)
        }
    }

    // MARK: - Vault

    /// The saved sign-in a call names, or the one its account, or the tab's site alone, leads to.
    private func vaultCredentialID(
        from args: [String: Any], for kind: VaultUse.Kind, tabID: UUID, bridge: any OhmBrowserBridge
    ) async throws -> UUID {
        guard let raw = (args["credentialID"] as? String) ?? (args["credential"] as? String), !raw.isEmpty else {
            return try await bridge.vaultCredential(tabID: tabID, account: args["account"] as? String, kind: kind)
        }
        guard let id = UUID(uuidString: raw) else {
            throw AgentDispatchError.invalidArguments("`credentialID` must be a UUID from vault_list")
        }
        return id
    }

    /// Remembers that the tab's site now holds a sign-in, and says in the chat which one was used.
    private func finishVaultUse(
        _ kind: VaultUse.Kind, site: String?, account: String?, tabID: UUID, bridge: any OhmBrowserBridge,
        context: AgentPolicyContext
    ) async {
        let tabURL = await resolveTabURLString(tabID: tabID, bridge: bridge)
        markCredentialed(origin: Self.strictCanonicalOrigin(forURLString: tabURL))
        invalidatePendingGrantsOnMutation()
        if let site { await context.onVaultUsed?(VaultUse(kind: kind, site: site, account: account ?? "")) }
    }

    // MARK: - Browser Tool Implementations

    private func executeSearch(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let queries: [String]
        if let list = args["queries"] as? [String], !list.isEmpty {
            queries = list
        } else if let single = args["query"] as? String, !single.isEmpty {
            queries = [single]
        } else {
            throw AgentDispatchError.invalidArguments("browser_search requires 'query' or non-empty 'queries'")
        }
        try await authorizeOutboundSearch(queries, context: context)
        let limit = min(max(Self.intArg(args["limit"]) ?? 8, 1), 25)
        let fetchTop = min(max(Self.intArg(args["fetchTop"]) ?? (queries.count > 1 ? 2 : 3), 0), 10)
        let grep = (args["grep"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let maxChars = min(max(Self.intArg(args["maxChars"]) ?? (fetchTop > 1 ? 3_800 : 10_000), 1), 100_000)
        var responses = await BrowserFetchService.searchMany(
            queries: queries, limit: limit, fetchTop: fetchTop, grep: grep, maxChars: maxChars)
        if let bridge, !context.isPrivateSpace, await context.currentPermissions().mode != .look {
            for rIdx in responses.indices {
                guard var fetched = responses[rIdx].fetched else { continue }
                let blocked = fetched.enumerated().compactMap { idx, page -> (Int, String)? in
                    (page.needsBrowserFallback == true || [403, 429, 503].contains(page.status)) ? (idx, page.url) : nil
                }
                if !blocked.isEmpty {
                    let recovered = await recoverBlockedPages(
                        blocked, bridge: bridge, context: context, maxChars: maxChars, maxLinks: 12,
                        allowedOrigins: await redirectOrigins(context: context))
                    for (idx, fixed, isCredentialed) in recovered {
                        if isCredentialed {
                            markCredentialed(
                                origin: fixed.flatMap { Self.strictCanonicalOrigin(forURLString: $0.finalURL) })
                        }
                        if let fixed { fetched[idx] = fixed }
                    }
                    let orig = responses[rIdx]
                    responses[rIdx] = BrowserFetchService.SearchResponse(
                        query: orig.query, hits: orig.hits, fetched: fetched, error: orig.error)
                }
            }
        }
        scopeTaintGate.markReadUntrusted()
        if !context.isPrivateSpace && !scopeTaintGate.readCredentialed {
            for resp in responses {
                for hit in resp.hits {
                    if let u = URL(string: hit.url), let origin = Self.canonicalOrigin(for: u) {
                        inScopeOrigins.insert(origin)
                    }
                }
            }
        }
        return args["queries"] != nil ? try encodeCodable(responses) : try encodeCodable(responses[0])
    }

    private func executeFetch(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let rawURLs: [String]
        if let list = args["urls"] as? [String], !list.isEmpty {
            rawURLs = list
        } else if let single = args["url"] as? String, !single.isEmpty {
            rawURLs = [single]
        } else {
            throw AgentDispatchError.invalidArguments("browser_fetch requires 'url' or non-empty 'urls'")
        }
        for raw in rawURLs {
            if let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)) {
                try await authorizeOutboundURL(url, toolName: "browser_fetch", context: context)
            }
        }
        let isBatch = rawURLs.count > 1
        let maxChars = min(max(Self.intArg(args["maxChars"]) ?? (isBatch ? 4_500 : 12_000), 1), 100_000)
        let maxLinks = min(max(Self.intArg(args["maxLinks"]) ?? (isBatch ? 12 : 40), 0), 200)
        let grepPattern = (args["grep"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowedOrigins = await redirectOrigins(context: context)
        var pages = await BrowserFetchService.fetchMany(
            urls: rawURLs, maxChars: maxChars, maxLinks: maxLinks, grep: grepPattern,
            allowedOrigins: allowedOrigins)
        if let bridge, !context.isPrivateSpace, await context.currentPermissions().mode != .look {
            let blocked = pages.enumerated().compactMap { idx, page -> (Int, String)? in
                (page.needsBrowserFallback == true || [403, 429, 503].contains(page.status)) ? (idx, page.url) : nil
            }
            if !blocked.isEmpty {
                let recovered = await recoverBlockedPages(
                    blocked, bridge: bridge, context: context, maxChars: max(maxChars, 18_000), maxLinks: maxLinks,
                    allowedOrigins: allowedOrigins)
                for (idx, fixed, isCredentialed) in recovered {
                    if isCredentialed {
                        markCredentialed(
                            origin: fixed.flatMap { Self.strictCanonicalOrigin(forURLString: $0.finalURL) })
                    }
                    if let fixed { pages[idx] = fixed }
                }
            }
        }
        scopeTaintGate.markReadUntrusted()
        if !context.isPrivateSpace && !scopeTaintGate.readCredentialed {
            for p in pages {
                if let u = URL(string: p.finalURL), let origin = Self.canonicalOrigin(for: u) {
                    inScopeOrigins.insert(origin)
                }
            }
        }
        return args["urls"] != nil ? try encodeCodable(pages) : try encodeCodable(pages[0])
    }

    private func recoverBlockedPages(
        _ blocked: [(Int, String)],
        bridge: any OhmBrowserBridge,
        context: AgentPolicyContext,
        maxChars: Int,
        maxLinks: Int,
        allowedOrigins: Set<String>?
    ) async -> [(Int, BrowserFetchService.FetchedPage?, Bool)] {
        guard await context.currentPermissions().mode != .look, !context.isPrivateSpace else { return [] }
        let normalizedAllowed = allowedOrigins.map { Set($0.map { $0.lowercased() }) }
        let allowed = blocked.filter { _, rawURL in
            // Opened with the person's sign-ins, such an address would place an order.
            guard let url = URL(string: rawURL), !AgentPaymentCheck.pays(opening: url) else { return false }
            if let normalizedAllowed {
                guard let origin = Self.canonicalOrigin(for: url)?.lowercased(),
                    normalizedAllowed.contains(origin)
                else {
                    return false
                }
            }
            return true
        }
        guard !allowed.isEmpty else { return [] }
        let safeMaxChars = max(0, maxChars)
        let safeMaxLinks = max(0, maxLinks)
        return await allowed.concurrentMap { item -> (Int, BrowserFetchService.FetchedPage?, Bool) in
            let (idx, rawURL) = item
            guard let url = URL(string: rawURL) else { return (idx, nil, false) }
            do {
                let tab = try await Self.openUnseen(url, bridge: bridge)
                defer { Task { _ = await bridge.closeTab(id: tab.id) } }
                let read = try await bridge.readPage(tabID: tab.id)
                let finalURLString: String
                if let normalizedAllowed {
                    guard !read.url.isEmpty,
                        let finalURL = URL(string: read.url),
                        let finalOrigin = Self.canonicalOrigin(for: finalURL)?.lowercased(),
                        normalizedAllowed.contains(finalOrigin)
                    else {
                        return (idx, nil, false)
                    }
                    finalURLString = read.url
                } else {
                    finalURLString = read.url.isEmpty ? rawURL : read.url
                }
                let joined = read.paragraphs.joined(separator: "\n")
                let isCredentialed = Self.isCredentialedContent(
                    urlString: finalURLString, title: read.title, body: joined)
                let capped = joined.count > safeMaxChars ? String(joined.prefix(safeMaxChars)) + "…" : joined
                if !capped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return (
                        idx,
                        BrowserFetchService.FetchedPage(
                            url: rawURL, finalURL: finalURLString,
                            status: 200, contentType: "text/html (browser-fallback)",
                            title: read.title, text: capped,
                            links: Array(read.links.prefix(safeMaxLinks)),
                            truncated: joined.count > safeMaxChars, error: nil
                        ),
                        isCredentialed
                    )
                }
            } catch {}
            return (idx, nil, false)
        }
    }

    /// A page only the agent needs, out of the person's tab list where the browser can keep one there.
    private static func openUnseen(_ url: URL, bridge: any OhmBrowserBridge) async throws -> AgentTabSummary {
        do {
            return try await bridge.openHiddenCopy(of: url, like: nil)
        } catch BrowserBridgeError.unsupportedAction {
            return try await bridge.openBackgroundTab(url: url)
        }
    }

    private func executeOpen(args: [String: Any], context: AgentPolicyContext) async throws -> String {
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
        let capped = Array(rawURLs.prefix(12))
        var results = [String](repeating: "", count: capped.count)
        var validIndices: [Int] = []
        for (idx, raw) in capped.enumerated() {
            if URL(string: raw) != nil {
                validIndices.append(idx)
            } else {
                results[idx] = encodeJSON([
                    "url": raw, "error": "\(AgentDispatchError.invalidArguments("Invalid or missing 'url'"))",
                ])
            }
        }
        let firstWave = Array(validIndices.prefix(Self.maxConcurrentBackgroundTabs))
        if !firstWave.isEmpty {
            let opened = await firstWave.concurrentMap { idx -> (Int, String) in
                let rawURL = capped[idx]
                do {
                    return (
                        idx,
                        try await self.openTab(
                            rawURL: rawURL, background: true, returnSnapshot: returnSnapshot,
                            returnRead: returnRead, bridge: bridge, context: context)
                    )
                } catch {
                    return (idx, self.encodeJSON(["url": rawURL, "error": "\(error)"]))
                }
            }
            for (idx, json) in opened { results[idx] = json }
        }
        for idx in validIndices.dropFirst(Self.maxConcurrentBackgroundTabs) {
            results[idx] = encodeJSON([
                "url": capped[idx], "skipped": true,
                "error": "Skipped: max \(Self.maxConcurrentBackgroundTabs) background tabs per call",
            ])
        }
        return "[" + results.joined(separator: ",") + "]"
    }

    // MARK: - Reading, Copies & Showing

    private static let passageCitation = ":~:text=first%20few%20words"

    private static func readOptions(_ args: [String: Any]) -> AgentPageReadOptions {
        var options = AgentPageReadOptions()
        options.offset = max(0, intArg(args["offset"]) ?? 0)
        options.maxChars = intArg(args["maxChars"])
        options.includesHidden = (args["hidden"] as? Bool) ?? false
        options.fromTop = (args["fromTop"] as? Bool) ?? false
        return options
    }

    /// How to link a place in a page this turn read, as a Markdown example: a bare `#…` for the turn's own tab, the
    /// page's address for any other.
    private func citation(of address: String, tabID: UUID, as place: String) -> String {
        let page = tabID == attachedTabID ? "" : String(address.split(separator: "#").first ?? "")
        return "[words](\(page)#\(place))"
    }

    private func executeTranscript(args: [String: Any]) async throws -> String {
        guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
        let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
        let language = (args["language"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(35)) }
        let transcript = try await bridge.transcript(
            tabID: tabID, language: language, offset: max(0, Self.intArg(args["offset"]) ?? 0),
            maxChars: min(max(Self.intArg(args["maxChars"]) ?? 24_000, 1_000), 60_000))
        recordPageRead(
            AgentPageReadResult(
                title: transcript.title, url: transcript.url, paragraphs: transcript.cues.map(\.text), links: []))
        var output = OhmJSON.object(transcript) as? [String: Any] ?? [:]
        output["cues"] = transcript.cues.map { ["at": Int($0.at), "text": SecretRedactor.redact($0.text)] }
        output["cite"] = citation(of: transcript.url, tabID: tabID, as: "t=SECONDS")
        if transcript.cues.isEmpty {
            output["note"] =
                transcript.duration == nil && transcript.tracks.isEmpty
                ? "The page has no media with captions to read."
                : "The page hands out no caption text here. If the site shows a transcript of its own, open it in a `browser_copy` and read it there, leaving the person's tab alone."
        }
        return encodeJSON(output)
    }

    private func executeCopy(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
        let source: UUID?
        let address: String
        if let raw = args["url"] as? String, !raw.isEmpty {
            source = Self.rawTabID(args) == nil ? nil : try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            address = raw
        } else {
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            source = tabID
            address = await resolveTabURLString(tabID: tabID, bridge: bridge)
        }
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https"
        else { throw AgentDispatchError.invalidArguments("browser_copy needs an http or https page") }
        // Loading such a page again can itself do something: pay twice, or use up a one-time sign-in.
        guard !Self.isSensitiveURL(url) else {
            throw AgentDispatchError.invalidArguments(
                "This page isn't copied, because loading a payment or sign-in page again can have effects. Read the open tab instead."
            )
        }
        try await authorizeOpening(url, toolName: "browser_copy", context: context)
        // Calls run side by side, so a copy holds its place from before it loads.
        guard hiddenCopyIDs.count + openingCopies < Self.maxConcurrentBackgroundTabs else {
            throw AgentDispatchError.invalidArguments("Close a hidden copy with browser_close before opening another")
        }
        let generation = copyGeneration
        openingCopies += 1
        let copy: AgentTabSummary
        do {
            copy = try await bridge.openHiddenCopy(of: url, like: source ?? attachedTabID)
            openingCopies -= 1
        } catch {
            openingCopies -= 1
            throw error
        }
        // The work that asked for it ended while it loaded.
        guard generation == copyGeneration else {
            _ = await bridge.closeTab(id: copy.id)
            throw AgentDispatchError.sessionStopped
        }
        hiddenCopyIDs.insert(copy.id)
        // Only the turn's own tab stays the default; the copy answers to its ID.
        if attachedTabID == nil, attachedTabIDs.isEmpty { attachedTabID = await bridge.activeTabID() }
        if let attachedTabID { attachedTabIDs.insert(attachedTabID) }
        attachedTabIDs.insert(copy.id)
        if !scopeTaintGate.readCredentialed, let origin = Self.canonicalOrigin(for: url) {
            inScopeOrigins.insert(origin)
        }
        return try await describeOpened(
            copy, returnSnapshot: (args["returnSnapshot"] as? Bool) ?? true,
            returnRead: (args["returnRead"] as? Bool) ?? false, bridge: bridge, context: context)
    }

    private func executeShow(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
        let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge, uses: context)
        let target: AgentShowTarget
        if let raw = args["ref"] as? String, !raw.isEmpty {
            target = .ref(latestRefsByTabID[tabID]?.first { Self.refMatches($0, target: raw) }?.raw ?? raw)
        } else if let edge = args["to"] as? String {
            guard edge == "top" || edge == "bottom" else {
                throw AgentDispatchError.invalidArguments("`to` must be top or bottom")
            }
            target = edge == "top" ? .top : .bottom
        } else if let raw = args["place"] as? String, !raw.isEmpty {
            let page = URL(string: await resolveTabURLString(tabID: tabID, bridge: bridge))
            guard let link = URL(string: raw), let reference = PageReference(link: link, in: page) else {
                throw AgentDispatchError.invalidArguments(
                    "`place` must look like #t=1501, #:~:text=first%20words or #element-id")
            }
            guard page.map(reference.isPage) == true else {
                throw AgentDispatchError.invalidArguments(
                    "`place` is on another page. browser_show moves within the tab's page; browser_navigate changes it."
                )
            }
            target = .place(reference.place)
        } else {
            throw AgentDispatchError.invalidArguments("browser_show needs `place`, `ref` or `to`")
        }
        let outcome = try await bridge.show(target, tabID: tabID)
        return encodeJSON(["ok": outcome == .shown, "outcome": outcome.rawValue, "tabID": tabID.uuidString])
    }

    private func executeAct(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
        let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge, uses: context)
        guard let ref = args["ref"] as? String, !ref.isEmpty,
            let rawAction = args["action"] as? String, !rawAction.isEmpty
        else {
            throw AgentDispatchError.invalidArguments("Missing 'ref' or 'action'")
        }
        let text = try await resolveActionText(
            rawAction: rawAction, args: args, tabID: tabID, bridge: bridge, context: context)
        let returnSnapshot = (args["returnSnapshot"] as? Bool) ?? true
        let previousURL = await resolveTabURLString(tabID: tabID, bridge: bridge)
        let result = try await performValidatedAction(
            toolName: "browser_act", tabID: tabID, ref: ref, rawAction: rawAction,
            text: text, clearFirstOverride: args["clearFirst"] as? Bool, bridge: bridge, context: context)
        if returnSnapshot, result.ok, !context.isPrivateSpace {
            let lowerAction = rawAction.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            await settleAfterAction(
                mayNavigate: lowerAction == "click" || lowerAction == "press" || lowerAction == "submit",
                tabID: tabID, bridge: bridge)
            if let snap = try? await captureAndRecordSnapshot(tabID: tabID, bridge: bridge, context: context) {
                let navigated = !previousURL.isEmpty && snap.url != previousURL
                return encodeJSON([
                    "ok": result.ok, "ref": result.ref, "action": result.action, "detail": result.detail,
                    "url": snap.url, "title": snap.title, "generation": snap.generation,
                    "diff": snap.diff,
                    "tree": Self.compactSnapshotTree(
                        snap.tree, maxChars: (navigated || snap.diff.isEmpty) ? 4000 : 2000),
                    "refsCount": snap.refsCount,
                ])
            }
        }
        return try encodeCodable(result)
    }

    private func executeBatch(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
        let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge, uses: context)
        guard let rawActions = args["actions"] as? [[String: Any]], !rawActions.isEmpty else {
            throw AgentDispatchError.invalidArguments("Missing or empty 'actions' array")
        }
        guard rawActions.count <= 24 else {
            throw AgentDispatchError.invalidArguments(
                "browser_batch supports at most 24 actions per call (got \(rawActions.count))")
        }
        let previousURL = await resolveTabURLString(tabID: tabID, bridge: bridge)
        var results: [[String: Any]] = []
        var completedCount = 0
        var stopErrorMessage: String?
        var ranInteractiveTrigger = false

        for (index, step) in rawActions.enumerated() {
            do {
                try Task.checkCancellation()
                try enforceTrustDial(toolName: "browser_act", mode: await context.currentPermissions().mode)
                await configureScopeTaintGate(context: context)
                try await enforceDrivingSession(for: "browser_act", context: context)
                guard let ref = step["ref"] as? String, !ref.isEmpty,
                    let rawAction = step["action"] as? String, !rawAction.isEmpty
                else {
                    throw AgentDispatchError.invalidArguments("Missing 'ref' or 'action' at batch step \(index)")
                }
                let text = try await resolveActionText(
                    rawAction: rawAction, args: step, tabID: tabID, bridge: bridge, context: context)
                let stepResult = try await performValidatedAction(
                    toolName: "browser_batch", tabID: tabID, ref: ref, rawAction: rawAction,
                    text: text, clearFirstOverride: step["clearFirst"] as? Bool, bridge: bridge, context: context)
                let lowerStep = rawAction.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if lowerStep == "click" || lowerStep == "press" || lowerStep == "submit" {
                    ranInteractiveTrigger = true
                }
                results.append([
                    "index": index, "ok": stepResult.ok, "ref": stepResult.ref, "action": stepResult.action,
                    "detail": stepResult.detail,
                ])
                if !stepResult.ok {
                    stopErrorMessage =
                        stepResult.detail.isEmpty ? "Action failed at batch step \(index)" : stepResult.detail
                    break
                }
                completedCount += 1
            } catch {
                stopErrorMessage = "\(error)"
                break
            }
        }

        var finalSnap: AgentSnapshotResult?
        // A stopped turn leaves its page alone.
        if !context.isPrivateSpace, !Task.isCancelled {
            if completedCount > 0 {
                await settleAfterAction(mayNavigate: ranInteractiveTrigger, tabID: tabID, bridge: bridge)
            }
            finalSnap = try? await captureAndRecordSnapshot(tabID: tabID, bridge: bridge, context: context)
        }
        let navigated = finalSnap.map { !previousURL.isEmpty && $0.url != previousURL } ?? false
        var payload: [String: Any] = [
            "ok": stopErrorMessage == nil,
            "completedCount": completedCount,
            "totalCount": rawActions.count,
            "results": results,
            "diff": finalSnap?.diff ?? "",
            "tree": finalSnap.map {
                Self.compactSnapshotTree($0.tree, maxChars: (navigated || ($0.diff.isEmpty)) ? 4000 : 2000)
            } ?? "",
            "url": finalSnap?.url ?? previousURL,
            "title": finalSnap?.title ?? "",
            "refsCount": finalSnap?.refsCount ?? 0,
        ]
        if let stopErrorMessage {
            payload["error"] = stopErrorMessage
            throw RichToolError.stopped(contentJSON: encodeJSON(payload))
        }
        return encodeJSON(payload)
    }

    // MARK: - Memory Tool Implementations

    private func executeMemoryRecall(args: [String: Any], context: AgentPolicyContext) async throws -> String {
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
    }

    private func executeMemorySearch(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let access = context.effectiveMemoryAccess
        guard !access.isPrivateSpace, let memoryVault else { return "[]" }
        guard let query = args["query"] as? String else { throw AgentDispatchError.invalidArguments("Missing 'query'") }
        let limit = max(1, Self.intArg(args["limit"]) ?? 10)
        let hits = try await memoryVault.searchWithLegacyFallback(query: query, context: access, limit: limit)
        return try encodeCodable(hits)
    }

    private func executeMemoryRead(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let access = context.effectiveMemoryAccess
        guard !access.isPrivateSpace else { throw AgentDispatchError.privateSpaceMemoryBlocked }
        guard let memoryVault else { throw AgentDispatchError.invalidArguments("Memory vault unavailable") }
        if let id = args["id"] as? String, !id.isEmpty {
            return try await readApprovedNote(id: id, path: nil, vault: memoryVault, access: access)
        }
        guard let rawPath = args["path"] as? String, !rawPath.isEmpty else {
            throw AgentDispatchError.invalidArguments("Missing 'path'")
        }
        guard !rawPath.contains("\0"), !rawPath.contains("\\"), !rawPath.hasPrefix("/") else {
            throw AgentDispatchError.invalidArguments("Invalid memory path '\(rawPath)'")
        }
        let trimmed = rawPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let segments = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard !trimmed.isEmpty, !segments.contains("..") else {
            throw AgentDispatchError.invalidArguments("Invalid memory path '\(rawPath)'")
        }
        if let notePath = MemoryNotePath(relativePath: trimmed) {
            guard let file = try await memoryVault.readApprovedNote(at: notePath.relativePath, context: access) else {
                throw AgentDispatchError.invalidArguments(
                    "No approved memory note \(notePath.relativePath) in this Space")
            }
            return encodeJSON([
                "id": file.metadata.id, "path": file.path.relativePath, "title": file.title, "content": file.body,
            ])
        }
        let path = try MemoryVault.canonicalizeRelativePath(rawPath)
        let content = try await memoryVault.readFile(relativePath: path, isPrivateSpace: false)
        return encodeJSON(["path": path, "content": content ?? ""])
    }

    private func executeMemoryRemember(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let access = context.effectiveMemoryAccess
        guard !access.isPrivateSpace else { throw AgentDispatchError.privateSpaceMemoryBlocked }
        guard let memoryVault else { throw AgentDispatchError.invalidArguments("Memory vault unavailable") }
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
        let record =
            context.isHumanDirectAction
            ? try await memoryVault.rememberNote(text, kind: kind, scope: scope, context: access, sourceRef: sourceRef)
            : try await memoryVault.proposeNote(text, kind: kind, scope: scope, context: access, sourceRef: sourceRef)
        guard let record else { throw AgentDispatchError.privateSpaceMemoryBlocked }
        return encodeJSON([
            "id": record.metadata.id, "path": record.relativePath, "approved": record.isApproved,
            "pendingReview": !record.isApproved, "approvalDigest": record.approvalDigest,
        ])
    }

    private func executeMemoryForget(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let access = context.effectiveMemoryAccess
        guard !access.isPrivateSpace else { throw AgentDispatchError.privateSpaceMemoryBlocked }
        guard let memoryVault else { throw AgentDispatchError.invalidArguments("Memory vault unavailable") }
        guard let id = args["id"] as? String, !id.isEmpty else {
            throw AgentDispatchError.invalidArguments("Missing 'id'")
        }
        guard let note = try await memoryVault.readNote(blockID: id, context: access) else {
            throw AgentDispatchError.invalidArguments("No memory note \(id) in this Space")
        }
        let undoable = (try? await memoryVault.isForgetUndoable(blockID: id, context: access)) ?? false
        if !context.isHumanDirectAction {
            try await authorize(
                AgentApprovalRequest(
                    toolName: "memory_forget", domain: "",
                    actionSummary: "Forget “\(note.title)” from memory",
                    reversibility: undoable ? .ohmCanUndo : .irreversible),
                asksAlways: true, context: context)
        }
        let outcome = try await memoryVault.forgetNote(
            blockID: id, context: access, allowUnjournaledOversize: !undoable)
        guard outcome.forgotten else {
            throw AgentDispatchError.invalidArguments("No memory note \(id) in this Space")
        }
        var payload: [String: Any] = ["ok": true, "id": id, "undoable": outcome.transactionID != nil]
        if let transactionID = outcome.transactionID {
            payload["undoTransactionID"] = transactionID.rawValue
        }
        return encodeJSON(payload)
    }

    // MARK: - Space Setup

    /// Sets up one Space in one step the person answers once: what it still lacks is worked out, asked about whole and
    /// then done, or nothing is.
    private func executeSpaceSetup(args: [String: Any], bridge: any OhmBrowserBridge, context: AgentPolicyContext)
        async throws -> String
    {
        try enforceTrustDial(toolName: Self.spaceSetupGate, mode: await context.currentPermissions().mode)
        guard !context.isPrivateSpace else { throw AgentDispatchError.privateSpaceReadBlocked }
        var setup = try SpaceSetup(arguments: args)
        guard setup.note == nil || memoryVault != nil else {
            throw AgentDispatchError.invalidArguments("Memory vault unavailable")
        }
        var newFolder: String?
        if let raw = setup.chat?.folder {
            let folder = try await workspaceService.folderForChat(raw)
            setup.chat?.folder = folder.path
            newFolder = folder.isApproved ? nil : folder.path
        }

        var changes = try await missing(from: setup, bridge: bridge)
        guard !changes.isEmpty else { return try encodeCodable(SpaceSetupReport(changes)) }
        let isApproved = try await authorizeSpaceSetup(changes, context: context)
        if let newFolder, changes.chat != nil {
            if isApproved {
                _ = await workspaceService.approveUserSelectedFolder(newFolder)
            } else {
                setup.chat?.folder = try await workspaceService.askForChatFolder(newFolder, context: context)
                changes = try await missing(from: setup, bridge: bridge)
            }
        }
        try await checkStillAllowed(Self.spaceSetupGate, context: context)
        // Only what was asked about is done.
        guard try await missing(from: setup, bridge: bridge) == changes else {
            throw AgentDispatchError.blockedByPolicy("The Space changed before this could be done. Try again.")
        }

        let trustsNote = !scopeTaintGate.readUntrusted
        return try encodeCodable(
            await bridge.setUpSpace(changes) { [memoryVault, changes, setup] spaceID in
                guard changes.note != nil, let memoryVault, let note = setup.memoryNote(in: spaceID) else { return nil }
                _ =
                    trustsNote
                    ? try await memoryVault.rememberNote(
                        note.text, kind: .note, scope: note.scope, context: note.access, id: note.id)
                    : try await memoryVault.proposeNote(
                        note.text, kind: .note, scope: note.scope, context: note.access, id: note.id)
                return (
                    SpaceSetupReport.Item(
                        id: note.id, status: trustsNote ? "remembered" : "waits for the person's review"),
                    { _ = try? await memoryVault.forget(blockID: note.id, context: note.access) }
                )
            })
    }

    /// What `setup` still changes, from how the Space is now.
    private func missing(from setup: SpaceSetup, bridge: any OhmBrowserBridge) async throws -> SpaceSetupChanges {
        let hasChat = setup.chat != nil
        var space = try await bridge.spaceContents(of: setup.space, includingChats: hasChat)
        // A Space this setup renamed before.
        if space == nil, let name = setup.name {
            space = try await bridge.spaceContents(of: name, includingChats: hasChat)
        }
        var noteID: String?
        if let space, let note = setup.memoryNote(in: space.id) {
            noteID = try await memoryVault?.readNote(blockID: note.id, context: note.access)?.metadata.id
        }
        return SpaceSetupChanges(setup, in: space, noteID: noteID)
    }

    /// Asks about all of `changes` at once, as the person's mode says. Answers whether they approved it themselves.
    private func authorizeSpaceSetup(_ changes: SpaceSetupChanges, context: AgentPolicyContext) async throws -> Bool {
        let question = changes.question
        guard question.count <= SpaceSetup.maximumQuestion else {
            throw AgentDispatchError.invalidArguments("Too much for one question to the person. Set it up in parts.")
        }
        var source: String?
        var reason: String?
        // A new chat takes its first message for the person's own words, so one written after a page was read is theirs to
        // check in every mode.
        if changes.chat?.message != nil, scopeTaintGate.readUntrusted {
            source = lastReadOrigin ?? "a page"
            reason = "The agent read a page before it wrote the chat's message."
        }
        for page in changes.added {
            let origin = URL(string: page.url).flatMap(Self.canonicalOrigin) ?? page.url
            guard let carried = signedInTextCarried(by: [page.url], to: origin, target: origin) else { continue }
            (source, reason) = (carried.site, carried.reason(to: origin))
            break
        }
        return try await authorize(
            AgentApprovalRequest(
                toolName: "browser_spaces", domain: "", actionSummary: question, reversibility: .ohmCanUndo,
                signedInTextSource: source, reason: reason),
            asksAlways: true, context: context)
    }

    // MARK: - Computer Use

    private func runComputerAction(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
        guard !drivingSession.killRevoked else { throw AgentDispatchError.sessionStopped }
        guard let action = (args["action"] as? String).flatMap({ BrowserComputerAction(rawValue: $0.lowercased()) })
        else {
            let known = BrowserComputerAction.allCases.map(\.rawValue).joined(separator: ", ")
            throw AgentDispatchError.invalidArguments("computer `action` must be one of \(known)")
        }
        let arguments = try action.validatedArguments(
            JSONDecoder().decode([String: JSONValue].self, from: Data(encodeJSON(args).utf8)))
        guard arguments["app"] != nil || arguments["bundleId"] != nil else {
            // Which apps and windows are open, which says nothing of what is in them.
            let payload = try await bridge.computerAction(action: action.rawValue, arguments: arguments)
            if action != .apps { scopeTaintGate.markReadUntrusted() }
            return payload
        }
        await withCheckedContinuation { computerUse.enter($0) }
        defer { computerUse.leave() }
        if action == .steps { return try await runComputerSteps(arguments, bridge: bridge, context: context) }
        var allowed: ComputerApp?
        return try await useComputer(action, arguments, allowed: &allowed, bridge: bridge, context: context)
    }

    /// Runs one action on an app, once the person allows it and macOS does. `allowed` is the app they already allowed
    /// in this call, and `call` the call the action is a step of.
    private func useComputer(
        _ action: BrowserComputerAction, _ arguments: [String: JSONValue], of call: [String: JSONValue]? = nil,
        allowed: inout ComputerApp?, bridge: any OhmBrowserBridge, context: AgentPolicyContext
    ) async throws -> String {
        // The names the agent gave can be refused before anything looks for the app.
        try computerUse.propose(ComputerTarget(arguments))
        if !action.isReadOnly { try await enforceDrivingSession(for: Self.computerControlGate, context: context) }
        var found: ComputerTarget
        var answered: ComputerTarget?
        // The app and what the action presses are found again after every answer, which can take minutes, so the
        // person's yes covers only what they were asked about.
        while true {
            found = try await bridge.computerTarget(action: action, arguments: arguments) ?? ComputerTarget(arguments)
            try computerUse.propose(found)
            if action == .screenshot, arguments["picture"]?.boolValue != true,
                let reason = computerTrees.reasonAgainstPicture(of: found.app)
            {
                throw AgentDispatchError.invalidArguments("computer screenshot: \(reason)")
            }
            if found.missing != nil || allowed != found.app {
                try await askAbout(found, for: call, bridge: bridge, context: context)
                allowed = found.app
                continue
            }
            if action.isReadOnly || answered == found { break }
            try await authorizeComputer(action, arguments, on: found, of: call, context: context)
            answered = found
        }
        computerUse.approve()
        if found.missing == nil { computerUse.permit() }
        await bridge.showComputerUse(
            ComputerUse(app: found.app, chatID: computerUse.chatID) { [weak self] in await self?.stopComputerTask() })
        if drivingSession.killRevoked { computerUse.stop() }
        try computerUse.act()
        let payload = try await bridge.computerAction(action: action.rawValue, arguments: arguments)
        scopeTaintGate.markReadUntrusted()
        if action == .tree || action == .screenshot { scopeTaintGate.markReadCredentialed() }
        if !action.isReadOnly { invalidatePendingGrantsOnMutation() }
        if action == .screenshot { return try saveComputerScreenshot(payload) }
        guard action == .tree else { return payload }
        // A script reads the nodes itself, so its agent hasn't seen them.
        let isScript = arguments["nodes"]?.boolValue == true
        let outline = computerTrees.answer(
            payload, of: found.app, windowID: arguments["windowId"]?.intValue,
            isFull: arguments["full"]?.boolValue == true, isShown: !isScript)
        return isScript ? payload : outline
    }

    /// Asks whether agents may use the app of `target` at all, or for what macOS wants for it. What the person answered
    /// before decides, so this comes ahead of the permission mode, which knows nothing of apps.
    private func askAbout(
        _ target: ComputerTarget, for call: [String: JSONValue]?, bridge: any OhmBrowserBridge,
        context: AgentPolicyContext
    ) async throws {
        let question = ComputerQuestion(
            app: target.app, subject: target.missing.map { .permission($0) } ?? .use, chatID: computerUse.chatID)
        try computerUse.checkDeclined(question)
        var request = AgentApprovalRequest(
            toolName: "computer", domain: "", actionSummary: "Use \(target.app.name)", reversibility: .siteCanUndo,
            detail: call.map(BrowserComputerAction.stepSummary), scopeTaint: scopeTaintGate)
        request.computer = question
        guard let handler = context.approvalHandler else { throw AgentDispatchError.approvalRequired(request) }
        personWait.begin()
        defer { personWait.end() }
        guard await handler(request) else { throw computerUse.decline(question) }
        if let missing = target.missing, !(await bridge.grantComputerPermission(missing)) {
            throw computerUse.decline(question)
        }
    }

    /// Weighs one action in an app the person allowed as any other of its kind: a payment, a command, or text from a
    /// signed-in page on its way there. Everything else in the app is what they allowed.
    private func authorizeComputer(
        _ action: BrowserComputerAction, _ arguments: [String: JSONValue], on target: ComputerTarget,
        of call: [String: JSONValue]?, context: AgentPolicyContext
    ) async throws {
        let app = target.app.name
        let texts = BrowserComputerAction.texts(typedBy: arguments) + (call.map(BrowserComputerAction.texts) ?? [])
        let carried = action == .type ? signedInTextCarried(by: texts, to: nil, target: target.app.bundleID) : nil
        // Terminal and the like run commands, which the person allows or not with a switch of its own.
        let runsCommands = target.protection == .alwaysAsk
        guard runsCommands || target.pays || carried != nil else { return }
        let permissions = await context.currentPermissions()
        var request = AgentApprovalRequest(
            toolName: "computer", domain: "",
            actionSummary: action.approvalSummary(arguments, pressing: target.presses.first),
            reversibility: runsCommands || target.pays ? .irreversible : .siteCanUndo,
            detail: call.map(BrowserComputerAction.stepSummary),
            kind: target.pays ? .pay : runsCommands ? .command : .submit, signedInTextSource: carried?.site,
            isSwitchedOff: runsCommands && !permissions.runsCommands, reason: carried?.reason(to: app))
        request.appName = app
        try await requireHighImpactGrant(request, tabID: nil, ref: nil, context: context)
        if let carried { approvedTextRoutes.insert(TextRoute(source: carried.site, target: target.app.bundleID)) }
    }

    /// Runs the steps of `call` in order, up to the first that fails. A stop ends them before the next one.
    private func runComputerSteps(
        _ call: [String: JSONValue], bridge: any OhmBrowserBridge, context: AgentPolicyContext
    ) async throws -> String {
        let steps = BrowserComputerAction.steps(in: call)
        var allowed: ComputerApp?
        var results: [Any] = []
        for (index, step) in steps.enumerated() {
            do {
                let payload = try await useComputer(
                    step.action, step.arguments, of: call, allowed: &allowed, bridge: bridge, context: context)
                results.append(OhmJSON.parseObject(payload) ?? ["reply": payload])
            } catch AgentDispatchError.sessionStopped {
                throw AgentDispatchError.sessionStopped
            } catch {
                return encodeJSON([
                    "ok": false, "results": results,
                    "failed":
                        "Step \(index + 1) of \(steps.count), \(step.action.rawValue): \(error.localizedDescription) The steps after it did not run.",
                ])
            }
        }
        return encodeJSON(["ok": true, "results": results])
    }

    private func saveComputerScreenshot(_ payload: String) throws -> String {
        guard var result = OhmJSON.parseObject(payload),
            let key = ["base64PNG", "base64JPEG"].first(where: { result[$0] is String }),
            let data = (result.removeValue(forKey: key) as? String).flatMap({ Data(base64Encoded: $0) })
        else {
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

    // MARK: - Script-Owned Tabs & Resources

    /// Closes every copy a turn opened, as it ends however it ends.
    public func closeHiddenCopies() async {
        copyGeneration += 1
        guard let bridge else { return }
        for id in hiddenCopyIDs {
            _ = await bridge.closeTab(id: id)
            forgetClosedTab(id)
        }
    }

    func waitForTabReady(_ id: UUID, timeoutMs: Int = 10_000) async {
        await bridge?.waitForNavigationSettle(tabID: id, timeoutMs: timeoutMs)
    }

    func closeOwnedTabs(_ ids: Set<UUID>) async {
        guard let bridge, !ids.isEmpty, !drivingSession.humanDriving else { return }
        for id in ids {
            _ = await bridge.closeTab(id: id)
            forgetClosedTab(id)
        }
    }

    private func forgetClosedTab(_ tabID: UUID) {
        attachedTabIDs.remove(tabID)
        hiddenCopyIDs.remove(tabID)
        if attachedTabID == tabID { attachedTabID = attachedTabIDs.first }
        latestRefsByTabID.removeValue(forKey: tabID)
        latestGenerationByTabID.removeValue(forKey: tabID)
        latestTreeByTabID.removeValue(forKey: tabID)
        invalidatePendingGrantsOnMutation()
    }

    public func readResource(uri: String, context: AgentPolicyContext = AgentPolicyContext()) async throws
        -> AgentResourceContent
    {
        let json = "application/json"
        if uri == "ohm://tabs" || uri == "ohm://spaces" {
            guard !context.isPrivateSpace, let bridge else {
                return AgentResourceContent(uri: uri, mimeType: json, text: "[]")
            }
            let text =
                uri == "ohm://tabs"
                ? try encodeCodable(await bridge.listTabs(includePrivate: false).filter { !$0.isPrivate })
                : try encodeCodable(await bridge.listSpaces())
            return AgentResourceContent(uri: uri, mimeType: json, text: text)
        }
        if let skillName = uri.hasPrefix("ohm://skills/") ? String(uri.dropFirst("ohm://skills/".count)) : nil {
            guard let skill = SkillsCatalog.show(name: skillName.removingPercentEncoding ?? skillName, in: pack) else {
                throw AgentDispatchError.invalidArguments("Unknown skill: \(skillName)")
            }
            return AgentResourceContent(uri: uri, mimeType: "text/markdown", text: skill.markdown)
        }
        if let tabID = Self.tabID(inResourceURI: uri) {
            guard !context.isPrivateSpace else { throw AgentDispatchError.privateSpaceReadBlocked }
            guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
            let authorized = try await resolveAndAuthorizeTabID(from: ["tabID": tabID.uuidString], bridge: bridge)
            let page = try await bridge.readPage(tabID: authorized)
            try await refuseTakenOut(authorized)
            recordPageRead(page)
            let text = (["# \(page.title)", page.url] + page.paragraphs).joined(separator: "\n\n")
            return AgentResourceContent(uri: uri, mimeType: "text/markdown", text: text)
        }
        throw AgentDispatchError.invalidArguments("Unknown resource: \(uri)")
    }

    public static func tabID(inResourceURI uri: String) -> UUID? {
        let parts = uri.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 5, parts[0] == "ohm:", parts[2] == "tab", parts[4] == "text" else { return nil }
        return UUID(uuidString: String(parts[3]))
    }

    // MARK: - Policy Gates

    private func configureScopeTaintGate(context: AgentPolicyContext) async {
        let nonPrivateTabs = bridge != nil ? await bridge!.listTabs(includePrivate: false).filter { !$0.isPrivate } : []
        let scopedTabs: [AgentTabSummary]
        if context.isPrivateSpace {
            scopedTabs = []
        } else if !attachedTabIDs.isEmpty {
            scopedTabs = nonPrivateTabs.filter { attachedTabIDs.contains($0.id) }
        } else if let attachedTabID, let tab = nonPrivateTabs.first(where: { $0.id == attachedTabID }) {
            scopedTabs = [tab]
        } else if let bridge, let activeID = await bridge.activeTabID(),
            let activeTab = nonPrivateTabs.first(where: { $0.id == activeID })
        {
            scopedTabs = [activeTab]
        } else if let firstActive = nonPrivateTabs.first(where: \.isActive) {
            scopedTabs = [firstActive]
        } else {
            scopedTabs = []
        }
        scopeTaintGate.configure(
            attachedTabs: context.isPrivateSpace ? 0 : scopedTabs.count,
            isPrivate: context.isPrivateSpace,
            keepOnThisMac: context.keepOnThisMac
        )
        if inScopeOrigins.isEmpty && !context.isPrivateSpace {
            for tab in scopedTabs {
                if let url = URL(string: tab.urlString), let origin = Self.canonicalOrigin(for: url) {
                    inScopeOrigins.insert(origin)
                }
            }
        }
    }

    private func enforcePrivateSpaceReadGate(for toolName: String, context: AgentPolicyContext) throws {
        let pageReadTools: Set<String> = [
            "browser_search", "browser_fetch", "browser_snapshot", "browser_read", "browser_transcript", "browser_copy",
            "browser_evaluate", "browser_screenshot", "browser_console", "browser_network",
        ]
        if context.isPrivateSpace && pageReadTools.contains(toolName) && scopeTaintGate.readGrants == 0 {
            throw AgentDispatchError.privateSpaceReadBlocked
        }
        if context.isPrivateSpace && AgentToolCatalog.workspaceToolNames.contains(toolName) {
            throw AgentDispatchError.privateSpaceReadBlocked
        }
    }

    private func enforceComputerUseGate(for toolName: String, context: AgentPolicyContext) throws {
        guard toolName == "computer" else { return }
        guard !context.isPrivateSpace else { throw AgentDispatchError.privateSpaceReadBlocked }
        guard context.computerUseEnabled else {
            throw AgentDispatchError.computerUseBlocked("Computer use is off. Enable it in Ohm Settings.")
        }
    }

    private func enforceDrivingSession(for toolName: String, context: AgentPolicyContext) async throws {
        let mutatingTools: Set<String> = [
            "browser_act", "browser_batch", "browser_open", "browser_copy", "browser_show", "browser_close",
            "browser_focus",
            "browser_navigate", Self.scriptEvaluationGate, Self.computerControlGate,
        ]
        guard mutatingTools.contains(toolName) else { return }
        if drivingSession.killRevoked { throw AgentDispatchError.sessionStopped }
        if drivingSession.humanDriving { throw AgentDispatchError.humanDriving }
        if !drivingSession.sessionActive {
            guard context.autoStartDriving && drivingSession.stopGeneration == 0 else {
                throw AgentDispatchError.sessionStopped
            }
            let needsNoTab =
                toolName == "browser_open" || toolName == "browser_copy" || toolName == Self.computerControlGate
            let tabCount: Int
            if let bridge {
                let tabs = await bridge.listTabs(includePrivate: false).filter { !$0.isPrivate }
                let scoped =
                    attachedTabIDs.isEmpty ? min(1, tabs.count) : tabs.filter { attachedTabIDs.contains($0.id) }.count
                tabCount = needsNoTab ? max(1, scoped) : scoped
            } else {
                tabCount =
                    needsNoTab ? 1 : (!attachedTabIDs.isEmpty ? attachedTabIDs.count : (attachedTabID == nil ? 0 : 1))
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

    private func enforceTrustDial(toolName: String, mode: TrustDialMode) throws {
        guard mode == .look else { return }
        let readOnlyTools: Set<String> = [
            "browser_tabs", "browser_search", "browser_fetch", "browser_snapshot", "browser_read", "browser_transcript",
            "browser_screenshot", "browser_spaces", "browser_repl", "browser_console", "browser_network",
            "memory_recall", "memory_search", "memory_read", "skills_list", "skills_show",
            "workspace_locate", "workspace_list", "workspace_read",
        ]
        if !readOnlyTools.contains(toolName) {
            throw AgentDispatchError.deniedByTrustDial(mode: mode, tool: toolName)
        }
    }

    private func requireHighImpactGrant(
        _ request: AgentApprovalRequest, tabID: UUID?, ref: String?, context: AgentPolicyContext
    ) async throws {
        dispatchGrantGate.issueGrant(bindingValid: isBindingValid(tabID: tabID, ref: ref))
        do {
            try await authorize(request, asksAlways: true, context: context)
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
        guard let tabID, let ref, let refs = latestRefsByTabID[tabID], !refs.isEmpty else { return true }
        return refs.contains { Self.refMatches($0, target: ref) }
    }

    /// Whether the person attached, named, or in this turn allowed `origin`, or the turn reached it before it read a
    /// signed-in page.
    private func isInScope(_ origin: String) -> Bool {
        if inScopeOrigins.contains(origin) || approvedOrigins.contains(origin) { return true }
        let host = URL(string: origin)?.host?.lowercased() ?? origin
        return namedHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    private func opensNewSite(_ origin: String?) -> Bool {
        guard scopeTaintGate.readUntrusted, scopeTaintGate.readCredentialed else { return false }
        return origin.map { !isInScope($0) } ?? true
    }

    /// Where a fetch may be redirected: anywhere until the turn read a signed-in page, or in Full Access.
    private func redirectOrigins(context: AgentPolicyContext) async -> Set<String>? {
        guard scopeTaintGate.readCredentialed, !(await context.currentPermissions().hasFullAccess) else { return nil }
        return inScopeOrigins.union(approvedOrigins)
    }

    private func authorizeOutboundSearch(_ queries: [String], context: AgentPolicyContext) async throws {
        let query = queries.joined(separator: " · ")
        let isNew = opensNewSite("search")
        let carried = signedInTextCarried(by: queries, to: nil, target: "search")
        guard isNew || carried != nil else { return }
        try await authorizeSending(
            AgentApprovalRequest(
                toolName: "browser_search", domain: String(localized: "Web search"),
                actionSummary: "Search the web for “\(query.prefix(160))”", reversibility: .irreversible, detail: query,
                targetOrigin: "search", kind: .navigate, opensNewSite: isNew, signedInTextSource: carried?.site,
                reason: carried?.reason(to: "a search engine")),
            target: "search", context: context)
    }

    private func authorizeOutboundURL(_ url: URL, toolName: String, context: AgentPolicyContext) async throws {
        let targetOrigin = Self.canonicalOrigin(for: url) ?? url.absoluteString.lowercased()
        let isNew = opensNewSite(targetOrigin)
        let carried = signedInTextCarried(by: [url.absoluteString], to: targetOrigin, target: targetOrigin)
        guard isNew || carried != nil else { return }
        let host = url.host ?? targetOrigin
        try await authorizeSending(
            AgentApprovalRequest(
                toolName: toolName, domain: url.absoluteString, actionSummary: "Open \(host)",
                reversibility: .irreversible, detail: url.absoluteString, targetOrigin: targetOrigin, kind: .navigate,
                opensNewSite: isNew, signedInTextSource: carried?.site, reason: carried?.reason(to: host)),
            target: targetOrigin, context: context)
    }

    /// Asks for a request that leaves the turn's scope, and holds it to `ScopeTaintGate`. An approval covers this
    /// origin, and the signed-in site whose text it sends, until the turn ends.
    private func authorizeSending(_ request: AgentApprovalRequest, target: String, context: AgentPolicyContext)
        async throws
    {
        let hasFullAccess = await context.currentPermissions().hasFullAccess
        let approved = try await authorize(request, asksAlways: true, context: context)
        scopeTaintGate.requestOutOfScopeEgress(
            approved: approved, hasFullAccess: hasFullAccess, carriesSignedInText: request.signedInTextSource != nil)
        guard scopeTaintGate.egressAllowed else { throw AgentDispatchError.declinedByPerson(request) }
        guard approved else { return }
        approvedOrigins.insert(target)
        if let source = request.signedInTextSource {
            approvedTextRoutes.insert(TextRoute(source: source, target: target))
        }
    }

    private struct CarriedText {
        let site: String
        let excerpt: String

        func reason(to target: String) -> String {
            "It would send “\(excerpt.prefix(80))” from your signed-in page on \(site) to \(target)."
        }
    }

    /// The signed-in text that `texts` would take to `origin`, unless the person allowed that in this turn.
    private func signedInTextCarried(by texts: [String], to origin: String?, target: String) -> CarriedText? {
        for text in texts {
            guard let carried = signedInText.text(carriedBy: text, to: origin),
                !approvedTextRoutes.contains(TextRoute(source: carried.site, target: target))
            else { continue }
            return CarriedText(site: carried.site, excerpt: carried.excerpt)
        }
        return nil
    }

    private func authorizeOpening(_ url: URL, toolName: String, context: AgentPolicyContext) async throws {
        try await authorizeOutboundURL(url, toolName: toolName, context: context)
        let pays = AgentPaymentCheck.pays(opening: url)
        if pays || Self.isSensitiveURL(url) {
            try await requireHighImpactGrant(
                AgentApprovalRequest(
                    toolName: toolName, domain: url.host ?? "",
                    actionSummary: Self.humanSensitiveURLApprovalTitle(for: url),
                    reversibility: pays ? .irreversible : .ohmCanUndo, detail: url.absoluteString,
                    targetOrigin: Self.strictCanonicalOrigin(for: url), kind: pays ? .pay : nil),
                tabID: nil, ref: nil, context: context)
        }
        try await checkStillAllowed(toolName, context: context)
    }

    /// Asked right before a step changes something: the checks before it may have waited, for a page or for the person,
    /// while the turn was stopped, taken over or made Read only.
    private func checkStillAllowed(_ toolName: String, context: AgentPolicyContext) async throws {
        try enforceTrustDial(toolName: toolName, mode: await context.currentPermissions().mode)
        try Task.checkCancellation()
        if drivingSession.killRevoked { throw AgentDispatchError.sessionStopped }
        if drivingSession.humanDriving { throw AgentDispatchError.humanDriving }
    }

    /// Hosts written out in `words`, such as `play.google.com` or a pasted address.
    static func hosts(namedIn words: String) -> Set<String> {
        guard let links = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        let matches = links.matches(in: words, range: NSRange(words.startIndex..., in: words))
        return Set(
            matches.compactMap { match in
                guard let url = match.url, ["http", "https"].contains(url.scheme?.lowercased()),
                    let host = url.host?.lowercased(), host.contains(".")
                else { return nil }
                return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            })
    }

    private func authorizeScriptEvaluation(
        _ expression: String, tabID: UUID, tabURL: String, bridge: any OhmBrowserBridge, context: AgentPolicyContext
    ) async throws {
        guard !context.isPrivateSpace else { throw AgentDispatchError.privateSpaceReadBlocked }
        try await enforceDrivingSession(for: Self.scriptEvaluationGate, context: context)
        let url = URL(string: tabURL)
        let host = url?.host ?? ""
        let site = host.isEmpty ? "this page" : host
        let origin = Self.strictCanonicalOrigin(forURLString: tabURL)
        let check = await paymentCheck(tabID: tabID, tabURL: tabURL, bridge: bridge)
        let pays = check?.pays(running: expression) == true
        var carried = signedInTextCarried(by: [expression], to: origin, target: origin ?? site)
        var reason = carried?.reason(to: site)
        // A script can read the page and send it anywhere, so one that sends counts as carrying the page's text.
        if carried == nil, scopeTaintGate.readCredentialed, Self.sendsFromScript(expression, on: host) {
            carried = CarriedText(site: site, excerpt: "")
            reason = "The script can send what it reads on \(site) to another site."
        }
        guard pays || carried != nil || !Self.isLocalDevelopmentURL(url) else { return }
        try await authorize(
            AgentApprovalRequest(
                toolName: "browser_evaluate", domain: host, actionSummary: "Run custom JavaScript on \(site)",
                reversibility: .siteCanUndo, tabID: tabID, detail: expression, targetOrigin: origin,
                kind: pays ? .pay : .submit, signedInTextSource: carried?.site, reason: reason),
            asksAlways: true, context: context)
    }

    /// Whether a script names another site and a way to send there, or hides what it does. A page's own requests, and
    /// scripts that only read, don't count.
    static func sendsFromScript(_ expression: String, on host: String) -> Bool {
        let lower = expression.lowercased()
        let sends = [
            "fetch", "xmlhttprequest", "sendbeacon", "websocket", "eventsource", "import(", "src", "location", "open(",
            "href", "submit", "postmessage", "rtcpeer", "action",
        ].contains { lower.contains($0) }
        guard sends else { return false }
        if ["eval(", "atob(", "fromcharcode", "new function("].contains(where: { lower.contains($0) }) { return true }
        let site = PublicSuffix.etldPlusOne(for: host)
        guard let address = try? NSRegularExpression(pattern: #"(?:https?:|wss?:|["'`])//([a-z0-9.\-]+)"#) else {
            return true
        }
        return address.matches(in: lower, range: NSRange(lower.startIndex..., in: lower)).contains { match in
            Range(match.range(at: 1), in: lower).map { PublicSuffix.etldPlusOne(for: String(lower[$0])) != site }
                ?? true
        }
    }

    /// Lets `request` through, asks the person about it, or refuses it, as their permission mode says. Answers whether
    /// the person approved it. Draft changes ask only when `asksAlways`.
    @discardableResult
    private func authorize(_ request: AgentApprovalRequest, asksAlways: Bool, context: AgentPolicyContext)
        async throws -> Bool
    {
        var effectiveTaint = scopeTaintGate
        if context.isPrivateSpace && !effectiveTaint.isPrivateSpace {
            effectiveTaint.configure(attachedTabs: 0, isPrivate: true, keepOnThisMac: effectiveTaint.keepOnThisMac)
        }
        let candidateSource =
            effectiveTaint.readCredentialed
            ? (credentialedSourceOrigin(forTargetOrigin: request.targetOrigin) ?? lastReadOrigin)
            : lastReadOrigin
        let sourceOrigin = candidateSource.flatMap { Self.strictCanonicalOrigin(forURLString: $0) }
        let permissions = await context.currentPermissions()
        let decision = ActionBlastRadiusGate.evaluate(
            action: request.proposedAction, taint: effectiveTaint, sourceOrigin: sourceOrigin ?? "",
            permissions: permissions)
        let gateReason: String?
        switch decision.disposition {
        case .blockTainted(let reason):
            throw AgentDispatchError.blockedByPolicy(reason)
        case .allowSilently where request.proposedAction.kind == .pay:
            await context.onUnaskedPayment?(request)
            return false
        case .allowSilently where !asksAlways || permissions.hasFullAccess:
            return false
        case .stageForDryRunCommit where !asksAlways:
            return false
        case .requireExplicitApproval(let reason):
            gateReason = request.opensNewSite || request.kind == .pay ? reason : nil
        case .allowSilently, .stageForDryRunCommit:
            gateReason = nil
        }
        let enriched = request.withScopeContext(
            taint: effectiveTaint, sourceOrigin: sourceOrigin, reason: request.reason ?? gateReason)
        guard let handler = context.approvalHandler else { throw AgentDispatchError.approvalRequired(enriched) }
        personWait.begin()
        defer { personWait.end() }
        if !(await handler(enriched)) { throw AgentDispatchError.declinedByPerson(enriched) }
        return true
    }

    /// What the page in `tabID` shows now, for telling a payment from any other press. Falls back to the last snapshot
    /// when the page doesn't answer.
    private func paymentCheck(tabID: UUID, tabURL: String, bridge: any OhmBrowserBridge) async -> AgentPaymentCheck? {
        struct Page: Decodable {
            let title: String
            let text: String
            let hasCardFields: Bool
        }
        if let raw = try? await bridge.evaluateReadOnly(tabID: tabID, expression: Self.paymentPageQuery),
            let page = try? JSONDecoder().decode(Page.self, from: Data(raw.utf8))
        {
            return AgentPaymentCheck(url: tabURL, title: page.title, text: page.text, hasCardFields: page.hasCardFields)
        }
        guard let tree = latestTreeByTabID[tabID] else { return nil }
        let names = (latestRefsByTabID[tabID] ?? []).map { $0.name.lowercased() }
        return AgentPaymentCheck(
            url: tabURL, title: "", text: tree,
            hasCardFields: names.contains { $0.contains("card number") || $0.contains("cvc") || $0.contains("cvv") })
    }

    // MARK: - Waiting for the Person

    /// Asks the person to sign in on the page in `tabID`, and goes on by itself once they have, or once they say so.
    /// It allows nothing: what comes after passes every check as before.
    private func waitForSignIn(tabID: UUID, bridge: any OhmBrowserBridge, context: AgentPolicyContext) async throws
        -> String
    {
        let start = await resolveTabURLString(tabID: tabID, bridge: bridge)
        let host = URL(string: start)?.host ?? ""
        let request = AgentApprovalRequest(
            toolName: Self.signInTool, domain: host, actionSummary: "Sign in to \(host) to go on",
            reversibility: .ohmCanUndo, tabID: tabID, targetOrigin: Self.strictCanonicalOrigin(forURLString: start),
            reason: "Click the page to open it. Ask carries on by itself once you’re signed in.")
        guard let handler = context.approvalHandler else { throw AgentDispatchError.approvalRequired(request) }
        personWait.begin()
        defer { personWait.end() }
        let answered = await withTaskGroup(of: Bool.self) { group in
            group.addTask { await handler(request) }
            group.addTask { await self.noticesSignIn(tabID: tabID, from: start, bridge: bridge) }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        try Task.checkCancellation()
        guard answered else { throw AgentDispatchError.declinedByPerson(request) }
        invalidatePendingGrantsOnMutation()
        let end = await resolveTabURLString(tabID: tabID, bridge: bridge)
        markCredentialed(origin: Self.strictCanonicalOrigin(forURLString: end))
        return encodeJSON([
            "ok": true, "tabID": tabID.uuidString, "url": end,
            "stillAsksForSignIn": await asksForSignIn(tabID: tabID, bridge: bridge),
        ])
    }

    /// True once the page has left its sign-in for two looks in a row, so a redirect on the way doesn't count. False
    /// when the wait ends first, or the tab is gone.
    private func noticesSignIn(tabID: UUID, from start: String, bridge: any OhmBrowserBridge) async -> Bool {
        let hadForm = await asksForSignIn(tabID: tabID, bridge: bridge)
        var isIn = false
        while !Task.isCancelled {
            try? await Task.sleep(for: Self.signInPollInterval)
            let url = await resolveTabURLString(tabID: tabID, bridge: bridge)
            guard !url.isEmpty, !Task.isCancelled else { return false }
            let asks = await asksForSignIn(tabID: tabID, bridge: bridge)
            let looksIn = !asks && (hadForm || url != start)
            if looksIn, isIn { return true }
            isIn = looksIn
        }
        return false
    }

    /// Whether the page is still one to sign in on. One that doesn't answer is loading, so it still is.
    private func asksForSignIn(tabID: UUID, bridge: any OhmBrowserBridge) async -> Bool {
        (try? await bridge.evaluateReadOnly(tabID: tabID, expression: Self.signInPageQuery)) != "no"
    }

    // MARK: - Snapshots & Actions Helpers

    /// Reads and compacts a short excerpt of `tabID` for Turn-1 prompt context while preserving
    /// Private Space, locked Space, credentialed-content, and taint-tracking guarantees.
    /// Returns `nil` when the tab is disallowed, credentialed, empty, or does not respond within `timeout`.
    public func prefetchPageContext(
        tabID: UUID,
        maxChars: Int = 4000,
        context: AgentPolicyContext = AgentPolicyContext(),
        timeout: Duration = .milliseconds(1200)
    ) async -> PrefetchedPageExcerpt? {
        guard !context.isPrivateSpace, !scopeTaintGate.isPrivateSpace, !Task.isCancelled, let bridge else {
            return nil
        }
        let nonPrivateTabs = await bridge.listTabs(includePrivate: false).filter { !$0.isPrivate }
        guard let tab = nonPrivateTabs.first(where: { $0.id == tabID }),
            attachedTabIDs.isEmpty || attachedTabIDs.contains(tabID),
            let scheme = URL(string: tab.urlString)?.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            !Self.isCredentialedContent(urlString: tab.urlString, title: tab.title, body: "")
        else {
            return nil
        }
        guard let page = await Self.readPageWithTimeout(bridge: bridge, tabID: tabID, timeout: timeout),
            !Task.isCancelled
        else {
            return nil
        }
        if !page.url.isEmpty,
            let pageScheme = URL(string: page.url)?.scheme?.lowercased(),
            pageScheme != "http" && pageScheme != "https"
        {
            return nil
        }
        let resolvedURL = page.url.isEmpty ? tab.urlString : page.url
        let resolvedTitle = page.title.isEmpty ? tab.title : page.title
        guard
            !Self.isCredentialedContent(
                urlString: resolvedURL, title: resolvedTitle, body: page.paragraphs.joined(separator: " "))
        else {
            return nil
        }
        guard let excerpt = Self.compactPageExcerpt(page.paragraphs, maxChars: maxChars) else {
            return nil
        }
        recordPageRead(page)
        return PrefetchedPageExcerpt(title: resolvedTitle, url: resolvedURL, excerpt: excerpt)
    }

    private func captureAndRecordSnapshot(
        tabID: UUID, interactiveOnly: Bool = true, showHidden: Bool = false,
        selector: String? = nil, rootRef: String? = nil,
        bridge: any OhmBrowserBridge, context: AgentPolicyContext
    ) async throws -> AgentSnapshotResult {
        let snap = try await bridge.snapshot(
            tabID: tabID, interactiveOnly: interactiveOnly, showHidden: showHidden,
            selector: selector, rootRef: rootRef)
        recordSnapshot(snap, tabID: tabID, rootRef: rootRef, context: context)
        return snap
    }

    private func recordSnapshot(_ snap: AgentSnapshotResult, tabID: UUID, rootRef: String?, context: AgentPolicyContext)
    {
        let snapOrigin = Self.strictCanonicalOrigin(forURLString: snap.url)
        recordReadOrigin(snapOrigin)
        if snap.refs.contains(where: \.isSensitive)
            || Self.isCredentialedContent(urlString: snap.url, title: snap.title, body: snap.tree)
        {
            markCredentialed(origin: snapOrigin)
        }
        recordSignedInText(
            snap.tree, url: snap.url, origin: snapOrigin, links: snap.refs.compactMap(\.href),
            isSensitive: snap.refs.contains(where: \.isSensitive))
        let prevGen = latestGenerationByTabID[tabID]
        if prevGen == nil || snap.generation >= (prevGen ?? .min) {
            if let prevGen, prevGen != snap.generation { invalidatePendingGrantsOnMutation() }
            latestGenerationByTabID[tabID] = snap.generation
            latestTreeByTabID[tabID] = snap.tree
            if rootRef != nil, prevGen == snap.generation, let known = latestRefsByTabID[tabID] {
                let scoped = Set(snap.refs.map(\.raw))
                latestRefsByTabID[tabID] = known.filter { !scoped.contains($0.raw) } + snap.refs
            } else {
                latestRefsByTabID[tabID] = snap.refs
            }
        }
        if !context.isPrivateSpace, !scopeTaintGate.readCredentialed, let snapURL = URL(string: snap.url),
            let origin = Self.canonicalOrigin(for: snapURL)
        {
            inScopeOrigins.insert(origin)
        }
    }

    private func openTab(
        rawURL: String?, background: Bool, returnSnapshot: Bool, returnRead: Bool = false,
        bridge: any OhmBrowserBridge, context: AgentPolicyContext
    ) async throws -> String {
        guard let rawURL, let url = URL(string: rawURL) else {
            throw AgentDispatchError.invalidArguments("Invalid or missing 'url'")
        }
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw AgentDispatchError.invalidArguments("browser_open requires an http or https URL")
        }
        let targetOrigin = Self.canonicalOrigin(for: url) ?? url.absoluteString.lowercased()
        try await authorizeOpening(url, toolName: "browser_open", context: context)
        let background = background || !mayShow()
        let tab =
            background
            ? try await bridge.openBackgroundTab(url: url) : try await bridge.openTab(url: url, background: false)
        attachedTabIDs.insert(tab.id)
        if !background || attachedTabID == nil { attachedTabID = tab.id }
        if !context.isPrivateSpace, !scopeTaintGate.readCredentialed { inScopeOrigins.insert(targetOrigin) }
        invalidatePendingGrantsOnMutation()
        return try await describeOpened(
            tab, returnSnapshot: returnSnapshot, returnRead: returnRead, bridge: bridge, context: context)
    }

    /// `tab` as its opener reads it, with its outline or text when asked for.
    private func describeOpened(
        _ tab: AgentTabSummary, returnSnapshot: Bool, returnRead: Bool, bridge: any OhmBrowserBridge,
        context: AgentPolicyContext
    ) async throws -> String {
        guard returnSnapshot || returnRead, !context.isPrivateSpace else { return try encodeCodable(tab) }
        let encodedTab = try JSONEncoder().encode(tab)
        var dict =
            (try? JSONSerialization.jsonObject(with: encodedTab) as? [String: Any]) ?? [
                "id": tab.id.uuidString, "title": tab.title, "urlString": tab.urlString,
                "isPrivate": tab.isPrivate, "isActive": tab.isActive, "isBackground": tab.isBackground,
            ]
        if returnSnapshot,
            let snap = try? await captureAndRecordSnapshot(tabID: tab.id, bridge: bridge, context: context)
        {
            if !snap.title.isEmpty { dict["title"] = snap.title }
            dict["tree"] = Self.compactSnapshotTree(snap.tree, maxChars: 4000)
            dict["diff"] = snap.diff
            dict["generation"] = snap.generation
            dict["refsCount"] = snap.refsCount
            dict["url"] = snap.url
        }
        if returnRead, let readResult = try? await bridge.readPage(tabID: tab.id) {
            recordPageRead(readResult)
            if !readResult.title.isEmpty { dict["title"] = readResult.title }
            dict["paragraphs"] = readResult.paragraphs
            dict["links"] = readResult.links.map { ["text": $0.text, "url": $0.url] }
        }
        return encodeJSON(dict)
    }

    private func resolveActionText(
        rawAction: String, args: [String: Any], tabID: UUID, bridge: any OhmBrowserBridge, context: AgentPolicyContext
    ) async throws -> String? {
        let text = args["text"] as? String
        guard rawAction.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "upload" else { return text }
        var fileName = (args["fileName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        var mimeType = (args["mimeType"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        var content = text ?? "Sample document"
        var bytes = (args["contentBase64"] as? String).flatMap {
            Data(base64Encoded: $0, options: .ignoreUnknownCharacters)
        }
        if let rawPath = (args["path"] as? String).flatMap({ $0.isEmpty ? nil : $0 }) {
            let tabURL = await resolveTabURLString(tabID: tabID, bridge: bridge)
            let domain = URL(string: tabURL)?.host ?? ""
            let targetOrigin = Self.strictCanonicalOrigin(forURLString: tabURL)
            guard !context.isPrivateSpace else { throw AgentDispatchError.privateSpaceReadBlocked }
            let jail = ArtifactJail(rootDirectory: artifactsDirectory)
            let fileURL =
                (try? jail.resolveURL(for: rawPath, createRootIfNeeded: false))
                .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
                ?? URL(fileURLWithPath: (rawPath as NSString).expandingTildeInPath).resolvingSymlinksInPath()
            let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
            guard size >= 0 else { throw AgentDispatchError.invalidArguments("No file at '\(rawPath)'") }
            guard size <= Self.maxUploadBytes else {
                throw AgentDispatchError.invalidArguments("'\(rawPath)' is over \(Self.maxUploadBytes / 1_000_000) MB")
            }
            if !fileURL.path.hasPrefix(jail.canonicalRootPath + "/") {
                let site = domain.isEmpty ? "this page" : domain
                try await authorize(
                    AgentApprovalRequest(
                        toolName: "browser_act", domain: domain,
                        actionSummary: "Upload \(fileURL.lastPathComponent) to \(site)",
                        reversibility: .irreversible, tabID: tabID, detail: fileURL.path,
                        targetOrigin: targetOrigin, kind: .send),
                    asksAlways: true, context: context)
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
            "fileName": fileName ?? "document.txt", "content": content,
            "mimeType": mimeType ?? (bytes == nil ? "text/plain" : "application/octet-stream"),
        ])
    }

    private static let supportedActVerbs: Set<String> = [
        "click", "type", "press", "select", "hover", "focus", "scroll", "upload",
    ]

    private func performValidatedAction(
        toolName: String, tabID: UUID, ref: String, rawAction: String, text: String?,
        clearFirstOverride: Bool?, bridge: any OhmBrowserBridge, context: AgentPolicyContext
    ) async throws -> AgentActResult {
        let trimmed = rawAction.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let action = trimmed == "fill" ? "type" : trimmed
        guard Self.supportedActVerbs.contains(action) else {
            throw AgentDispatchError.invalidArguments(
                "Unsupported action '\(rawAction)'. Expected click, fill, type, press, select, hover, focus, scroll, or upload."
            )
        }
        let keys = action == "press" ? AgentPressedKeys(text) : nil
        if action == "press" {
            guard let keys else {
                throw AgentDispatchError.invalidArguments(
                    "press needs `text` with the keys, such as Enter or Shift+Tab. To press a button, use click.")
            }
            guard !keys.activatesAnotherControl else {
                throw AgentDispatchError.invalidArguments(
                    "Tab moves to another control, so take a snapshot and press Enter or Space on that control's own ref."
                )
            }
        }
        let clearFirst = clearFirstOverride ?? (trimmed == "fill")
        let tabURL = await resolveTabURLString(tabID: tabID, bridge: bridge)
        let domain = URL(string: tabURL)?.host ?? ""
        let cachedRefs = latestRefsByTabID[tabID]
        var matchedRef =
            cachedRefs?.first(where: { $0.raw == ref })
            ?? cachedRefs?.first(where: { Self.refMatches($0, target: ref) })
        if matchedRef == nil,
            let fresh = try? await bridge.snapshot(
                tabID: tabID, interactiveOnly: false, showHidden: false, selector: nil, rootRef: nil)
        {
            recordSnapshot(fresh, tabID: tabID, rootRef: nil, context: context)
            let updatedRefs = latestRefsByTabID[tabID]
            matchedRef =
                updatedRefs?.first(where: { $0.raw == ref })
                ?? updatedRefs?.first(where: { Self.refMatches($0, target: ref) })
        }
        let expectedGeneration = latestGenerationByTabID[tabID]
        let resolvedRef = matchedRef?.raw ?? ref
        let mutates = !["hover", "focus", "scroll"].contains(action)
        let actionRoles: Set<String> = ["button", "link", "menuitem", "option", "tab"]
        let buttonName =
            matchedRef.flatMap {
                $0.isSubmitLike || actionRoles.contains($0.role.lowercased()) ? $0.name : nil
            } ?? ""
        let targetName = (action == "click" || action == "press") ? (matchedRef?.name ?? "") : buttonName
        let isIrreversible = mutates && Self.grantsAccessOrDeletesAccount(targetName: buttonName)
        let activates = action == "click" || keys?.activates == true
        let isSubmit =
            mutates
            && (Self.isSubmitSendOrDelete(
                action: action, ref: resolvedRef, targetName: targetName, text: text,
                isLink: matchedRef?.role.lowercased() == "link")
                || matchedRef?.isSubmitLike == true
                // Nothing is known of a control the page doesn't list.
                || (activates && matchedRef == nil)
                || (keys?.sends == true && matchedRef.map(Self.sendsOnEnter) == true))
        let targetOrigin = Self.strictCanonicalOrigin(forURLString: tabURL)
        if mutates {
            // A link opens the address it names, like browser_navigate.
            let link = activates ? matchedRef?.href.flatMap(URL.init(string:)) : nil
            if let link, link.scheme?.hasPrefix("http") == true, opensNewSite(Self.canonicalOrigin(for: link)) {
                try await authorizeOutboundURL(link, toolName: toolName, context: context)
            }
            let control = matchedRef.map {
                AgentPaymentCheck.Control(name: $0.name, role: $0.role, isSubmit: $0.isSubmitLike)
            }
            var pays = false
            var amount: String?
            if ["click", "press", "submit"].contains(action) {
                let check = await paymentCheck(tabID: tabID, tabURL: tabURL, bridge: bridge)
                pays =
                    (check ?? AgentPaymentCheck(url: tabURL, title: "", text: "", hasCardFields: false))
                    .pays(action: action, text: text, control: control)
                    || link.map(AgentPaymentCheck.pays(opening:)) == true
                amount = pays ? check?.amount : nil
            }
            // Signing in or signing up with one's own address is what the field is for.
            let isOwnAddress =
                Self.isAddress(text) && matchedRef.map { Self.takesAddress($0.name) } == true
            let carried =
                action == "upload" || isOwnAddress
                ? nil : signedInTextCarried(by: [text ?? ""], to: targetOrigin, target: targetOrigin ?? domain)
            let downloads = action == "click" && Self.downloads(matchedRef)
            let request = AgentApprovalRequest(
                toolName: toolName, domain: domain,
                actionSummary: pays
                    ? Self.paymentApprovalTitle(amount: amount, targetName: matchedRef?.name, domain: domain)
                    : downloads
                        ? "Download “\(matchedRef?.name ?? "")” from \(domain)"
                        : Self.humanActionApprovalTitle(
                            action: action, targetName: matchedRef?.name, domain: domain,
                            isIrreversible: isIrreversible),
                reversibility: pays || isIrreversible ? .irreversible : .siteCanUndo,
                tabID: tabID, ref: resolvedRef, detail: carried == nil ? nil : text, targetOrigin: targetOrigin,
                kind: pays ? .pay : downloads ? .download : isIrreversible || isSubmit ? .submit : .fill,
                opensNewSite: opensNewSite(targetOrigin), signedInTextSource: carried?.site,
                reason: carried?.reason(to: domain))
            if pays || isIrreversible || isSubmit || downloads {
                try await requireHighImpactGrant(request, tabID: tabID, ref: resolvedRef, context: context)
            } else if try await authorize(request, asksAlways: false, context: context) {
                if let targetOrigin { approvedOrigins.insert(targetOrigin) }
            }
            if let carried, let targetOrigin {
                approvedTextRoutes.insert(TextRoute(source: carried.site, target: targetOrigin))
            }
        }
        if matchedRef?.isSensitive == true {
            markCredentialed(origin: targetOrigin)
        }
        try await checkStillAllowed(toolName, context: context)
        try await refuseTakenOut(tabID)
        let result = try await bridge.act(
            tabID: tabID, ref: resolvedRef, action: action, text: text, clearFirst: clearFirst,
            expectedGeneration: expectedGeneration)
        if result.ok { invalidatePendingGrantsOnMutation() }
        return result
    }

    /// The tab `args` name, or the one the turn works in. `uses` is the context of a call that acts in the tab, which
    /// only the agent's own tabs and the ones the person let it use take; reading asks for less.
    private func resolveAndAuthorizeTabID(
        from args: [String: Any], bridge: any OhmBrowserBridge, uses context: AgentPolicyContext? = nil
    ) async throws -> UUID {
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
        } else if context != nil, personRequest != nil,
            let own = await bridge.listTabs(includePrivate: false).last(where: \.isAgentTab)
        {
            candidateID = own.id
        } else if let active = await bridge.activeTabID() {
            candidateID = active
        } else {
            throw AgentDispatchError.noTabSelected
        }
        let tab = try await readableTab(candidateID, bridge: bridge)
        guard personRequest != nil else {
            if !attachedTabIDs.isEmpty && !attachedTabIDs.contains(candidateID) {
                throw AgentDispatchError.tabOutOfScope(tabID: candidateID)
            }
            return candidateID
        }
        var gate = AgentTabGate()
        gate.look(
            isOwn: tab.isAgentTab || hiddenCopyIDs.contains(tab.id),
            isGranted: grantedTabIDs.contains(tab.id) || asksFor(tab), personAskedToSee: asksToSee(), isTakenOut: false)
        if gate.use() { return candidateID }
        guard let context else {
            // With nothing attached the agent may read the person's tabs to find what they mean.
            guard grantedTabIDs.isEmpty else { throw AgentDispatchError.tabOutOfScope(tabID: candidateID) }
            return candidateID
        }
        let name = tab.title.isEmpty ? URL(string: tab.urlString)?.host ?? "tab" : tab.title
        guard !(await context.currentPermissions().hasFullAccess) else {
            throw AgentDispatchError.blockedByPolicy(
                "“\(name)” is the user's own tab, and they didn't attach or mention it. Open the page in your own tab with browser_open; it shares their sign-ins."
            )
        }
        try await authorize(
            AgentApprovalRequest(
                toolName: "browser_act", domain: URL(string: tab.urlString)?.host ?? "",
                actionSummary: "Use your tab “\(name)”", reversibility: .irreversible, tabID: tab.id,
                targetOrigin: Self.strictCanonicalOrigin(forURLString: tab.urlString), kind: .submit,
                reason: "Ask works in tabs of its own unless you let it use one of yours."),
            asksAlways: true, context: context)
        grantedTabIDs.insert(tab.id)
        return candidateID
    }

    /// The open tab `id`, unless it is private or the person took it out of the chat.
    func readableTab(_ id: UUID, bridge: any OhmBrowserBridge) async throws -> AgentTabSummary {
        try await refuseTakenOut(id)
        guard let tab = await bridge.listTabs(includePrivate: false).first(where: { $0.id == id && !$0.isPrivate })
        else { throw AgentDispatchError.privateSpaceReadBlocked }
        Self.reachedTabs?.ids.withLock { _ = $0.insert(id) }
        return tab
    }

    private func refuseTakenOut(_ id: UUID) async throws {
        var gate = AgentTabGate()
        gate.look(
            isOwn: false, isGranted: false, personAskedToSee: false,
            isTakenOut: await bridge?.takenOutTabs().contains(id) ?? false)
        guard gate.read() else { throw AgentDispatchError.tabTakenOut }
    }

    /// Whether a tab the agent may use comes forward.
    private func mayShow() -> Bool {
        var gate = AgentTabGate()
        gate.look(isOwn: true, isGranted: false, personAskedToSee: asksToSee(), isTakenOut: false)
        return gate.show()
    }

    /// Whether the person's request asks to be shown a page. An agent Ohm hears no person of decides itself.
    private func asksToSee() -> Bool {
        guard let personRequest else { return true }
        let words = Self.wordBoundaryText(personRequest)
        return [
            "take me to", "take me there", "bring me to", "show me", "let me see", "switch to", "go to my", "jump to",
            "bring up", "bring it up", "pull up", "open it for me", "open them for me", "focus",
        ].contains { words.contains(" \($0) ") }
    }

    /// Whether the person's request names `tab`: its site, its title, or their tabs as such.
    private func asksFor(_ tab: AgentTabSummary) -> Bool {
        guard let personRequest else { return false }
        let words = Self.wordBoundaryText(personRequest)
        let names = { (phrases: [String]) in phrases.contains { words.contains(" \($0) ") } }
        if names(["my tabs", "all tabs", "open tabs", "other tabs"]) { return true }
        if tab.isActive, names(["this tab", "this page", "current tab", "current page"]) { return true }
        let site = URL(string: tab.urlString).map { PublicSuffix.etldPlusOne(for: $0) } ?? ""
        let label = site.split(separator: ".").first.map(String.init) ?? ""
        let title = Self.wordBoundaryText(tab.customTitle ?? tab.title)
        guard words.contains(" tab ") || words.contains(" tabs ") || words.contains(" my ") else { return false }
        return label.count > 2 && words.contains(" \(label) ") || title.count > 6 && words.contains(title)
    }

    private func resolveTabURLString(tabID: UUID, bridge: any OhmBrowserBridge) async -> String {
        let tabs = await bridge.listTabs(includePrivate: false).filter { !$0.isPrivate }
        return tabs.first(where: { $0.id == tabID })?.urlString ?? ""
    }

    private func readApprovedNote(id: String, path: String?, vault: MemoryVault, access: MemoryAccessContext)
        async throws -> String
    {
        guard let file = try await vault.readApprovedNote(blockID: id, context: access),
            path == nil || file.path.relativePath == path
        else {
            throw AgentDispatchError.invalidArguments("No approved memory note \(path ?? id) in this Space")
        }
        return encodeJSON([
            "id": file.metadata.id, "path": file.path.relativePath, "title": file.title, "content": file.body,
        ])
    }

    private func settleAfterAction(mayNavigate: Bool, tabID: UUID, bridge: any OhmBrowserBridge) async {
        guard mayNavigate else { return }
        try? await Task.sleep(nanoseconds: 15_000_000)
        await bridge.waitForNavigationSettle(tabID: tabID, timeoutMs: 1_500)
    }

    // MARK: - Static Utilities

    /// What `AgentPaymentCheck` needs of a page: its title and headings, its text, and whether it takes a card, in its
    /// own fields or a payment provider's frame.
    public static let paymentPageQuery = """
        (() => {
          const text = (document.body?.innerText || '').slice(0, 60000);
          const title = [document.title, ...Array.from(document.querySelectorAll('h1,h2,[role=dialog] h3'))
            .slice(0, 8).map((h) => h.innerText || '')].join(' ').slice(0, 1000);
          const card = /cc-(number|csc|exp)|card.?(number|num|cvc|cvv|code)|cvv|cvc|security.?code/i;
          const shown = (el) => !!(el.offsetWidth || el.offsetHeight || el.getClientRects().length);
          const fields = Array.from(document.querySelectorAll('input')).some((el) => shown(el) && card.test(
            [el.autocomplete, el.name, el.id, el.placeholder, el.getAttribute('aria-label') || ''].join(' ')));
          const frames = Array.from(document.querySelectorAll('iframe')).some((el) => shown(el) &&
            /js\\.stripe\\.com\\/v3\\/elements|elements-inner-(card|payment)|braintree|adyen|checkoutshopper|card.*(number|input)|secure payment/i
              .test((el.src || '') + ' ' + (el.title || '') + ' ' + (el.name || '')));
          return JSON.stringify({ title, text, hasCardFields: fields || frames });
        })()
        """

    /// Asks the person for a sign-in only they can do.
    public static let signInTool = "browser_wait_for_sign_in"
    private static let signInPollInterval: Duration = .seconds(1)

    /// "yes" while the page takes a password or a code, or its address is a step of signing in, and "no" after.
    public static let signInPageQuery = """
        (() => {
          if (document.readyState === 'loading') return 'yes';
          const shown = (el) => !!(el.offsetWidth || el.offsetHeight || el.getClientRects().length);
          const field = Array.from(document.querySelectorAll('input')).some((el) => shown(el) && (el.type === 'password'
            || /username|current-password|one-time-code|webauthn/.test(el.autocomplete || '')
            || /\\b(otp|totp|2fa|mfa|passcode|verification.?code)\\b/i.test([el.name, el.id].join(' '))));
          const step = /(^|[\\/._-])(log-?in|sign-?in|signon|sso|saml2?|oauth2?|authorize|auth|challenge|2fa|mfa|two-?factor|verify|identifier|checkpoint)([\\/._-]|$)/i;
          return field || step.test(location.pathname) || /^(login|signin|sso|auth|accounts|idp)\\./i.test(location.hostname)
            ? 'yes' : 'no';
        })()
        """

    public static func safeEvaluateExpression(for query: String) -> String? {
        switch query {
        case "sign_in_page": signInPageQuery
        case "title": "document.title || ''"
        case "url": "location.href || ''"
        case "selection": "(window.getSelection ? String(window.getSelection()) : '')"
        case "headings":
            "JSON.stringify(Array.from(document.querySelectorAll('h1,h2,h3,h4,h5,h6')).slice(0,50).map(h => (h.innerText || h.textContent || '').trim()).filter(Boolean))"
        case "status_text":
            "JSON.stringify(Array.from(document.querySelectorAll('[role=status],[role=alert],[aria-live]')).slice(0,20).map(el => (el.innerText || el.textContent || '').trim()).filter(Boolean))"
        case "visible_text":
            "(document.body && document.body.innerText ? document.body.innerText.replace(/\\s+/g, ' ').trim().slice(0, 4000) : '')"
        case "links_count": "String(document.querySelectorAll('a[href]').length)"
        case "payment_page": paymentPageQuery
        default: nil
        }
    }

    /// Whether a button lets another service into an account, or deletes one. Its own name decides: the site's address
    /// and a typed text say nothing about what a press does. Payments are `AgentPaymentCheck`'s.
    static func grantsAccessOrDeletesAccount(targetName: String) -> Bool {
        let words = wordBoundaryText(targetName)
        return ["authorize", "grant access", "allow access", "delete account", "close account"]
            .contains { words.hasPrefix(" \($0) ") } || words.contains(" delete my account ")
    }

    private static func isAddress(_ text: String?) -> Bool {
        text?.range(of: #"^\s*[^\s@]+@[^\s@]+\.[^\s@]+\s*$"#, options: .regularExpression) != nil
    }

    private static func takesAddress(_ field: String) -> Bool {
        let words = wordBoundaryText(field)
        return ["email", "e mail", "username", "user name", "login"].contains { words.contains(" \($0) ") }
    }

    /// Whether pressing `ref` saves a file.
    static func downloads(_ ref: PageRef?) -> Bool {
        guard let ref else { return false }
        if wordBoundaryText(ref.name).hasPrefix(" download ") { return true }
        let file = ref.href.flatMap(URL.init(string:))?.pathExtension.lowercased() ?? ""
        return [
            "zip", "dmg", "pkg", "exe", "msi", "tar", "gz", "7z", "rar", "iso", "apk", "csv", "xls", "xlsx", "doc",
            "docx", "ppt", "pptx", "ics",
        ].contains(file)
    }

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

    public static func isLocalDevelopmentURL(_ url: URL?) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "file" { return true }
        guard scheme == "http" || scheme == "https" else { return false }
        let host = (url.host ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host.hasSuffix(".localhost") || host == "::1" { return true }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        return octets.count == 4 && octets.first == "127" && octets.allSatisfy { UInt8($0) != nil }
    }

    public static func callSignature(name: String, argumentsJSON: String) -> String {
        let normalized: String = {
            guard let data = argumentsJSON.data(using: .utf8),
                let obj = try? JSONSerialization.jsonObject(with: data),
                JSONSerialization.isValidJSONObject(obj),
                let sorted = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
            else {
                return argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return String(decoding: sorted, as: UTF8.self)
        }()
        let digest = SHA256.hash(data: Data("\(name)|\(normalized)".utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func isSensitiveURL(_ url: URL) -> Bool {
        let host = (url.host ?? "").lowercased()
        if host.hasPrefix("docs.") || host.hasPrefix("developer.") || host.hasPrefix("developers.")
            || host.hasSuffix(".readthedocs.io") || host == "en.wikipedia.org"
        {
            return false
        }
        let sensitive: Set<String> = [
            "checkout", "oauth", "oauth2", "authorize", "pay", "payment", "payments", "billing",
        ]
        return url.pathComponents.contains { sensitive.contains($0.lowercased()) }
    }

    static func rawTabID(_ args: [String: Any]) -> String? {
        (args["tabID"] ?? args["tabId"] ?? args["tab_id"]) as? String
    }

    static func compactPageExcerpt(
        _ paragraphs: [String],
        maxChars: Int = 4000,
        footer: String = "[excerpt truncated; call browser_read for full page]"
    ) -> String? {
        guard maxChars > 0 else { return nil }
        let cleaned = paragraphs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return nil }
        let full = cleaned.joined(separator: "\n\n")
        guard full.count > maxChars else { return full }
        let budget = maxChars - footer.count - 2
        guard budget > 0 else { return String(full.prefix(maxChars)) }

        var kept: [String] = []
        var used = 0
        for paragraph in cleaned {
            let extra = kept.isEmpty ? paragraph.count : (2 + paragraph.count)
            if used + extra <= budget {
                kept.append(paragraph)
                used += extra
            } else {
                break
            }
        }
        if kept.isEmpty, let first = cleaned.first {
            let prefix = first.prefix(budget)
            let clipped = prefix.lastIndex(where: \.isWhitespace).map { prefix[..<$0] } ?? prefix
            let trimmed = String(clipped).trimmingCharacters(in: .whitespacesAndNewlines)
            kept.append(trimmed.isEmpty ? String(prefix) : trimmed)
        }
        return kept.joined(separator: "\n\n") + "\n\n" + footer
    }

    private static func readPageWithTimeout(
        bridge: any OhmBrowserBridge,
        tabID: UUID,
        timeout: Duration
    ) async -> AgentPageReadResult? {
        final class RaceState: Sendable {
            private struct State {
                var cancelled = false
                var done = false
                var continuation: CheckedContinuation<AgentPageReadResult?, Never>?
                var reader: Task<Void, Never>?
                var timer: Task<Void, Never>?
            }

            private let lock = Mutex(State())

            func installContinuation(_ continuation: CheckedContinuation<AgentPageReadResult?, Never>) -> Bool {
                let shouldResumeNil = lock.withLock { state -> Bool in
                    if state.cancelled || state.done {
                        state.done = true
                        return true
                    }
                    state.continuation = continuation
                    return false
                }
                if shouldResumeNil {
                    continuation.resume(returning: nil)
                    return false
                }
                return true
            }

            func installTasks(reader: Task<Void, Never>, timer: Task<Void, Never>) {
                let cancelNow = lock.withLock { state -> Bool in
                    if state.done || state.cancelled { return true }
                    state.reader = reader
                    state.timer = timer
                    return false
                }
                if cancelNow {
                    reader.cancel()
                    timer.cancel()
                }
            }

            func complete(with value: AgentPageReadResult?) {
                let pending = lock.withLock {
                    state -> (
                        CheckedContinuation<AgentPageReadResult?, Never>?,
                        Task<Void, Never>?,
                        Task<Void, Never>?
                    ) in
                    guard !state.done else { return (nil, nil, nil) }
                    state.done = true
                    let out = (state.continuation, state.reader, state.timer)
                    state.continuation = nil
                    state.reader = nil
                    state.timer = nil
                    return out
                }
                pending.1?.cancel()
                pending.2?.cancel()
                pending.0?.resume(returning: value)
            }

            func cancel() {
                let pending = lock.withLock {
                    state -> (
                        CheckedContinuation<AgentPageReadResult?, Never>?,
                        Task<Void, Never>?,
                        Task<Void, Never>?
                    ) in
                    state.cancelled = true
                    guard state.continuation != nil, !state.done else { return (nil, nil, nil) }
                    state.done = true
                    let out = (state.continuation, state.reader, state.timer)
                    state.continuation = nil
                    state.reader = nil
                    state.timer = nil
                    return out
                }
                pending.1?.cancel()
                pending.2?.cancel()
                pending.0?.resume(returning: nil)
            }
        }

        let state = RaceState()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard state.installContinuation(continuation) else { return }
                let reader = Task {
                    let result = try? await bridge.readPage(tabID: tabID)
                    state.complete(with: result)
                }
                let timer = Task {
                    try? await Task.sleep(for: timeout)
                    state.complete(with: nil)
                }
                state.installTasks(reader: reader, timer: timer)
            }
        } onCancel: {
            state.cancel()
        }
    }

    static func compactSnapshotTree(
        _ tree: String, maxChars: Int = 4000, footer: String = "... (truncated; call browser_snapshot for full tree)"
    ) -> String {
        guard tree.count > maxChars else { return tree }
        let prefix = tree.prefix(max(0, maxChars - footer.count - 1))
        let kept = prefix.lastIndex(of: "\n").map { prefix[..<$0] } ?? prefix
        return String(kept) + "\n" + footer
    }

    static func humanSensitiveURLApprovalTitle(for url: URL) -> String {
        let host = (url.host?.isEmpty == false ? url.host : nil) ?? "this site"
        let lower = url.path.lowercased()
        if lower.contains("checkout") || lower.contains("pay") || lower.contains("billing") {
            return "Open checkout on \(host)"
        }
        if lower.contains("login") || lower.contains("signin") || lower.contains("oauth") || lower.contains("auth") {
            return "Open the sign-in page on \(host)"
        }
        return "Open \(host)"
    }

    static func paymentApprovalTitle(amount: String?, targetName: String?, domain: String) -> String {
        let site = domain.isEmpty ? "this site" : domain
        let name = targetName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let press = name.isEmpty ? "" : " (“\(name)”)"
        return amount.map { "Pay \($0) on \(site)\(press)" } ?? "Pay on \(site)\(press)"
    }

    static func humanActionApprovalTitle(action: String, targetName: String?, domain: String, isIrreversible: Bool)
        -> String
    {
        let host = domain.isEmpty ? "this site" : domain
        let cleanTarget = targetName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if isIrreversible
            && (cleanTarget.isEmpty || cleanTarget.lowercased().contains("order")
                || cleanTarget.lowercased().contains("pay") || cleanTarget.lowercased().contains("checkout"))
        {
            return "Place order on \(host)"
        }
        let targetClause = cleanTarget.isEmpty ? "" : " \u{201C}\(cleanTarget)\u{201D}"
        switch action.lowercased() {
        case "click": return cleanTarget.isEmpty ? "Continue on \(host)" : "Click\(targetClause) on \(host)"
        case "type", "fill": return cleanTarget.isEmpty ? "Type on \(host)" : "Type into\(targetClause) on \(host)"
        case "submit", "press": return cleanTarget.isEmpty ? "Submit on \(host)" : "Submit\(targetClause) on \(host)"
        default: return cleanTarget.isEmpty ? "Continue on \(host)" : "Use\(targetClause) on \(host)"
        }
    }

    private static func refMatches(_ candidate: PageRef, target: String) -> Bool {
        if candidate.raw == target { return true }
        if candidate.frameID == 0 { return "e\(candidate.elementIndex)" == target }
        return "f\(candidate.frameID)e\(candidate.elementIndex)" == target
    }

    /// Whether a control's name says it sends, deletes or commits something, wherever in the name: "Yes, delete this
    /// repository". A link's name is often a title, so only its first words count.
    static func isSubmitSendOrDelete(
        action: String, ref: String, targetName: String? = nil, text: String?, isLink: Bool = false
    ) -> Bool {
        let words = wordBoundaryText(targetName ?? "")
        let verbs = [
            "submit", "resubmit", "send", "resend", "post", "repost", "publish", "delete", "remove", "confirm", "pay",
            "buy", "sign in", "log in", "sign up", "trash", "erase", "discard", "destroy", "wipe", "uninstall",
            "deactivate", "revoke", "unsubscribe", "transfer", "leave", "reset", "approve", "merge", "invite",
            "purchase", "subscribe", "donate", "register", "create account", "place order", "apply now",
            "cancel subscription", "cancel membership", "cancel plan", "cancel order", "end subscription",
        ]
        return action == "submit" || verbs.contains { isLink ? words.hasPrefix(" \($0) ") : words.contains(" \($0) ") }
    }

    /// Whether Enter in the field sends what it holds, as in a chat or a form. A search only looks something up.
    private static func sendsOnEnter(_ field: PageRef) -> Bool {
        let role = field.role.lowercased()
        guard field.isEditable || ["textbox", "combobox", "spinbutton"].contains(role) else { return false }
        let words = wordBoundaryText(field.name)
        return role != "searchbox" && !["search", "find", "filter"].contains { words.contains(" \($0) ") }
    }

    private static func isCredentialedContent(urlString: String, title: String, body: String) -> Bool {
        let lowerURL = urlString.lowercased()
        let urlSignals = [
            "/account", "/billing", "/checkout", "/oauth", "/authorize", "/login", "/signin", "/sign-in", "/bank",
            "/wallet", "/settings/security", "/admin",
        ]
        if urlSignals.contains(where: { lowerURL.contains($0) }) { return true }
        let combined = "\(title) \(body)".lowercased()
        if combined.contains(ProbeScript.redactedPlaceholder.lowercased()) { return true }
        return ["password", "one-time-code", "cc-number", "bearer ", "api_key", "secret_key", "session_token"].contains
        { combined.contains($0) }
    }

    private static func redactTelemetry(_ text: String) -> String {
        MemoryRiskScanner.scrubSecrets(SecretRedactor.redact(text)).scrubbed
    }

    private func recordPageRead(_ page: AgentPageReadResult) {
        let pageOrigin = Self.strictCanonicalOrigin(forURLString: page.url)
        recordReadOrigin(pageOrigin)
        if Self.isCredentialedContent(
            urlString: page.url, title: page.title, body: page.paragraphs.joined(separator: " "))
        {
            markCredentialed(origin: pageOrigin)
        }
        recordSignedInText(
            page.paragraphs.joined(separator: "\n"), url: page.url, origin: pageOrigin, links: page.links.map(\.url),
            isSensitive: false)
    }

    /// Keeps what a page shows someone signed in, for `SignedInTextLedger`. A way to sign out says so as well as the
    /// signs `isCredentialedContent` reads.
    private func recordSignedInText(
        _ text: String, url: String, origin: String?, links: [String], isSensitive: Bool
    ) {
        guard let origin else { return }
        let lower = text.lowercased()
        let signedIn =
            isSensitive || credentialedOrigins.contains(origin)
            || Self.isCredentialedContent(urlString: url, title: "", body: text)
            || ["sign out", "log out", "logout", "signed in as"].contains { lower.contains($0) }
        if signedIn { signedInText.record(text, from: origin, links: links) }
    }

    private func recordReadOrigin(_ origin: String?) {
        scopeTaintGate.markReadUntrusted()
        if let origin {
            lastReadOrigin = origin
        }
    }

    private func markCredentialed(origin: String?) {
        scopeTaintGate.markReadCredentialed()
        if let origin, let canonical = Self.strictCanonicalOrigin(forURLString: origin) {
            credentialedOrigins.insert(canonical)
        }
    }

    /// Monotonic credentialed provenance: once any credentialed origin has been read, touching or
    /// focusing another origin cannot erase prior origins, so any write to a different origin
    /// deterministically surfaces a foreign credentialed source.
    private func credentialedSourceOrigin(forTargetOrigin targetOrigin: String?) -> String? {
        let sorted = credentialedOrigins.sorted()
        if let targetOrigin, let foreign = sorted.first(where: { $0 != targetOrigin }) {
            return foreign
        }
        return sorted.first
    }

    private static func strictCanonicalOrigin(for url: URL) -> String? {
        guard let origin = ProbeScript.originString(for: url), origin != "null" else { return nil }
        return origin.lowercased()
    }

    private static func strictCanonicalOrigin(forURLString raw: String) -> String? {
        guard let url = URL(string: raw) else { return nil }
        return strictCanonicalOrigin(for: url)
    }

    private static func canonicalOrigin(for url: URL) -> String? {
        if let origin = strictCanonicalOrigin(for: url) { return origin }
        return url.host?.lowercased()
    }

    private static func isJSONBoolean(_ value: Any?) -> Bool {
        guard let value else { return false }
        if type(of: value) == Bool.self { return true }
        if let number = value as? NSNumber {
            return CFGetTypeID(number) == CFBooleanGetTypeID()
        }
        return false
    }

    static func intArg(_ value: Any?) -> Int? {
        if isJSONBoolean(value) { return nil }
        if let i = value as? Int { return i }
        if let d = value as? Double {
            guard d.isFinite, d >= Double(Int.min), d < Double(Int.max) else { return nil }
            return Int(d)
        }
        if let n = value as? NSNumber {
            let d = n.doubleValue
            guard d.isFinite, d >= Double(Int.min), d < Double(Int.max) else { return nil }
            return Int(d)
        }
        if let s = value as? String {
            return Int(s.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    static func doubleArg(_ value: Any?) -> Double? {
        if isJSONBoolean(value) { return nil }
        if let d = value as? Double { return d.isFinite ? d : nil }
        if let i = value as? Int { return Double(i) }
        if let n = value as? NSNumber {
            let d = n.doubleValue
            return d.isFinite ? d : nil
        }
        if let s = value as? String {
            guard let d = Double(s.trimmingCharacters(in: .whitespacesAndNewlines)), d.isFinite else { return nil }
            return d
        }
        return nil
    }

    static func listLimit(_ value: Any?) -> Int {
        min(max(intArg(value) ?? 50, 1), 500)
    }

    private func decodeArguments(_ raw: String) throws -> [String: Any] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [:] }
        guard let data = trimmed.data(using: .utf8),
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            throw AgentDispatchError.invalidArguments("Arguments must be a JSON object")
        }
        return obj
    }

    private func encodeCodable<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private nonisolated func encodeJSON(_ dict: [String: Any]) -> String {
        OhmJSON.string(dict)
    }
}
