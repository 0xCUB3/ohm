import Foundation

extension ScriptDialogAsked: CorePromptChange {
    @MainActor func present(on host: any CorePromptHost) {
        host.ask(self)
    }
}
