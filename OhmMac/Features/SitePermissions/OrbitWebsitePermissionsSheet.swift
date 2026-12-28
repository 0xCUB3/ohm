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
        OrbitSettingsSheet("Website Permissions") {
            OrbitSettingsSearchField(text: $query)
            List(records, selection: $selected) { row($0) }
                .orbitSettingsList(empty: records.isEmpty && query.isEmpty ? "No Website Permissions" : nil)
        } actions: {
            Button("Remove") {
                for id in selected { core.changeSitePermission(ResetSitePermission(recordID: id)) }
                selected = []
            }
            .disabled(selected.isEmpty)
            Button("Remove All") { core.changeSitePermission(ResetSpacePermissions(spaceID: space.id)) }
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
            BrowserSitePermissionPicker(core: core, record: record) { Text(record.permission.title) }
                .labelsHidden()
                .fixedSize()
        }
    }
}
