import OhmAgentRuntime
import OhmCore
import SwiftUI

/// The `ohm` command line tool: whether it reaches Ohm, the skill that
/// teaches coding agents to use it, and whether agents may use other apps.
struct OrbitCommandLineSettings: View {
    // MARK: - Types

    private enum Sheet: Identifiable {
        case commandLine, apps

        var id: Self { self }
    }

    // MARK: - Variables

    /// Why the running Ohm can't listen for the tool, if it can't.
    let failure: String?

    @AppStorage(OhmMacExternalAgentHost.enabledKey) private var isEnabled = true
    @AppStorage(OhmMacComputer.askEnabledKey) private var askUsesComputer = true
    @AppStorage(OhmMacComputer.commandLineEnabledKey) private var agentsUseComputer = false
    @State private var sheet: Sheet?
    @State private var link = CLISymlinkStatus.missing
    @State private var linkFailure: String?
    /// Nil until the first scan answers.
    @State private var skills: [ManagedSkillTargetStatus]?
    @State private var isUpdatingSkills = false
    @State private var skillFailure: String?
    @State private var controlsApps = false
    @State private var recordsScreen = false
    @State private var appAnswers: [ComputerAppGrants.Entry] = []

    private let tool = Bundle.main.bundleURL.appending(path: "Contents/Helpers/ohm").path
    /// A test launch shares the person's preferences and home folder, so
    /// it never changes them.
    private let isIsolated = BrowserLaunchEnvironment.current.requiresIsolation

    // MARK: - Body

    var body: some View {
        OrbitSettingsRow("Command line") {
            HStack {
                Toggle("Use Ohm from the command line", isOn: Binding(get: { isEnabled }, set: setEnabled))
                    .disabled(isIsolated)
                Button("Details…") { sheet = .commandLine }
            }
        }
        .orbitSettingsGroup()
        // The task and the notification belong to one row, so the form runs each once.
        .task {
            refresh()
            let found = await Task.detached(priority: .utility) { ExternalAgentSetup.skillsStatus() }.value
            if !isUpdatingSkills { skills = found }
        }
        // The person comes back from System Settings with the answer changed.
        .onReceive(
            NotificationCenter.default.publisher(for: OrbitSettingsPlatform.applicationDidBecomeActiveNotification)
        ) { _ in
            refresh()
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .commandLine: commandLineSheet
            case .apps: appsSheet
            }
        }
        OrbitSettingsCaption(failure: failure ?? linkFailure)

