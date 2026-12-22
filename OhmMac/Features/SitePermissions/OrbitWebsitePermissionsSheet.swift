import SwiftUI

/// What each website may do in one Space, in every engine, to change or forget.
struct OrbitWebsitePermissionsSheet: View {
    // MARK: - Variables

    let core: OhmKernel
    let space: SpaceModel
    @State private var query = ""
    @State private var selected: Set<UUID> = []

    private var records: [SitePermissionRecordState] {
        let all = core.state.sitePermissions[space.id] ?? []
        return query.isEmpty ? all : all.filter { $0.siteName.localizedStandardContains(query) }
    }

    var body: some View {
        OrbitSettingsSheet {
            OrbitSettingsSearchField(text: $query)
            List(records, selection: $selected) { row($0) }
                .orbitSettingsList(empty: records.isEmpty && query.isEmpty ? "No Website Permissions" : nil)
        } actions: {
            Button("Remove") {
                for id in selected { send(ResetSitePermission(recordID: id)) }
                selected = []
            }
            .disabled(selected.isEmpty)
            Button("Remove All") { send(ResetSpacePermissions(spaceID: space.id)) }
                .disabled(records.isEmpty)
        }
    }

    // MARK: - Actions - Rows

    private func row(_ record: SitePermissionRecordState) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: record.siteName).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            Label(record.permission.title, systemImage: record.permission.symbol)
                .labelStyle(.titleAndIcon)
                .foregroundStyle(.secondary)
            Picker(
                record.permission.title,
                selection: Binding(get: { record.decision.grants }, set: { decide($0, record) })
            ) {
                if record.permission.canBeAllowed || record.decision.grants { Text("Allow").tag(true) }
                Text("Block").tag(false)
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    private func decide(_ allows: Bool, _ record: SitePermissionRecordState) {
        send(
            DecideSitePermission(
                spaceID: record.spaceID, origin: record.origin, permission: record.permission, detail: record.detail,
                decision: allows ? .grantPersistently : .denyPersistently))
    }

    private func send(_ intent: some SitePermissionIntent) {
        do { _ = try core.send(intent) } catch {
            DiagnosticLog.pages.notice("The core refused a website permission: \(DiagnosticLog.describe(error))")
        }
    }
}

extension SitePermission {
    /// Whether a website can be allowed ahead of time, which one the system
    /// asks about each time, or the app's settings start, never is.
    fileprivate var canBeAllowed: Bool { !isAskedBySystem && !followsAppSettings }
}
