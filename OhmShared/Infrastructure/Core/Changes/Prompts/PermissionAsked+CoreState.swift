import Foundation

extension PermissionAsked: CorePromptChange {
    @MainActor func present(on host: any CorePromptHost) {
        host.ask(self)
    }
}