        OrbitSettingsRow("Computer use") {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Toggle("Let Ask use other apps", isOn: $askUsesComputer).disabled(isIsolated)
                    Button("Manage Apps…") { sheet = .apps }
                }
                Toggle("Let command line agents use other apps", isOn: $agentsUseComputer).disabled(isIsolated)
            }
        }
        .orbitSettingsGroup()
        OrbitSettingsCaption(
            Text("Ohm asks once for each app. Password managers and password fields are never included."),
            underCheckbox: true)
        if askUsesComputer || agentsUseComputer {
            if !controlsApps { permissionRow("Accessibility", .accessibility) }
            if !recordsScreen { permissionRow("Screen Recording", .screenRecording) }
        }
    }

    private var commandLineSheet: some View {
        OrbitSettingsSheet(height: nil) {
            OrbitSettingsForm(margin: 0) {
                OrbitSettingsRow("Command") { Text(verbatim: linkSummary) }
                if let skills, !skills.isEmpty {
                    OrbitSettingsRow("Agent skills") {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(skills) { Text(verbatim: "\($0.agentName): \(title(of: $0.state))") }
                        }
                    }
                    .orbitSettingsGroup()
                }
                OrbitSettingsCaption(failure: skillFailure)
            }
        } actions: {
            Button("Install or Update Skills") { Task { await installSkills() } }
                .disabled(isIsolated || isUpdatingSkills || skills == nil)
            if isUpdatingSkills || skills == nil { ProgressView().controlSize(.small) }
        }
    }

    /// The apps Ask has asked about, and the answer each has.
    private var appsSheet: some View {
        OrbitSettingsSheet {
            List(appAnswers) { entry in
                HStack {
                    Text(verbatim: entry.app.name)
                    Spacer()
                    Picker(entry.app.name, selection: answer(for: entry.app)) {
                        Text("Ask First").tag(ComputerAppGrants.Answer?.none)
                        Text("Always Allow").tag(ComputerAppGrants.Answer?.some(.always))
                        Text("Never").tag(ComputerAppGrants.Answer?.some(.never))
                    }
                    .labelsHidden()
                    .orbitSettingsPopUpWidth(130)
                    .disabled(isIsolated)
                }
            }
            .orbitSettingsList(empty: appAnswers.isEmpty ? "No Apps" : nil)
        }
    }

    // MARK: - Actions

    /// What the person answered about `app`. One set back to asking stays listed until Settings opens again.
    private func answer(for app: ComputerApp) -> Binding<ComputerAppGrants.Answer?> {
        Binding {
            ComputerAppGrants.saved.entries.first { $0.app == app }?.answer
        } set: { answer in
            ComputerAppGrants.saved.set(answer, for: app)
            appAnswers = appAnswers.map { $0.app == app ? .init(app: app, answer: answer ?? $0.answer) : $0 }
        }
    }

    private func permissionRow(
        _ title: LocalizedStringResource, _ permission: BrowserPermissionGuide.Permission
    ) -> some View {
        OrbitSettingsRow(title) {
            Button("Allow…") { BrowserPermissionGuide.shared.show(permission) }
        }
    }

    private var linkSummary: String {
        switch link {
        case .linked: String(localized: "Installed at ~/.local/bin/ohm")
        case .missing: String(localized: "Installs ohm in ~/.local/bin")
        case .linkedElsewhere(let path): String(localized: "~/.local/bin/ohm opens another copy of Ohm: \(path)")
        case .foreign(let path):
            String(localized: "~/.local/bin/ohm belongs to another app, so Ohm left it alone: \(path)")
        case .occupied: String(localized: "~/.local/bin/ohm is a file Ohm didn’t make, so Ohm left it alone")
        }
    }

    private func title(of state: ManagedSkillTargetStatus.State) -> String {
        switch state {
        case .installed: String(localized: "Installed")
        case .stale: String(localized: "Update Available")
        case .edited: String(localized: "Edited by You")
        case .foreign: String(localized: "Managed by You")
        case .removedByUser: String(localized: "Removed by You")
        case .notInstalled: String(localized: "Not Installed")
        case .agentNotDetected: String(localized: "Agent Not Found")
        }
    }

    private func refresh() {
        appAnswers = ComputerAppGrants.saved.entries
        link = ExternalAgentSetup().cliSymlinkStatus(expectedTarget: tool)
        controlsApps = AXIsProcessTrusted()
        recordsScreen = CGPreflightScreenCaptureAccess()
    }

    /// Opens or closes Ohm to the tool, and links or unlinks it. A path
    /// something else holds is left alone: the tool still works from the app.
    private func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        linkFailure = nil
        let setup = ExternalAgentSetup()
        do {
            if enabled {
                try setup.installCLISymlink(from: tool)
            } else {
                try setup.removeCLISymlink(from: tool)
            }
        } catch ExternalAgentSetupError.pathOccupied {
            // The toggle's own summary says what is there.
        } catch {
            linkFailure = error.localizedDescription
        }
        refresh()
    }

    private func installSkills() async {
        isUpdatingSkills = true
        skillFailure = nil
        let (found, failure) = await Task.detached(priority: .userInitiated) {
            () -> ([ManagedSkillTargetStatus], String?) in
            do {
                return (try ExternalAgentSetup.installSkillsAuto(), nil)
            } catch {
                return (ExternalAgentSetup.skillsStatus(), error.localizedDescription)
            }
        }.value
        skills = found
        skillFailure = failure
        isUpdatingSkills = false
    }
}
