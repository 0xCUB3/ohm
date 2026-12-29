import CloudKit
import Foundation

extension BrowserCloudSyncController {
    convenience init(
        core: OhmKernel,
        configuration: BrowserCloudSyncConfiguration? = .configured(),
        defaults: UserDefaults? = nil
    ) {
        if defaults == nil,
            BrowserLaunchEnvironment.current.requiresIsolation
        {
            self.init(
                core: core,
                configuration: nil,
                remoteService: nil,
                transportFactory: nil
            )
            return
        }
        let remoteService = configuration.map {
            CloudKitBrowserCloudSyncRemoteService(configuration: $0)
        }
        let transportFactory = configuration.map {
            CloudKitBrowserCloudSyncTransportFactory(
                configuration: $0,
                core: core
            )
        }
        self.init(
            core: core,
            configuration: configuration,
            remoteService: remoteService,
            transportFactory: transportFactory
        )
        observeAccountChanges(named: .CKAccountChanged)
    }
}
