import AppKit
import OhmAgentRuntime
import OhmCore
import SwiftUI

/// The `ohm` command line tool, external AI app connections, and computer use controls.
struct OrbitCommandLineSettings: View {
    // MARK: - Types

    private enum Sheet: Identifiable {
        case commandLine
        case apps
        var id: Self { self }
    }

    private struct StatusLabel {
        let label: String
        let tone: OhmStatusTone?
    }

    // MARK: - Static Variables

    private static let installCommand = "ohm connect --install all"
    private static let defaultLinkPath =
        FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/bin/ohm").path

    // MARK: - Variables

    /// Why the running Ohm can't listen for the tool, if it can't.
    let failure: String?
    @AppStorage(OhmMacExternalAgentHost.enabledKey) private var isEnabled = true
    @AppStorage(OhmMacComputer.askEnabledKey) private var askUsesComputer = true
    @AppStorage(OhmMacComputer.commandLineEnabledKey) private var agentsUseComputer = false
    @State private var sheet: Sheet?
    @State private var linkHealth: CLISymlinkHealth = .missing
    @State private var cliOnPath = true
    @State private var linkFailure: String?
    /// Nil until the first scan answers.
    @State private var clients: [ExternalAgentClientStatus] = []
    @State private var skills: [ManagedSkillTargetStatus]?
    @State private var snippetClients: Set<ExternalAgentClient> = []
    @State private var isBusy = false
    @State private var isTesting = false
    @State private var agentsStopped = false
    @State private var activeClientCount = 0
    @State private var statusObserverID: UUID?
    @State private var actionFailure: String?
    @State private var testResult: StatusLabel?
    @State private var copiedTarget: String?
    @State private var controlsApps = false
    @State private var recordsScreen = false
    @State private var appAnswers: [ComputerAppGrants.Entry] = []
    private let tool = Bundle.main.bundleURL.appending(path: "Contents/Helpers/ohm").path
    /// A test launch shares the person's preferences and home folder, so it never changes them.
    private let isIsolated = BrowserLaunchEnvironment.current.requiresIsolation

    private var commandLineHost: OhmMacExternalAgentHost? {
        (NSApp.mainMenu as? BrowserMacMainMenu)?.shell?.commandLine
    }

    private var expectedBinary: String {
        if case .linked(_, false) = linkHealth { return Self.defaultLinkPath }
        return tool
    }

    private var connectedCount: Int { clients.count(where: \.isRegistered) }
    private var hasDetectedClient: Bool { clients.contains(where: \.isDetected) }

    private var sortedClients: [ExternalAgentClientStatus] {
        clients.filter(\.isDetected) + clients.filter { !$0.isDetected }
    }

    private var needsFixLink: Bool {
        switch linkHealth {
        case .linked(_, true), .linkedElsewhere: true
        case .missing: isEnabled
        case .linked(_, false), .foreign, .occupied: false
        }
    }

    private var cliSummary: StatusLabel {
        guard isEnabled else { return .init(label: String(localized: "Off"), tone: nil) }
        switch linkHealth {
        case .linked(_, true): return .init(label: String(localized: "Link Broken"), tone: .danger)
        case .linked(_, false):
            return cliOnPath
                ? .init(label: String(localized: "Connected"), tone: .success)
                : .init(label: String(localized: "Not in PATH"), tone: .warning)
        case .linkedElsewhere(_, true): return .init(label: String(localized: "Link Broken"), tone: .danger)
        case .linkedElsewhere(_, false): return .init(label: String(localized: "Another Copy"), tone: .warning)
        case .foreign, .occupied: return .init(label: String(localized: "Occupied"), tone: .warning)
        case .missing: return .init(label: String(localized: "Not Installed"), tone: .warning)
        }
    }

    private var inlineSummary: StatusLabel {
        if failure != nil || linkFailure != nil { return .init(label: String(localized: "Error"), tone: .danger) }
        guard isEnabled else { return .init(label: String(localized: "Off"), tone: nil) }
        if agentsStopped || commandLineHost?.isStopped == true {
            return .init(label: String(localized: "Paused"), tone: .warning)
        }
        if cliSummary.tone == .danger || cliSummary.tone == .warning { return cliSummary }
        if activeClientCount > 0 {
            return .init(label: String(localized: "\(activeClientCount) connected"), tone: .success)
        }
        if connectedCount > 0 {
            return .init(label: String(localized: "\(connectedCount) configured"), tone: .success)
        }
        return .init(label: String(localized: "Ready"), tone: .success)
    }

    // MARK: - Body

