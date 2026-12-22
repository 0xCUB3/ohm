import OhmCore
import SwiftUI

/// Whose Ask settings a pane shows and changes: one Mac's, or every linked Mac's at once. The Mac, iPhone and iPad
/// panes share it, so each says the same about a Mac that differs or doesn't answer.
@MainActor
struct OrbitAskMacScope {
    // MARK: - Variables

    let ask: AskSessionStore
    let macs: [BrowserLinkedDevice]
    let scope: ProviderSettingsScope
    /// The Mac whose settings All Macs shows and the others are held against, or nil for this one.
    let baseID: UUID?

    /// The settings on screen, as their Mac last gave them.
    var snapshot: RemoteProviderSettingsSnapshot? {
        guard case .linkedMac(let id) = scope else { return ask.settingsSnapshot(for: baseID) }
        return ask.settingsSnapshot(for: id)
    }

    /// The Macs that All Macs would change to match the one it shows.
    private var differing: [(mac: BrowserLinkedDevice, patches: [RemoteProviderSettingsPatch])] {
        guard let base = ask.settingsSnapshot(for: baseID) else { return [] }
        return macs.filter { $0.id != baseID && ask.silence(of: $0.id) == nil }.compactMap { mac in
            let patches = ask.settingsSnapshot(for: mac.id)?.patches(toMatch: base) ?? []
            return patches.isEmpty ? nil : (mac, patches)
        }
    }

    var canMatch: Bool { scope == .allMacs && !differing.isEmpty }

    /// What to know about the Macs a change here reaches, one line for each.
    var notes: [String] {
        switch scope {
        case .thisMac: []
        case .linkedMac(let id):
            if let silence = ask.silence(of: id) {
                [String(localized: "\(silence) Its settings can change once it answers.")]
            } else {
                baseID == nil
                    ? differing.filter { $0.mac.id == id }.map {
                        String(localized: "Differs from this Mac: \(names(of: $0.patches)).")
                    } : []
            }
        case .allMacs:
            macs.compactMap { mac in
                ask.silence(of: mac.id).map { String(localized: "\($0) It keeps its own settings.") }
            } + differing.map { String(localized: "\($0.mac.name) differs: \(names(of: $0.patches)).") }
        }
    }

    // MARK: - Actions

    /// Makes `patch`'s change on every Mac in scope, and returns which kept their settings, if any did.
    func send(_ patch: RemoteProviderSettingsPatch) async -> String? {
        await ask.applyProviderSettings(patch, scope: scope).warningMessage
    }

    /// Sets every Mac that answers up as the one on screen is.
    func matchAll() async -> String? {
        var warnings: [String] = []
        for (mac, patches) in differing {
            for patch in patches {
                let warning = await ask.applyProviderSettings(patch, scope: .linkedMac(mac.id)).warningMessage
                if let warning, !warnings.contains(warning) { warnings.append(warning) }
            }
        }
        return warnings.isEmpty ? nil : warnings.joined(separator: " ")
    }

    private func names(of patches: [RemoteProviderSettingsPatch]) -> String {
        patches.map { patch in
            if let id = patch.providerID { return snapshot?.providers.first { $0.id == id }?.title ?? id }
            return patch.titleChoice == nil ? String(localized: "permissions") : String(localized: "chat titles")
        }.formatted(.list(type: .and))
    }
}
