import OhmAgentRuntime
import OhmCore
import SwiftUI

/// The `ohm` command line tool: whether it reaches Ohm, the skill that
/// teaches coding agents to use it, and whether agents may use other apps.
struct OrbitCommandLineSettings: View {
    // MARK: - Variables

    /// Why the running Ohm can't listen for the tool, if it can't.
    let failure: String?

    @AppStorage(OhmMacExternalAgentHost.enabledKey) private var isEnabled = true
    @AppStorage(OhmMacComputer.enabledKey) private var usesComputer = false
    @State private var link = CLISymlinkStatus.missing
    @State private var linkFailure: String?
    /// Nil until the first scan answers.
    @State private var skills: [ManagedSkillTargetStatus]?
    @State private var isUpdatingSkills = false
    @State private var skillFailure: String?
    @State private var controlsApps = false
    @State private var recordsScreen = false
    @State private var promptedPanes: Set<String> = []

    private let tool = Bundle.main.bundleURL.appending(path: "Contents/Helpers/ohm").path
    /// A test launch shares the person's preferences and home folder, so
    /// it never changes them.
    private let isIsolated = BrowserLaunchEnvironment.current.requiresIsolation

    // MARK: - Body

    var body: some View {
        Section("Command Line") {
            Toggle(isOn: Binding(get: { isEnabled }, set: setEnabled)) {
                Text("Use Ohm from the Command Line")
                Text(verbatim: linkSummary)
            }
            .disabled(isIsolated)

            if let failure = failure ?? linkFailure {
                Text(verbatim: failure)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            ForEach(skills ?? []) { skill in
                LabeledContent("\(skill.agentName) Skill") {
                    Text(title(of: skill.state))
                }
                .help(skill.destinationPath)
            }

            LabeledContent("Agent Skills") {
                HStack(spacing: 8) {
                    if isUpdatingSkills || skills == nil { ProgressView().controlSize(.small) }
                    Button("Install / Refresh Skills") { Task { await installSkills() } }
                        .disabled(isIsolated || isUpdatingSkills || skills == nil)
                }
            }

            if let skillFailure {
                Text(verbatim: skillFailure)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Toggle(isOn: $usesComputer) {
                Text("Allow Desktop Computer Use")
                Text("See and control other apps, excluding password managers and password fields.")
            }
            .disabled(isIsolated)

            if usesComputer {
                permissionRow("Accessibility", isAllowed: controlsApps, pane: "Privacy_Accessibility") {
                    _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                }
                permissionRow("Screen Recording", isAllowed: recordsScreen, pane: "Privacy_ScreenCapture") {
                    _ = CGRequestScreenCaptureAccess()
                }
            }
        }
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
    }

    // MARK: - Actions

    private func permissionRow(
        _ title: LocalizedStringKey, isAllowed: Bool, pane: String, request: @escaping () -> Void
    ) -> some View {
        LabeledContent(title) {
            if isAllowed {
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.secondary)
            } else if promptedPanes.contains(pane) {
                Button("Open System Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
                        OrbitSettingsPlatform.openURL(url)
                    }
                }
            } else {
                Button("Allow…") {
                    promptedPanes.insert(pane)
                    request()
                }
            }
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

    private func title(of state: ManagedSkillTargetStatus.State) -> LocalizedStringKey {
        switch state {
        case .installed: "Installed"
        case .stale: "Update Available"
        case .edited: "Edited by You"
        case .foreign: "Managed by You"
        case .removedByUser: "Removed by You"
        case .notInstalled: "Not Installed"
        case .agentNotDetected: "Agent Not Found"
        }
    }

    private func refresh() {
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