    var body: some View {
        OrbitSettingsRow("Command line") {
            HStack(spacing: 8) {
                Toggle("Use Ohm from the command line", isOn: Binding(get: { isEnabled }, set: setEnabled))
                    .disabled(isIsolated)
                statusDot(inlineSummary.tone)
                Text(verbatim: inlineSummary.label).font(.subheadline).foregroundStyle(.secondary)
                Button("Details…") { sheet = .commandLine }
            }
        }
        .orbitSettingsGroup()
        .task {
            refreshPermissions()
            await refreshAll()
        }
        .onAppear {
            if let host = commandLineHost, statusObserverID == nil {
                statusObserverID = host.observeStatus { count, stopped in
                    activeClientCount = count
                    agentsStopped = stopped
                }
            }
        }
        .onDisappear {
            if let id = statusObserverID {
                commandLineHost?.stopObservingStatus(id)
                statusObserverID = nil
            }
        }
        // The person comes back from System Settings with the answer changed.
        .onReceive(
            NotificationCenter.default.publisher(for: OrbitSettingsPlatform.applicationDidBecomeActiveNotification)
        ) { _ in
            refreshPermissions()
            Task { await refreshAll() }
        }
        .sheet(item: $sheet) {
            if $0 == .commandLine { commandLineSheet } else { appsSheet }
        }
        OrbitSettingsCaption(failure: failure ?? linkFailure)
        OrbitSettingsRow("Computer use") {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Toggle("Let Agents use other apps", isOn: $askUsesComputer).disabled(isIsolated)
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
            VStack(alignment: .leading, spacing: 12) {
                statusBar
                if let testResult {
                    HStack(spacing: 5) {
                        statusDot(testResult.tone)
                        Text(verbatim: testResult.label)
                            .font(.subheadline)
                            .foregroundStyle(
                                testResult.tone == .danger
                                    ? AnyShapeStyle(OhmStatusTone.danger.color) : AnyShapeStyle(.secondary))
                    }
                }
                setupCommandRow
                List(sortedClients) { harnessRow($0) }
                    .orbitSettingsList(empty: skills == nil ? "Scanning…" : nil)
                    .frame(height: 268)
                OrbitSettingsCaption(failure: failure ?? linkFailure ?? actionFailure)
            }
        } actions: {
            Button("Connect All Detected") { Task { await runConnect(.allDetected) } }
                .disabled(isIsolated || isBusy || !hasDetectedClient)
            Button("Refresh") { Task { await refreshAll() } }
                .disabled(isBusy || isTesting)
            if isBusy || isTesting { ProgressView().controlSize(.small) }
        }
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            statusDot(cliSummary.tone)
            Text(verbatim: cliSummary.label).fontWeight(.medium)
            if commandLineHost?.isListening == true {
                Text(verbatim: "·").foregroundStyle(.tertiary)
                Text(agentsStopped ? "Paused" : "Listening")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if activeClientCount > 0 {
                Text(verbatim: "·").foregroundStyle(.tertiary)
                Text(verbatim: "\(activeClientCount) connected")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if connectedCount > 0 {
                Text(verbatim: "·").foregroundStyle(.tertiary)
                Text(verbatim: "\(connectedCount) configured")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            if needsFixLink {
                Button("Fix Link", action: fixLink)
                    .controlSize(.small).disabled(isIsolated || isBusy)
            }
            if let host = commandLineHost, host.isListening {
                Button(agentsStopped ? "Resume" : "Stop") {
                    if agentsStopped { host.letAgentsContinue() } else { host.stopAgents() }
                    agentsStopped = host.isStopped
                    activeClientCount = host.connectedClientCount
                }
                .controlSize(.small)
            }
            Button("Test") { Task { await runDoctor() } }
                .controlSize(.small).disabled(isTesting)
        }
    }

    private var setupCommandRow: some View {
        HStack(spacing: 8) {
            Text(verbatim: Self.installCommand)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(1)
            Spacer()
            Button(copiedTarget == "setup" ? "Copied" : "Copy") {
                copy(Self.installCommand, target: "setup")
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .orbitSettingsBorder()
    }

    private func harnessRow(_ status: ExternalAgentClientStatus) -> some View {
        let skill = skillState(for: status.client)
        let mcp = mcpStatus(for: status)
        let skillLabel = skillStatus(for: skill)
        let action = harnessAction(for: status, skill: skill)
        return HStack(spacing: 10) {
            Text(verbatim: status.displayName)
                .foregroundStyle(status.isDetected ? .primary : .secondary)
                .frame(width: 100, alignment: .leading)
                .lineLimit(1)
            statusBadge(mcp.label, tone: mcp.tone)
                .frame(width: 96, alignment: .leading)
            statusBadge(skillLabel.label, tone: skillLabel.tone)
                .frame(width: 90, alignment: .leading)
            Spacer(minLength: 4)
            Button(action.title) { action.perform() }
                .controlSize(.small)
                .disabled(action.isDisabled)
        }
        .padding(.vertical, 2)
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
                    .labelsHidden().orbitSettingsPopUpWidth(130).disabled(isIsolated)
                }
            }
            .orbitSettingsList(empty: appAnswers.isEmpty ? "No Apps" : nil)
        }
    }

    private func statusDot(_ tone: OhmStatusTone?) -> some View {
        Circle().fill(tone?.color ?? Color(nsColor: .tertiaryLabelColor)).frame(width: 6, height: 6)
    }

    private func statusBadge(_ label: String, tone: OhmStatusTone?) -> some View {
        HStack(spacing: 4) {
            statusDot(tone)
            Text(verbatim: label).font(.caption).foregroundStyle(tone == nil ? .secondary : .primary).lineLimit(1)
        }
    }

    // MARK: - Actions - Status

    private func skillState(for client: ExternalAgentClient) -> ManagedSkillTargetStatus.State? {
        guard let skills else { return nil }
        let key = client == .antigravity ? "antigravity" : client.rawValue
        return (skills.first { $0.id == key } ?? skills.first { $0.id == "agents" })?.state
    }

    private func mcpStatus(for status: ExternalAgentClientStatus) -> StatusLabel {
        if snippetClients.contains(status.client) {
            return .init(label: String(localized: "Needs Edit"), tone: .warning)
        }
        guard status.isRegistered else { return .init(label: String(localized: "Not Added"), tone: nil) }
        return status.isCurrent(binaryPath: expectedBinary)
            ? .init(label: String(localized: "Connected"), tone: .success)
            : .init(label: String(localized: "Outdated"), tone: .warning)
    }

    private func skillStatus(for state: ManagedSkillTargetStatus.State?) -> StatusLabel {
        switch state {
        case .installed: .init(label: String(localized: "Installed"), tone: .success)
        case .stale: .init(label: String(localized: "Outdated"), tone: .warning)
        case .edited: .init(label: String(localized: "Edited"), tone: .info)
        case .foreign: .init(label: String(localized: "Custom"), tone: .warning)
        case .removedByUser: .init(label: String(localized: "Removed"), tone: nil)
        case .notInstalled, .agentNotDetected, nil: .init(label: String(localized: "Missing"), tone: nil)
        }
    }

    private func harnessAction(
        for status: ExternalAgentClientStatus, skill: ManagedSkillTargetStatus.State?
    ) -> (title: String, isDisabled: Bool, perform: () -> Void) {
        let client = status.client
        let isUnreadable =
            snippetClients.contains(client)
            || status.configPath.map {
                FileManager.default.fileExists(atPath: $0) && !FileManager.default.isReadableFile(atPath: $0)
            } == true
        if isUnreadable {
            let copied = copiedTarget == client.rawValue
            return (
                copied ? String(localized: "Copied") : String(localized: "Copy Snippet"), false,
                {
                    let snippet = ExternalAgentSetup.configSnippet(for: client, binaryPath: expectedBinary)
                    copy(snippet, target: client.rawValue)
                }
            )
        }
        let disabled = isIsolated || isBusy
        if (status.isRegistered && !status.isCurrent(binaryPath: expectedBinary)) || skill == .stale {
            return (String(localized: "Update"), disabled, { Task { await runConnect(.client(client)) } })
        }
        if skill == .removedByUser {
            return (String(localized: "Restore"), disabled, { Task { await runConnect(.client(client)) } })
        }
        if status.isRegistered {
            return (String(localized: "Disconnect"), disabled, { Task { await runDisconnect(client) } })
        }
        return (String(localized: "Connect"), disabled, { Task { await runConnect(.client(client)) } })
    }

    private static func summarize(report: ExternalAgentDoctorReport, hasKey: Bool, isEnabled: Bool) -> StatusLabel {
        var issues: [String] = []
        var hasCritical = false
        if !report.socketReachable {
            issues.append(isEnabled ? String(localized: "socket unreachable") : String(localized: "Ohm is off"))
            if isEnabled { hasCritical = true }
        }
        if !hasKey {
            issues.append(String(localized: "mcp.key missing"))
            hasCritical = true
        }
        switch report.cliLink {
        case .linked(_, false): break
        case .linked(_, true), .linkedElsewhere(_, true):
            issues.append(String(localized: "link broken"))
            hasCritical = true
        case .linkedElsewhere(_, false): issues.append(String(localized: "another copy linked"))
        case .foreign, .occupied: issues.append(String(localized: "link path occupied"))
        case .missing: issues.append(String(localized: "link missing"))
        }
        if !report.cliOnPath { issues.append(String(localized: "not in PATH")) }
        if issues.isEmpty {
            return .init(label: String(localized: "Healthy: socket, key, link, and PATH ok."), tone: .success)
        }
        return .init(label: issues.joined(separator: ", "), tone: hasCritical ? .danger : .warning)
    }

    // MARK: - Actions - Controls

    /// What the person answered about `app`. One set back to asking stays listed until Settings opens again.
    private func answer(for app: ComputerApp) -> Binding<ComputerAppGrants.Answer?> {
        Binding {
            ComputerAppGrants.saved.entries.first { $0.app == app }?.answer
        } set: { answer in
            ComputerAppGrants.saved.set(answer, for: app)
            if let index = appAnswers.firstIndex(where: { $0.app == app }) {
                appAnswers[index] = .init(app: app, answer: answer ?? appAnswers[index].answer)
            }
        }
    }

    private func permissionRow(
        _ title: LocalizedStringResource, _ permission: BrowserPermissionGuide.Permission
    ) -> some View {
        OrbitSettingsRow(title) { Button("Allow…") { BrowserPermissionGuide.shared.show(permission) } }
    }

    private func copy(_ text: String, target: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedTarget = target
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            if copiedTarget == target { copiedTarget = nil }
        }
    }

