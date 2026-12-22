import Testing

@testable import OhmCore

@Suite("Matching one Mac's Ask settings to another's")
struct ProviderSettingsMatchTests {
    private func snapshot(
        _ providers: [(id: String, isOn: Bool, model: String?)], titles: ChatTitleChoice? = .automatic,
        dial: TrustDialMode = .ask, editsFiles: Bool = false
    ) -> RemoteProviderSettingsSnapshot {
        RemoteProviderSettingsSnapshot(
            providers: providers.map {
                RemoteProviderStatus(
                    id: $0.id, title: $0.id, symbol: "", isInstalled: true, isEnabled: $0.isOn,
                    defaultModelID: $0.model, homePath: "/Users/\($0.id)", hasAPIKey: true,
                    models: [
                        RemoteProviderModel(id: "a", title: "A", defaultEffortID: "low", isDefault: true),
                        RemoteProviderModel(id: "b", title: "B", defaultEffortID: "high"),
                    ])
            }, titleChoice: titles
        ).with(AskPermissions(dial: dial, editsFiles: editsFiles))
    }

    @Test("Only what differs and both Macs have is changed, and never an account, key or path")
    func patches() {
        let base = snapshot(
            [("claude", true, "b"), ("codex", false, nil), ("pi", true, nil)], titles: .off, dial: .look)
        let other = snapshot([("claude", true, "a"), ("codex", true, "a"), ("grok", true, nil)], editsFiles: true)
        let patches = other.patches(toMatch: base)
        #expect(
            patches == [
                RemoteProviderSettingsPatch(providerID: "claude", defaultModelID: "b", defaultEffortID: "high"),
                RemoteProviderSettingsPatch(providerID: "codex", isEnabled: false),
                RemoteProviderSettingsPatch(titleChoice: .off),
                RemoteProviderSettingsPatch(trustDial: .look, editsFiles: false),
            ])
        #expect(patches.allSatisfy { $0.localOnlyRemoteFields.isEmpty })
        #expect(base.patches(toMatch: base).isEmpty)
        #expect(other.with(nil).patches(toMatch: base).allSatisfy { $0 == $0.withoutPermissions })
    }

    @Test("Any step that lets agents do more counts as widening, even beside one that narrows")
    func widening() {
        let current = AskPermissions(dial: .ask, editsFiles: false)
        func widens(_ patch: RemoteProviderSettingsPatch) -> Bool {
            patch.permissions(from: current).exceeds(current)
        }
        #expect(widens(.init(trustDial: .handsFree)))
        #expect(widens(.init(editsFiles: true)))
        #expect(widens(.init(trustDial: .look, editsFiles: true)))
        #expect(!widens(.init(trustDial: .look)))
        #expect(!widens(.init(trustDial: .ask, editsFiles: false)))
    }
}
