import Foundation
import OhmCore

/// Remembers the effort each model was last given, per Mac and provider, on this device.
extension AskSessionStore {
    // MARK: - Actions - Effort Memory

    /// The effort a new choice of `model` starts at: the one it was last given here, then `setting`, then its own
    /// default. A level the model no longer offers counts for nothing.
    func effort(
        for model: BrowserAskModel, of providerID: String, on hostID: UUID?, setting: String? = nil
    ) -> String? {
        [modelEfforts[effortKey(modelID: model.id, providerID: providerID, hostID: hostID)], setting]
            .compactMap(\.self).first { level in model.efforts.contains { $0.id == level } } ?? model.defaultEffortID
    }

    /// The same for a model known only by its ID, and `setting` itself until its Mac says what the model offers.
    func effort(
        forModelID modelID: String?, of providerID: String?, on hostID: UUID?, setting: String? = nil
    ) -> String? {
        guard let providerID,
            let model = provider(providerID, for: hostID)?.models.first(where: { $0.id == modelID })
        else { return setting }
        return effort(for: model, of: providerID, on: hostID, setting: setting)
    }

    func rememberEffort(_ effortID: String, for modelID: String, of providerID: String, on hostID: UUID?) {
        let key = effortKey(modelID: modelID, providerID: providerID, hostID: hostID)
        if modelEfforts[key] != effortID { modelEfforts[key] = effortID }
    }

    /// Has an effort set in Settings replace the one remembered for the model it applies to, once its Mac took it.
    func rememberEffort(
        setBy patch: RemoteProviderSettingsPatch, in snapshot: RemoteProviderSettingsSnapshot, on hostID: UUID?
    ) {
        guard let effortID = patch.defaultEffortID, let providerID = patch.providerID,
            let model = snapshot.providers.first(where: { $0.id == providerID })?.startingModel
        else { return }
        rememberEffort(effortID, for: model.id, of: providerID, on: hostID)
    }

    private func effortKey(modelID: String, providerID: String, hostID: UUID?) -> String {
        "\(hostID?.uuidString ?? "local")|\(providerID)|\(modelID)"
    }
}