    private func refreshPermissions() {
        appAnswers = ComputerAppGrants.saved.entries
        controlsApps = AXIsProcessTrusted()
        recordsScreen = CGPreflightScreenCaptureAccess()
        activeClientCount = commandLineHost?.connectedClientCount ?? 0
        agentsStopped = commandLineHost?.isStopped ?? false
    }

    private func apply(_ report: ExternalAgentDoctorReport) {
        linkHealth = report.cliLink
        cliOnPath = report.cliOnPath
        clients = report.clients
        skills = report.skills
        activeClientCount = commandLineHost?.connectedClientCount ?? 0
        agentsStopped = commandLineHost?.isStopped ?? false
    }

    private func refreshAll() async {
        guard !isBusy else { return }
        let tool = tool
        let report = await Task.detached(priority: .utility) {
            ExternalAgentSetup().doctor(expectedBinaryPath: tool)
        }.value
        guard !isBusy else { return }
        apply(report)
    }

    private func runDoctor() async {
        isTesting = true
        actionFailure = nil
        let tool = tool
        let (report, hasKey) = await Task.detached(priority: .userInitiated) {
            (ExternalAgentSetup().doctor(expectedBinaryPath: tool), OhmUnixMCPServer.readPersistentKey() != nil)
        }.value
        apply(report)
        testResult = Self.summarize(report: report, hasKey: hasKey, isEnabled: isEnabled)
        isTesting = false
    }

