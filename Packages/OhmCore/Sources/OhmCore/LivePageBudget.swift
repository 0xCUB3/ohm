import Foundation

/// Bounded budget for live `WKWebView` instances and cached tab snapshot memory.
/// Used by `BrowserStore` to eliminate RAM spikes across open tabs and on memory pressure.
public struct LivePageBudget: Sendable, Equatable, Codable {
    public var maxLivePages: Int
    public var livePages: Int = 0
    public var pinnedPages: Int = 0
    public var maxSnapshotKB: Int
    public var snapshotKB: Int = 0

    public init(maxLivePages: Int = 6, maxSnapshotKB: Int = 16_384) {
        self.maxLivePages = maxLivePages < 0 ? 0 : maxLivePages
        self.maxSnapshotKB = maxSnapshotKB < 0 ? 0 : maxSnapshotKB
    }

    // gdp: law live pages never exceed budget: livePages <= maxLivePages
    // gdp: law pinned pages never exceed live pages: pinnedPages <= livePages
    // gdp: law snapshot cache never exceeds budget: snapshotKB <= maxSnapshotKB

    public mutating func openPage() {
        if livePages < maxLivePages {
            livePages += 1
        }
    }

    public mutating func pinPage() {
        if pinnedPages < livePages {
            pinnedPages += 1
        }
    }

    public mutating func unpinPage() {
        if pinnedPages > 0 {
            pinnedPages -= 1
        }
    }

    public mutating func closePage() {
        if livePages > 0 {
            livePages -= 1
            if pinnedPages > livePages {
                pinnedPages = livePages
            }
        }
    }

    public mutating func storeSnapshot(kb: Int) {
        guard kb > 0 else { return }
        if maxSnapshotKB - snapshotKB >= kb {
            snapshotKB += kb
        } else {
            snapshotKB = maxSnapshotKB
        }
    }

    // gdp: law memory pressure reclaim clears snapshots and evicts unpinned pages: snapshotKB == 0 and livePages == pinnedPages
    public mutating func memoryPressureReclaim() {
        snapshotKB = 0
        livePages = pinnedPages
    }
}
