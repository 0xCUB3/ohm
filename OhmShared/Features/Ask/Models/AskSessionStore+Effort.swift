import Foundation

/// Remembers each model's chosen effort per host and provider. Filled in by W47B.
extension AskSessionStore {
    // MARK: - Actions - Effort Memory

    func effort(for model: BrowserAskModel, of providerID: String, on hostID: UUID?) -> String? {
        model.defaultEffortID
    }

    func rememberEffort(_ effortID: String, for modelID: String, of providerID: String, on hostID: UUID?) {}
}