    /// Opens or closes Ohm to the tool, and links or unlinks it. A path
    /// something else holds is left alone: the tool still works from the app.
    private func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        linkFailure = nil
        let setup = ExternalAgentSetup()
        do {
            if enabled { try setup.installCLISymlink(from: tool) } else { try setup.removeCLISymlink(from: tool) }
        } catch ExternalAgentSetupError.pathOccupied {
            // The row status says what is there.
        } catch { linkFailure = error.localizedDescription }
        Task { await refreshAll() }
    }

    private func fixLink() {
        linkFailure = nil
        actionFailure = nil
        do {
            try ExternalAgentSetup().installCLISymlink(from: tool)
        } catch { linkFailure = error.localizedDescription }
        Task { await refreshAll() }
    }

    private func runConnect(_ target: ExternalAgentTarget) async {
        await mutate(target: target) { setup, tool in
            try setup.connect(target: target, scope: .user, bundledBinaryPath: tool)
        }
    }

    private func runDisconnect(_ client: ExternalAgentClient) async {
        await mutate(target: .client(client)) { setup, tool in
            try setup.disconnect(target: .client(client), scope: .user, bundledBinaryPath: tool)
        }
    }

    private func mutate(
        target: ExternalAgentTarget, _ work: @escaping @Sendable (ExternalAgentSetup, String) throws -> Void
    ) async {
        isBusy = true
        actionFailure = nil
        let tool = tool
        let outcome = await Task.detached(priority: .userInitiated) { () -> Result<ExternalAgentDoctorReport, Error> in
            let setup = ExternalAgentSetup()
            do {
                try work(setup, tool)
                return .success(setup.doctor(expectedBinaryPath: tool))
            } catch {
                return .failure(error)
            }
        }.value
        switch outcome {
        case .success(let report):
            apply(report)
            if case .client(let client) = target { snippetClients.remove(client) }
            if case .allDetected = target { snippetClients.removeAll() }
        case .failure(let error):
            actionFailure = error.localizedDescription
            if case .client(let client) = target {
                switch error {
                case ExternalAgentSetupError.unreadableConfig, ExternalAgentSetupError.pathOccupied:
                    snippetClients.insert(client)
                default: break
                }
            }
        }
        isBusy = false
    }
}
