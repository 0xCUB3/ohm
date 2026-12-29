import OhmAgentRuntime
import OhmCore
import SwiftUI

/// One switch that lets the other agents on this Mac use Ohm, as far as the permission above it goes.
struct OrbitConnectedAgentsRows: View {
    // MARK: - Variables

    /// Why this Ohm can't listen for them, if it can't.
    let failure: String?
    @AppStorage(OhmMacExternalAgentHost.enabledKey) private var isOn = true
    @AppStorage(OhmMacComputer.enabledKey) private var usesOtherApps = true
    @State private var agents: [String]?
    @State private var failures: [String] = []
    @State private var isChanging = false
    @State private var showsApps = false
    @State private var apps: [ComputerAppGrants.Entry] = []
    /// A test launch shares the person's preferences and home folder, so it never changes them.
    private let isIsolated = BrowserLaunchEnvironment.current.requiresIsolation

    private var caption: String? {
        guard let agents else { return nil }
        guard !agents.isEmpty else { return String(localized: "Works with Claude Code, Codex and others.") }
        let names = agents.formatted(.list(type: .and))
        return isOn
            ? String(localized: "\(names) can use your tabs and other apps. The permission above applies to them too.")
            : String(localized: "Found on this Mac: \(names).")
    }

    // MARK: - Body

    var body: some View {
        OrbitSettingsRow("Other agents") {
            HStack(spacing: 8) {
                Toggle("Let other agents on this Mac use Ohm", isOn: Binding(get: { isOn }, set: change))
                    .disabled(isIsolated || isChanging)
                if isChanging { ProgressView().controlSize(.small) }
            }
        }
        .orbitSettingsGroup()
        .task { agents = await OhmConnectedAgents.names() }
        if let caption { OrbitSettingsCaption(Text(verbatim: caption), underCheckbox: true) }
        ForEach([failure].compactMap(\.self) + failures, id: \.self) { OrbitSettingsCaption(failure: $0) }
        if !usesOtherApps || !apps.isEmpty {
            OrbitSettingsRow("Other apps") {
                if usesOtherApps {
                    Button("Choose Apps…") { showsApps = true }
                } else {
                    // Turned off in an earlier Ohm. Once it is on, the permission above decides.
                    Toggle("Let agents use other apps", isOn: $usesOtherApps).disabled(isIsolated)
                }
            }
        }
        Color.clear.frame(height: 0)
            .onAppear { apps = ComputerAppGrants.saved.entries }
            .sheet(isPresented: $showsApps) { appsSheet }
    }

    /// The apps agents asked about, and the answer each has.
    private var appsSheet: some View {
        OrbitSettingsSheet("Other Apps") {
            List(apps) { entry in
                HStack {
                    Text(verbatim: entry.app.name)
                    Spacer()
                    Picker(entry.app.name, selection: answer(for: entry.app)) {
                        Text("Ask First").tag(ComputerAppGrants.Answer?.none)
                        Text("Always Allow").tag(ComputerAppGrants.Answer?.some(.always))
                        Text("Never").tag(ComputerAppGrants.Answer?.some(.never))
                    }
                    .labelsHidden().orbitSettingsPopUpWidth(OrbitSettingsMetrics.compactPopUpWidth)
                    .disabled(isIsolated)
                }
            }
            .orbitSettingsList(empty: nil)
        }
    }

    // MARK: - Actions

    private func change(to isOn: Bool) {
        self.isOn = isOn
        isChanging = true
        Task {
            failures = await OhmConnectedAgents.set(isOn: isOn)
            agents = await OhmConnectedAgents.names()
            isChanging = false
        }
    }

    /// What the person answered about `app`. One set back to asking stays listed until Settings opens again.
    private func answer(for app: ComputerApp) -> Binding<ComputerAppGrants.Answer?> {
        Binding {
            ComputerAppGrants.saved.entries.first { $0.app == app }?.answer
        } set: { answer in
            ComputerAppGrants.saved.set(answer, for: app)
            if let index = apps.firstIndex(where: { $0.app == app }) {
                apps[index] = .init(app: app, answer: answer ?? apps[index].answer)
            }
        }
    }
}
