import Foundation
import Security

extension BrowserCloudSyncConfiguration {
    /// The container the app syncs with, or nil in a build signed without one: CloudKit ends a process that asks for
    /// a container it may not use.
    static func configured(in bundle: Bundle = .main) -> BrowserCloudSyncConfiguration? {
        guard
            let identifier = bundle.object(
                forInfoDictionaryKey: "OhmCloudKitContainerIdentifier"
            ) as? String,
            identifier.hasPrefix("iCloud."),
            isGranted(identifier)
        else { return nil }
        return BrowserCloudSyncConfiguration(containerIdentifier: identifier)
    }

    private static func isGranted(_ identifier: String) -> Bool {
        #if os(macOS)
            let key = CloudKitBrowserCloudSyncRemoteService.containerEntitlementName as CFString
            guard let task = SecTaskCreateFromSelf(nil) else { return false }
            return (SecTaskCopyValueForEntitlement(task, key, nil) as? [String])?.contains(identifier) == true
        #else
            return true
        #endif
    }
}
