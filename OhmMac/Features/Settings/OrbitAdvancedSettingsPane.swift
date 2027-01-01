import SwiftUI

/// The engine pages open in, the `ohm` command line tool, and WebKit's feature flags.
struct OrbitAdvancedSettingsPane: View {
    // MARK: - Variables

    let browser: BrowserStore
    /// Why the running Ohm can't listen for the command line tool, if it can't.

    @AppStorage(OrbitSettingsView.SectionID.showsFeatureFlagsKey) private var showsFeatureFlags = false
    @Bindable private var preferences = BrowserAppPreferenceStore.shared
    @Bindable private var featureFlags = BrowserWebKitFeatureFlagStore.active
    @State private var showsSiteRules = false
    @State private var showsBrowserImport = false
    @State private var engineFailure: String?
    @State private var newRuleDomain = ""
    @State private var newRuleEngine: EngineKind?

    /// The engine the person chose, or nil for the one Ohm recommends.
    private var chosenEngine: EngineKind? { browser.core.state.enginePreferences.defaultEngine }

    private var defaultEngine: EngineKind {
        browser.core.state.engines?.engines.first(where: \.isDefault)?.kind
            ?? BrowserEngineRegistration.current.kind
    }

    private var availableEngines: [EngineKind] {
        browser.core.state.engines?.engines.map(\.kind) ?? [BrowserEngineRegistration.current.kind]
    }

    private var engineRules: [SiteEngineRule] {
        browser.core.state.enginePreferences.rules.sorted { $0.origin.displayName < $1.origin.displayName }
    }

    private var preferredNewRuleEngine: EngineKind {
        if let newRuleEngine, availableEngines.contains(newRuleEngine) {
            return newRuleEngine
        }
        return availableEngines.first { $0 != defaultEngine } ?? defaultEngine
    }

    // MARK: - Body

    var body: some View {
        OrbitSettingsForm {
            if availableEngines.count > 1 {
                OrbitSettingsRow("Default engine") {
                    HStack {
                        Picker("Default engine", selection: Binding(get: { chosenEngine }, set: selectDefaultEngine)) {
                            Text(
                                chosenEngine == nil
                                    ? "Recommended (\(String(localized: defaultEngine.title)))" : "Recommended"
                            )
                            .tag(EngineKind?.none)
                            Divider()
                            ForEach(availableEngines, id: \.self) { Text($0.title).tag(Optional($0)) }
                        }
                        .labelsHidden()
                        .orbitSettingsPopUpWidth(OrbitSettingsMetrics.compactPopUpWidth)
                        Button("Site Rules…") { showsSiteRules = true }
                    }
                }
                OrbitSettingsCaption(Text("Open pages keep their current engine."))
                OrbitSettingsRow("Links") {
                    Toggle("Open links in new tabs using the same engine", isOn: $preferences.keepsLinksInSameEngine)
                }
            } else {
                OrbitSettingsRow("Default engine") { Text(defaultEngine.title) }
            }
            ForEach(availableEngines, id: \.self) { kind in
                if let engine = browser.core.engines.natives[kind]?.download {
                    OrbitEngineDownloadRow(title: String(localized: kind.title), engine: engine)
                }
            }
            if !showsSiteRules { OrbitSettingsCaption(failure: engineFailure) }

            OrbitSettingsPopUp(
                "Background tabs",
                selection: Binding(
                    get: { browser.core.state.pagePreferences.backgroundActivity },
                    set: { activity in change { try browser.core.send(SetBackgroundPageActivity(activity: activity)) } }
                )
            ) {
                ForEach(BackgroundPageActivity.all, id: \.self) { Text($0.title).tag($0) }
            }
            .orbitSettingsGroup()
            OrbitSettingsCaption(Text("Suspend saves more battery when tabs are out of view."))

            if featureFlags.canConfigureAllow120FPS {
                OrbitSettingsRow("Display") {
                    Toggle("Allow 120 FPS in web pages", isOn: $featureFlags.allows120FPS)
                }
                OrbitSettingsCaption(
                    Text(
                        featureFlags.requiresRestart
                            ? "Takes effect after restarting Ohm."
                            : "Uses more battery on ProMotion displays."
                    ),
                    underCheckbox: true
                )
            }

            OrbitSettingsRow("Import") {
                Button("Import from Browser…") { showsBrowserImport = true }
            }
            .orbitSettingsGroup()

            Toggle("Show WebKit feature flags", isOn: $showsFeatureFlags)
                .orbitSettingsGroup()
        }
        .sheet(isPresented: $showsSiteRules) { siteRulesSheet }
        .sheet(isPresented: $showsBrowserImport) { OrbitBrowserImportSheet(browser: browser) }
    }

    private func enginePicker(_ selection: Binding<EngineKind>) -> some View {
        Picker("Engine", selection: selection) { ForEach(availableEngines, id: \.self) { Text($0.title).tag($0) } }
            .labelsHidden()
            .orbitSettingsPopUpWidth(OrbitSettingsMetrics.compactPopUpWidth)
    }

    private var siteRulesSheet: some View {
        OrbitSettingsSheet("Site Rules") {
            HStack {
                TextField("Website", text: $newRuleDomain, prompt: Text(verbatim: "example.com"))
                    .labelsHidden()
                    .onSubmit(addEngineRule)
                enginePicker(Binding(get: { preferredNewRuleEngine }, set: { newRuleEngine = $0 }))
                Button("Add Rule", action: addEngineRule)
                    .disabled(newRuleDomain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            OrbitSettingsCaption(failure: engineFailure)
            List(engineRules, id: \.origin) { rule in
                HStack {
                    Text(verbatim: rule.origin.displayName)
                    Spacer()
                    enginePicker(Binding(get: { rule.engine }, set: { updateEngineRule(rule, to: $0) }))
                    Button("Remove", systemImage: "minus.circle") { forgetEngineRule(rule.origin) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                }
            }
            .orbitSettingsList(empty: engineRules.isEmpty ? "No Site Rules" : nil)
        }
    }

    // MARK: - Actions - Engines

    private func selectDefaultEngine(_ engine: EngineKind?) {
        change { try browser.core.send(SelectDefaultEngine(engine: engine)) }
    }

    private func addEngineRule() {
        guard !newRuleDomain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard let origin = SiteOrigin(domainInput: newRuleDomain) else {
            engineFailure = String(localized: "Enter a valid domain such as example.com.")
            return
        }
        change {
            try browser.core.send(EditEngineRule(previousOrigin: nil, origin: origin, engine: preferredNewRuleEngine))
            newRuleDomain = ""
        }
    }

    private func updateEngineRule(_ rule: SiteEngineRule, to engine: EngineKind) {
        guard rule.engine != engine else { return }
        change {
            try browser.core.send(EditEngineRule(previousOrigin: rule.origin, origin: rule.origin, engine: engine))
        }
    }

    private func forgetEngineRule(_ origin: SiteOrigin) {
        change { try browser.core.send(ForgetEngineRule(origin: origin)) }
    }

    /// Makes a change, and shows why when the core refuses it.
    private func change(_ change: () throws -> Void) {
        do {
            try change()
            engineFailure = nil
        } catch {
            engineFailure = error.localizedDescription
        }
    }
}
