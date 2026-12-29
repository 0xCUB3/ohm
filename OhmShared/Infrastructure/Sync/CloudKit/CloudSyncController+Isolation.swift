import CloudKit
import Foundation

extension BrowserCloudSyncController {
    static func isolated(
        core: OhmKernel,
        environment: BrowserLaunchEnvironment = .current,
        configuration: BrowserCloudSyncConfiguration? = .configured()
    ) -> BrowserCloudSyncController {
        guard let configuration = configuration?.isolated(for: environment),
            environment.persistentIsolationID != nil
        else {
            return BrowserCloudSyncController(
                core: core, configuration: nil, remoteService: nil, transportFactory: nil)
        }
        let controller = BrowserCloudSyncController(
            core: core, configuration: configuration,
            remoteService: CloudKitBrowserCloudSyncRemoteService(configuration: configuration),
            transportFactory: CloudKitBrowserCloudSyncTransportFactory(configuration: configuration, core: core)
        )
        controller.observeAccountChanges(named: .CKAccountChanged)
        return controller
    }
}
