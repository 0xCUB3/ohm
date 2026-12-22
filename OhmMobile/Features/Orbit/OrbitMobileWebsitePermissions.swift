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
                Picker(
                    selection: Binding(get: { record.decision.grants }, set: { decide($0, record) })
                ) {
                    if record.permission.canBeAllowed || record.decision.grants { Text("Allow").tag(true) }
                    Text("Block").tag(false)
                } label: {
                    Label {
                        Text(verbatim: record.siteName).lineLimit(1).truncationMode(.middle)
                        Text(record.permission.title)
                    } icon: {
                        Image(systemName: record.permission.symbol)
                    }
                }
            }
            .onDelete { places in
                for id in places.map({ records[$0].id }) { send(ResetSitePermission(recordID: id)) }
            }
            if records.count > 1 {
                Button("Remove All", role: .destructive) { send(ResetSpacePermissions(spaceID: space.id)) }
            }
        }
    }

    // MARK: - Actions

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
