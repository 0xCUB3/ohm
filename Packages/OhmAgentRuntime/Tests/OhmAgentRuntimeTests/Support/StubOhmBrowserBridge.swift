import CoreGraphics
import Foundation
import OhmCore
import OhmPageProbe

@testable import OhmAgentRuntime

/// Shared test-double protocol supplying default no-op/throwing implementations for every required
/// `OhmBrowserBridge` method so individual test mocks only override what their test exercises.
protocol StubOhmBrowserBridge: OhmBrowserBridge {}

extension StubOhmBrowserBridge {
    func listTabs(includePrivate: Bool) async -> [AgentTabSummary] { [] }
    func activeTabID() async -> UUID? { nil }
    func openTab(url: URL, background: Bool) async throws -> AgentTabSummary {
        throw BrowserBridgeError.noActiveTab
    }
    func closeTab(id: UUID) async -> Bool { false }
    func focusTab(id: UUID) async -> Bool { false }
    func switchEngine(tabID: UUID, compatibility: Bool) async -> Bool { false }
    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?, rootRef: String?)
        async throws -> AgentSnapshotResult
    {
        throw BrowserBridgeError.noActiveTab
    }
    func readPage(tabID: UUID, options: AgentPageReadOptions) async throws -> AgentPageReadResult {
        throw BrowserBridgeError.noActiveTab
    }
    func act(
        tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool, expectedGeneration: Int?,
        place: AgentActPlace
    ) async throws -> AgentActResult {
        throw BrowserBridgeError.noActiveTab
    }
    func screenshot(tabID: UUID, annotated: Bool, fullPage: Bool) async throws -> Data { Data() }
    func evaluateReadOnly(tabID: UUID, expression: String) async throws -> String { "" }
}

extension PageRef {
    static func test(
        index: Int,
        generation: Int = 1,
        frameID: Int = 0,
        role: String,
        name: String,
        tag: String? = nil,
        rect: CGRect? = nil,
        origin: String = "https://app.example",
        isSensitive: Bool = false,
        isEditable: Bool? = nil,
        isSubmitLike: Bool = false,
        href: String? = nil
    ) -> PageRef {
        PageRef(
            raw: "g\(generation)-f\(frameID)-e\(index)",
            generation: generation,
            frameID: frameID,
            elementIndex: index,
            role: role,
            name: name,
            tag: tag ?? (role == "textbox" ? "input" : "div"),
            rect: rect ?? CGRect(x: 10, y: 10 + (index - 1) * 40, width: role == "textbox" ? 160 : 80, height: 32),
            fingerprint: "\(role)|\(name)",
            origin: origin,
            isSensitive: isSensitive,
            isEditable: isEditable ?? (role == "textbox"),
            isSubmitLike: isSubmitLike,
            href: href
        )
    }
}
