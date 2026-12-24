import AppKit
import OhmAgentRuntime

// MARK: - Types

/// The way back from what an agent did, which the window's Undo and the notice share: whichever comes first takes it.
@MainActor
final class OhmAgentUndo {
    // MARK: - Variables

    private var steps: [@MainActor () async -> Void] = []

    // MARK: - Actions

    func add(_ step: @escaping @MainActor () async -> Void) { steps.append(step) }

    func perform() {
        let steps = steps
        self.steps = []
        Task { for step in steps.reversed() { await step() } }
    }
}

extension OhmOhmBrowserBridge {
    // MARK: - Variables

    var offersUndo: Bool { get async { normalWindowModels().first?.pages.presentationWindow?.undoManager != nil } }

    // MARK: - Actions - Undo

    func offerUndo(ofForgetting note: String, bringingBack: @escaping @Sendable () async throws -> Void) async {
        let undo = OhmAgentUndo()
        // The agent may be gone by then, and this bridge with it.
        undo.add { [weak chrome = normalWindowModels().first?.chrome] in
            do { try await bringingBack() } catch {
                chrome?.showNotice(
                    BrowserNotice(
                        message: String(localized: "“\(note)” Couldn’t Be Brought Back"),
                        systemImage: "exclamationmark.triangle"))
            }
        }
        offer(
            undo, named: String(localized: "Forget Memory"), systemImage: "brain",
            message: String(localized: "“\(note)” Forgotten"))
    }

    /// Says `message` in the front window, with a way back that Edit › Undo keeps once the notice is gone.
    func offer(_ undo: OhmAgentUndo, named name: String, systemImage: String, message: String) {
        guard let model = normalWindowModels().first else { return }
        let window = model.pages.presentationWindow
        let undoManager = window?.undoManager
        // The action keeps `undo`, which the undo manager alone would not.
        undoManager?.registerUndo(withTarget: undo) { [undo] _ in MainActor.assumeIsolated { undo.perform() } }
        undoManager?.setActionName(name)
        (window as? BrowserMacWindow)?.undoLeadsPage = true
        model.chrome.showNotice(
            BrowserNotice(
                message: message, systemImage: systemImage,
                action: BrowserNoticeAction(title: String(localized: "Undo")) { [weak undoManager] in
                    undoManager?.removeAllActions(withTarget: undo)
                    undo.perform()
                }))
    }
}
