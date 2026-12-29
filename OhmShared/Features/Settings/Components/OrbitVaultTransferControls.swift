import AuthenticationServices
import OhmCore
import SwiftUI
import UniformTypeIdentifiers

/// Starts an import or an export and shows the one thing there is to say about it: how to begin, how
/// far it is, or what it came to.
struct OrbitVaultTransferControls: View {
    // MARK: - Variables

    let browser: BrowserStore
    let vault: OhmAgentVaultController

    @State private var showsDetails = false
    @State private var choosesCSV = false

    /// Whether an import has items left, which starting an export would forget.
    private var hasPendingImport: Bool {
        switch vault.imports.state {
        case .reading, .ready, .working, .failed: true
        case .empty, .done: false
        }
    }

    /// Whether a file can be chosen: no export is running, and no import has items it would forget.
    private var canImportCSV: Bool {
        switch vault.imports.state {
        case .empty, .done, .failed(_, canRetry: false): !isExporting
        case .reading, .ready, .working, .failed: false
        }
    }

    private var isExporting: Bool {
        if case .working = vault.exports.state { true } else { false }
    }

    var body: some View {
        #if os(macOS)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    choosingCSV(importMenu)
                    exportButton
                }
                currentStatus
            }
            // One width in every state, so the centered form doesn't shift as the text changes.
            .frame(width: OrbitSettingsMetrics.captionWidth, alignment: .leading)
        #else
            // Rows of their own, since a tap on a form row presses every plain button in it.
            choosingCSV(Button("Import from CSV…") { choosesCSV = true }.disabled(!canImportCSV))
            exportButton
            currentStatus
        #endif
    }

    // MARK: - Actions - Starting

    #if os(macOS)
        private var importMenu: some View {
            Menu("Import") {
                Group {
                    Button("From Passwords…", systemImage: "key") { OrbitSettingsPlatform.openApplePasswordsApp() }
                    Button("From CSV…", systemImage: "tablecells") { choosesCSV = true }
                        .disabled(!canImportCSV)
                }
                .labelStyle(.titleAndIcon)
            }
            .fixedSize()
            .disabled(isExporting)
        }
    #endif

    private var exportButton: some View {
        OrbitVaultExportButton(title: "Export Passwords…", ids: nil, browser: browser, vault: vault)
            .disabled(hasPendingImport || isExporting)
    }

    private func choosingCSV(_ control: some View) -> some View {
        control.fileImporter(isPresented: $choosesCSV, allowedContentTypes: [.commaSeparatedText]) { result in
            guard case .success(let file) = result else { return }
            vault.imports.importCSV(from: file, browser: browser)
        }
    }

    // MARK: - Actions - Status

    private var currentStatus: some View {
        status.onChange(of: hasPendingImport) { showsDetails = false }
    }

    @ViewBuilder
    private var status: some View {
        switch vault.imports.state {
        case .empty: exportStatus
        case .reading: waiting("Reading passwords…")
        case .ready(let preview): ready(preview)
        case .working(let progress): working(progress)
        case .done(let report): imported(report)
        case .failed(let message, let canRetry): failed(message, canRetry: canRetry)
        }
    }

    @ViewBuilder
    private var exportStatus: some View {
        switch vault.exports.state {
        case .idle:
            #if os(macOS)
                note("In Passwords, choose File > Export Data to Another App, then choose Ohm.")
            #else
                note("To import, open Apple Passwords, choose Export Data to Another App, then choose Ohm.")
            #endif
        case .working: waiting("Exporting passwords…")
        case .done(let report):
            HStack(alignment: .firstTextBaseline) {
                note(
                    "Exported \(report.passwords) passwords, \(report.codes) verification codes and \(report.passkeys) passkeys."
                )
                if !report.leftOut.isEmpty { details(report.leftOut, keptBoth: 0) }
            }
        case .failed(let message): error(message)
        }
    }

    private func ready(_ preview: VaultImport.Preview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if preview.completed > 0 {
                note("Stopped after \(preview.completed) of \(preview.report.total) items. They’re saved.")
            } else {
                result(preview.report, isDone: false)
            }
            HStack {
                Button(preview.completed > 0 ? "Continue" : "Import") { vault.imports.start() }
                    .buttonStyle(.borderedProminent)
                Button(preview.completed > 0 ? "Discard the Rest" : "Cancel", role: .cancel) {
                    vault.imports.dismiss()
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private func working(_ progress: VaultImport.Progress) -> some View {
        HStack {
            ProgressView(value: Double(progress.completed), total: Double(max(progress.total, 1))) {
                EmptyView()
            } currentValueLabel: {
                Text("\(progress.completed) of \(progress.total)").monospacedDigit()
            }
            .frame(maxWidth: 260)
            Button("Cancel") { vault.imports.stop() }
                .buttonStyle(.bordered)
        }
    }

    private func imported(_ report: CXFImportReport) -> some View { result(report, isDone: true) }

    private func failed(_ message: String, canRetry: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            error(message)
            HStack {
                if canRetry { Button("Try Again") { vault.imports.start() } }
                Button("Dismiss") { vault.imports.dismiss() }
            }
            .buttonStyle(.bordered)
        }
    }

    // MARK: - Actions - Results

    /// What every incoming item came to, in one sentence whose numbers add up.
    private func result(_ report: CXFImportReport, isDone: Bool) -> some View {
        HStack(alignment: .firstTextBaseline) {
            note(Text(verbatim: sentence(report, isDone: isDone)))
            if !report.leftOut.isEmpty || report.keptBoth > 0 {
                details(report.leftOut, keptBoth: report.keptBoth)
            }
        }
    }

    private func sentence(_ report: CXFImportReport, isDone: Bool) -> String {
        guard report.total > 0 else { return String(localized: "\(report.exporterDisplayName) sent no items.") }
        var parts: [String] = []
        if report.added > 0 {
            parts.append(
                isDone ? String(localized: "\(report.added) added") : String(localized: "\(report.added) to add"))
        }
        if report.updated > 0 {
            parts.append(
                isDone
                    ? String(localized: "\(report.updated) updated") : String(localized: "\(report.updated) to update"))
        }
        if report.alreadyHere > 0 { parts.append(String(localized: "\(report.alreadyHere) already here")) }
        if report.notImported > 0 {
            let reasons = report.reasons.map { String(localized: $0.omission.counted($0.count)) }
            let list = reasons.formatted(.list(type: .and, width: .narrow))
            parts.append(
                isDone
                    ? String(localized: "\(report.notImported) not imported (\(list))")
                    : String(localized: "\(report.notImported) can’t be imported (\(list))"))
        }
        return String(localized: "\(report.total) items: \(parts.joined(separator: ", ")).")
    }

    /// The items that stayed behind, by title. They are shown here and nowhere else.
    @ViewBuilder
    private func details(_ leftOut: [CXFImportReport.LeftOut], keptBoth: Int) -> some View {
        #if os(macOS)
            Button("Details…") { showsDetails = true }
                .buttonStyle(.link)
                .font(.subheadline)
                .sheet(isPresented: $showsDetails) {
                    OrbitSettingsSheet {
                        List { detailRows(leftOut, keptBoth: keptBoth) }.orbitSettingsBorder()
                    }
                }
        #else
            DisclosureGroup("Details", isExpanded: $showsDetails) { detailRows(leftOut, keptBoth: keptBoth) }
        #endif
    }

    @ViewBuilder
    private func detailRows(_ leftOut: [CXFImportReport.LeftOut], keptBoth: Int) -> some View {
        if keptBoth > 0 {
            Text("Kept beside another login for the same account: \(keptBoth)")
        }
        rows(leftOut.filter { !$0.isPartial }) { "\(String(localized: $0.title)) (\($1))" }
        rows(leftOut.filter(\.isPartial)) { String(localized: "Left out: \(String(localized: $0.title)) (\($1))") }
    }

    private func rows(
        _ leftOut: [CXFImportReport.LeftOut], header: @escaping (CXFOmission, Int) -> String
    ) -> some View {
        let groups = Dictionary(grouping: leftOut, by: \.omission)
        return ForEach(groups.keys.sorted()) { omission in
            let items = groups[omission] ?? []
            Section {
                ForEach(items) { item in
                    if item.title.isEmpty { Text("Untitled") } else { Text(verbatim: item.title).lineLimit(1) }
                }
            } header: {
                Text(verbatim: header(omission, items.count))
            }
        }
    }

    // MARK: - Actions - Text

    private func waiting(_ text: LocalizedStringKey) -> some View {
        HStack {
            ProgressView().controlSize(.small)
            note(text)
        }
    }

    private func note(_ text: LocalizedStringKey) -> some View { note(Text(text)) }

    private func note(_ text: Text, isError: Bool = false) -> some View {
        #if os(macOS)
            OrbitSettingsCaption(text, isError: isError)
        #else
            text
                .font(.subheadline)
                .foregroundStyle(isError ? AnyShapeStyle(OhmStatusTone.danger.color) : AnyShapeStyle(.secondary))
        #endif
    }

    private func error(_ message: String) -> some View { note(Text(verbatim: message), isError: true) }
}

/// Exports the saved passwords, or the ones selected, through the system's sheet.
struct OrbitVaultExportButton: View {
    // MARK: - Variables

    let title: LocalizedStringKey
    /// The logins and passkeys to export, or nil for everything saved.
    let ids: Set<UUID>?
    let browser: BrowserStore
    let vault: OhmAgentVaultController

    var body: some View {
        if #available(macOS 26.0, iOS 26.0, *) {
            SystemExportButton(title: title) { exporter in
                vault.imports.dismiss()
                Task { await vault.exports.export(only: ids, browser: browser, through: exporter) }
            }
        } else {
            Button(title) {}
                .disabled(true)
                .help("Requires macOS 26 or later.")
        }
    }

    /// Reads the system's exporter, which knows the window its sheet belongs over.
    @available(macOS 26.0, iOS 26.0, *)
    private struct SystemExportButton: View {
        let title: LocalizedStringKey
        let export: (SystemVaultCredentialExporter) -> Void

        @Environment(\.credentialExportManager) private var manager

        var body: some View {
            Button(title) { export(SystemVaultCredentialExporter(manager)) }
        }
    }
}
