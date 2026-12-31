import Foundation

/// The commands an engine that has not started yet runs once it does, in
/// order.
struct DeferredEngineCommands {
    // MARK: - Types

    private struct Entry {
        let bytes: [UInt8]
        let command: EngineCommand?
    }

    // MARK: - Variables

    private var entries: [Entry] = []

    var bytes: [[UInt8]] { entries.map(\.bytes) }

    // MARK: - Actions - Commands

    /// Keeps `bytes`, which say `command`, or nothing this build can read.
    mutating func append(_ bytes: [UInt8], saying command: EngineCommand?) {
        entries.append(Entry(bytes: bytes, command: command))
    }

    /// Takes out each write of cookies that `erasure`, answered before the
    /// engine starts, erases, so none brings them back later. A sign-in goes
    /// whole when any of its cookies does. Answers the writes it took out.
    mutating func removeWrites(erasedBy erasure: EngineCommand) -> [WriteSiteCookies] {
        var removed: [WriteSiteCookies] = []
        entries.removeAll { entry in
            guard case .writeSiteCookies(let write)? = entry.command, erasure.erases(write) else { return false }
            removed.append(write)
            return true
        }
        return removed
    }
}

extension EngineCommand {
    /// Whether this erases any cookie `write` keeps.
    fileprivate func erases(_ write: WriteSiteCookies) -> Bool {
        switch self {
        case .eraseProfileData(let erase): erase.profileID == write.profileID
        case .eraseBrowsingData(let erase):
            erase.profileID == write.profileID && erase.categories.contains(.siteData)
        case .eraseSiteData(let erase):
            erase.profileID == write.profileID && erase.categories.contains(.siteData)
                && write.cookies.contains {
                    BrowserWebsiteDataStore.matchesCookieForRemoval($0, hosts: erase.hosts)
                }
        default: false
        }
    }
}
