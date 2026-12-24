import SwiftUI

/// Whether a website may do what `record` says, to change. One the system asks about each time, or the app's settings
/// start, can't be allowed ahead of time.
struct BrowserSitePermissionPicker<Label: View>: View {
    let core: OhmKernel
    let record: SitePermissionRecordState
    @ViewBuilder let label: Label

    var body: some View {
        Picker(
            selection: Binding(
                get: { record.decision.grants },
                set: {
                    core.changeSitePermission(
                        DecideSitePermission(
                            spaceID: record.spaceID, origin: record.origin, permission: record.permission,
                            detail: record.detail, decision: $0 ? .grantPersistently : .denyPersistently))
                })
        ) {
            if record.decision.grants || !record.permission.isAskedBySystem && !record.permission.followsAppSettings {
                Text("Allow").tag(true)
            }
            Text("Block").tag(false)
        } label: {
            label
        }
    }
}

extension OhmKernel {
    /// Changes what a website may do, as a person's list of permissions asks.
    func changeSitePermission(_ intent: some SitePermissionIntent) {
        do { _ = try send(intent) } catch {
            DiagnosticLog.pages.notice("The core refused a website permission: \(DiagnosticLog.describe(error))")
        }
    }
}
