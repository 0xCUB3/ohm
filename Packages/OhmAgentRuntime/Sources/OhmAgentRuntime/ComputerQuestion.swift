import Foundation

/// A Mac app an agent wants to use, as it is rather than as the agent called it.
public struct ComputerApp: Sendable, Hashable, Codable {
    // MARK: - Variables

    public let name: String
    public let bundleID: String

    // MARK: - Initializers

    public init(name: String, bundleID: String) {
        self.name = name
        self.bundleID = bundleID
    }
}

/// A permission macOS holds, which only the person can give.
public enum ComputerPermission: String, Sendable, Hashable, Codable {
    case accessibility, screenRecording

    public var settingsPath: String {
        switch self {
        case .accessibility:
            if #available(macOS 27, *) {
                return "System Settings > Privacy & Security > Device Control and Data Access"
            }
            return "System Settings > Privacy & Security > Accessibility"
        case .screenRecording:
            return "System Settings > Privacy & Security > Screen & System Audio Recording"
        }
    }

    public var missingGuidance: String {
        switch self {
        case .accessibility:
            "Accessibility permission still isn't granted in \(settingsPath). Enable Ohm there and control will continue automatically."
        case .screenRecording:
            "Screen & System Audio Recording permission still isn't granted in \(settingsPath). Enable Ohm there, then quit and reopen Ohm before retrying."
        }
    }
}

/// What the person is asked before an agent uses an app.
public struct ComputerQuestion: Sendable, Hashable, Codable {
    // MARK: - Types

    public enum Subject: Sendable, Hashable, Codable {
        /// To use the app at all.
        case use
        /// To give Ohm what macOS asks for to use it.
        case permission(ComputerPermission)
    }

    // MARK: - Variables

    public let app: ComputerApp
    public let subject: Subject
    /// The chat, or the connected agent, that asks. An answer for it holds as long as it does.
    public let chatID: UUID
}

/// What an action is about to reach, found again for every action.
public struct ComputerTarget: Sendable, Equatable {
    // MARK: - Variables

    public let app: ComputerApp
    public let protection: BrowserComputerAppProtection
    /// What macOS doesn't allow yet and this action takes.
    public let missing: ComputerPermission?
    /// The names of the controls the action would press.
    public let presses: [String]
    /// Whether the action may buy or pay for something.
    public let pays: Bool

    // MARK: - Initializers

    public init(
        app: ComputerApp, protection: BrowserComputerAppProtection, missing: ComputerPermission? = nil,
        presses: [String] = [], pays: Bool = false
    ) {
        self.app = app
        self.protection = protection
        self.missing = missing
        self.presses = presses
        self.pays = pays
    }

    /// The app as the agent names it, for a bridge that can't look.
    init(_ arguments: [String: JSONValue]) {
        let name = arguments["app"]?.stringValue
        let bundleID = arguments["bundleId"]?.stringValue
        self.init(
            app: ComputerApp(name: name ?? bundleID ?? "", bundleID: bundleID ?? name ?? ""),
            protection: BrowserComputerAppProtection(bundleID: bundleID, appName: name))
    }
}

/// An agent at work in an app, for the person to see and stop.
public struct ComputerUse: Sendable {
    // MARK: - Variables

    public let app: ComputerApp
    public let chatID: UUID
    /// Ends the agent's use of every app before its next action, and its task with it.
    public let stop: @Sendable () async -> Void
}

extension OhmBrowserBridge {
    public func showComputerUse(_ use: ComputerUse) async {}
    public func endComputerUse(chatID: UUID) async {}
    public func releaseComputerFront() async {}
    public func computerTarget(
        action: BrowserComputerAction, arguments: [String: JSONValue]
    ) async throws -> ComputerTarget? { nil }
    public func grantComputerPermission(_ permission: ComputerPermission) async -> Bool { false }
}
