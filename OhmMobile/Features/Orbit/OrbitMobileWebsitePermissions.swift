import SwiftUI

/// What each website may do in one Space, to change or forget, in Settings.
struct OrbitMobileWebsitePermissions: View {
    // MARK: - Variables

    let core: OhmKernel
    let space: SpaceModel

    // MARK: - Body

    var body: some View {
        let records = core.state.sitePermissions[space.id] ?? []
        if !records.isEmpty { section(records) }
    }

    private func section(_ records: [SitePermissionRecordState]) -> some View {
        Section("Website permissions") {
            ForEach(records) { record in
                BrowserSitePermissionPicker(core: core, record: record) {
                    Label {
                        Text(verbatim: record.siteName).lineLimit(1).truncationMode(.middle)
                        Text(record.permission.title)
                    } icon: {
                        Image(systemName: record.permission.symbol)
                    }
                }
            }
            .onDelete { places in
                for id in places.map({ records[$0].id }) {
                    core.changeSitePermission(ResetSitePermission(recordID: id))
                }
            }
            if records.count > 1 {
                Button("Remove All", role: .destructive) {
                    core.changeSitePermission(ResetSpacePermissions(spaceID: space.id))
                }
            }
        }
    }
}
