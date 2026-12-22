import Foundation
import Observation

/// An engine that comes apart from the app. The person downloads it, from
/// Settings or as a page first needs it, and can remove it again.
@MainActor
protocol EngineInstallation: AnyObject, Observable {
    var state: EngineInstallationState { get }
    var version: String { get }
    /// How much is downloaded, and how much it takes once here, in bytes.
    var size: Int64 { get }
    var sizeOnDisk: Int64 { get }
    /// Whether this launch started the engine, which then stays until it ends.
    var isRunning: Bool { get }

    func download()
    /// Stops the download, and leaves nothing of it.
    func cancel()
    func remove()
}

enum EngineInstallationState: Equatable {
    case missing
    /// How much has arrived, from 0 to 1.
    case fetching(Double)
    case unpacking
    case failed(String)
    case ready
}
