import AppKit
import OhmAgentRuntime
import OhmCore
import SwiftUI

/// Native, deterministic "Check Ohm" health & diagnostics pane inside macOS
/// Settings. Works completely without AI so users can diagnose Ask, ad
/// blocking, iCloud Sync, permissions, and extensions even when Ask is down,
/// revert changes Ohm made, or copy a redacted bug report.
struct OrbitHealthSettingsPane: View {
    // MARK: - Variables

    let diagnostics: OhmMacDiagnosticsService?
    let cloudSync: BrowserCloudSyncController?
    let onNavigate: (OrbitSettingsView.SectionID) -> Void

    @State private var report: AgentDiagnoseReport?
    @State private var isChecking = false
    @State private var statusBanner: String?
    @State private var copiedReport = false
    @State private var pendingConflictChoice: ConflictChoice?

    private enum ConflictChoice: String, Identifiable {
        case keepThisMac
        case useICloud

        var id: String { rawValue }
    }

    // MARK: - Body

    var body: some View {
        Form {
            Section {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(
                            report?.summary
                                ?? "Check Ohm’s live health, ad blocker, sync, permissions, and AI harnesses."
                        )
                        .font(.system(size: 13, weight: .medium))
                        if let generatedAt = report?.generatedAt {
                            Text("Last checked \(generatedAt.formatted(date: .omitted, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button {
                        Task { await runCheck() }
                    } label: {
                        Label(isChecking ? "Checking…" : "Check Ohm", systemImage: "stethoscope")
                    }
                    .disabled(isChecking || diagnostics == nil)
                }

                if let statusBanner {
                    Text(statusBanner)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("System Health")
            }

            if let findings = report?.findings, !findings.isEmpty {
                Section("Live Findings") {
                    ForEach(findings) { finding in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: symbol(for: finding.severity))
                                .foregroundStyle(color(for: finding.severity))
                                .frame(width: 16)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(finding.title)
                                        .font(.system(size: 12.5, weight: .medium))
                                    Text(finding.subsystem)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Text(finding.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            if let sync = cloudSync {
                Section("iCloud Sync") {
                    let syncStatus = sync.status
                    LabeledContent("Status", value: String(localized: syncStatus.phase.title))
                    LabeledContent("Account", value: String(localized: syncStatus.account.title))
                    if let cloudCount = syncStatus.observedCloudRecords {
                        LabeledContent("iCloud Records", value: "\(cloudCount)")
                    }
                    HStack(spacing: 8) {
                        Button("Sync Now") {
                            Task {
                                await sync.refresh()
                                statusBanner = "Triggered iCloud sync."
                                await runCheck()
                            }
                        }
                        if syncStatus.conflict != nil {
                            Button("Keep This Mac") {
                                pendingConflictChoice = .keepThisMac
                            }
                            Button("Use iCloud") {
                                pendingConflictChoice = .useICloud
                            }
                        }
                    }
                }
            }

            if let cards = report?.humanCards, !cards.isEmpty {
                Section("Needs Your Attention") {
                    ForEach(cards) { card in
                        HStack(alignment: .center, spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(card.title)
                                    .font(.system(size: 12.5, weight: .medium))
                                Text(card.reason)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(card.buttonLabel) {
                                onNavigate(section(for: card.destination))
                            }
                        }
                    }
                }
            }

            if let proposals = report?.proposals.filter({ $0.tier == .confirmable }), !proposals.isEmpty {
                Section("Quick Fixes") {
                    ForEach(proposals.prefix(8)) { proposal in
                        HStack(alignment: .center, spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(proposal.title)
                                    .font(.system(size: 12.5, weight: .medium))
                                Text("\(proposal.beforeValue) -> \(proposal.afterValue) · \(proposal.scope)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Apply") {
                                Task { await apply(proposal) }
                            }
                        }
                    }
                }
            }

            let repairs = report?.recentRepairs ?? OhmDiagnosticJournal.shared.recentRepairs(limit: 15)
            Section("Changes Ohm Made") {
                if repairs.isEmpty {
                    Text("No self-healing changes recorded in this session.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(repairs) { repair in
                        HStack(alignment: .center, spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(repair.summary)
                                    .font(.system(size: 12.5, weight: .medium))
                                Text("\(repair.beforeValue) -> \(repair.afterValue) · \(repair.scope)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if repair.undoneAt != nil {
                                Text("Undone")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else if repair.isUndoable {
                                Button("Undo") {
                                    Task { await undo(repair) }
                                }
                            }
                        }
                    }
                }
            }

            let events = report?.recentEvents ?? OhmDiagnosticJournal.shared.recentEvents(limit: 20)
            if !events.isEmpty {
                Section("Recent Redacted Log") {
                    ForEach(events.suffix(12).reversed()) { event in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(event.subsystem)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                if let host = event.host {
                                    Text(host)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(event.timestamp.formatted(date: .omitted, time: .standard))
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            Text(event.message)
                                .font(.caption)
                                .foregroundStyle(event.severity == .error ? .red : .primary)
                        }
                        .padding(.vertical, 1)
                    }
                }
            }

            Section("Report a Bug") {
                Text(
                    "Generates a local diagnostic summary with secrets and URL parameters stripped. Nothing is uploaded automatically."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    Button(copiedReport ? "Copied Redacted Report" : "Copy Redacted Bug Report") {
                        copyBugReport()
                    }
                    Button("Open GitHub Issue Draft") {
                        openGitHubIssueDraft()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .task {
            await runCheck()
        }
        .confirmationDialog(
            pendingConflictChoice == .keepThisMac ? "Keep This Mac’s Data?" : "Replace With iCloud Data?",
            isPresented: Binding(
                get: { pendingConflictChoice != nil },
                set: { if !$0 { pendingConflictChoice = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let choice = pendingConflictChoice, let sync = cloudSync {
                Button(choice == .keepThisMac ? "Keep This Mac" : "Use iCloud", role: .destructive) {
                    Task {
                        if choice == .keepThisMac {
                            await sync.resolveUsingThisDevice()
                        } else {
                            await sync.resolveUsingICloud()
                        }
                        pendingConflictChoice = nil
                        await runCheck()
                    }
                }
                Button("Cancel", role: .cancel) { pendingConflictChoice = nil }
            }
        } message: {
            Text("Choosing a copy replaces the other side during iCloud reconciliation.")
        }
    }

    // MARK: - Actions

    private func runCheck() async {
        guard let diagnostics else { return }
        isChecking = true
        defer { isChecking = false }
        if let fresh = try? await diagnostics.diagnose(AgentDiagnoseRequest(scope: "all")) {
            report = fresh
        }
    }

    private func apply(_ proposal: AgentRepairProposal) async {
        guard let diagnostics else { return }
        do {
            let outcome = try await diagnostics.applyRepair(proposal)
            if outcome.ok {
                OhmDiagnosticJournal.shared.recordRepair(
                    OhmRepairRecord(
                        actionKind: proposal.actionKind.rawValue,
                        summary: proposal.title,
                        scope: proposal.scope,
                        host: proposal.host,
                        beforeValue: outcome.beforeValue,
                        afterValue: outcome.afterValue,
                        verified: outcome.verified,
                        isUndoable: outcome.isUndoable,
                        undoPayloadJSON: outcome.undoPayloadJSON
                    ))
            }
            statusBanner = outcome.verificationDetail
            await runCheck()
        } catch {
            statusBanner = error.localizedDescription
        }
    }

    private func undo(_ repair: OhmRepairRecord) async {
        guard let diagnostics else { return }
        do {
            let outcome = try await diagnostics.undoRepair(repair)
            if outcome.ok {
                OhmDiagnosticJournal.shared.markRepairUndone(id: repair.id)
            }
            statusBanner = outcome.verificationDetail
            await runCheck()
        } catch {
            statusBanner = error.localizedDescription
        }
    }

    private func copyBugReport() {
        guard let draft = diagnostics?.buildBugReportDraft(symptom: report?.summary ?? "Issue in Ohm") else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(draft.markdown, forType: .string)
        copiedReport = true
        statusBanner = "Copied redacted diagnostic report to clipboard."
        Task {
            try? await Task.sleep(for: .seconds(2))
            copiedReport = false
        }
    }

    private func openGitHubIssueDraft() {
        guard let draft = diagnostics?.buildBugReportDraft(symptom: report?.summary ?? "Issue in Ohm"),
            let url = URL(string: draft.githubIssueURL)
        else { return }
        NSWorkspace.shared.open(url)
    }

    private func symbol(for severity: AgentDiagnosticFinding.Severity) -> String {
        switch severity {
        case .healthy: "checkmark.circle.fill"
        case .info: "info.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .issue: "xmark.octagon.fill"
        }
    }

    private func color(for severity: AgentDiagnosticFinding.Severity) -> Color {
        switch severity {
        case .healthy: .green
        case .info: .secondary
        case .warning: .orange
        case .issue: .red
        }
    }

    private func section(for destination: String) -> OrbitSettingsView.SectionID {
        switch destination {
        case "adBlocker": .adBlocker
        case "spaces": .spaces
        case "passwords": .passwords
        case "extensions": .extensions
        case "aiAndMemory": .aiAndMemory
        case "devices": .devices
        case "privacy": .privacy
        case "advanced": .advanced
        case "health": .health
        default: .general
        }
    }
}
