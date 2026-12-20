import Foundation

/// A request to erase what the engines keep for a profile, which the core
/// answers with a `DataDeleted` naming `requestID`.
protocol DataDeletionRequest: Intent {
    var requestID: UUID { get }
}

extension DeleteProfileData: DataDeletionRequest {}

extension DeleteSiteData: DataDeletionRequest {}
extension DeleteBrowsingData: DataDeletionRequest {}
extension ClearSpaceBrowsingData: DataDeletionRequest {}
