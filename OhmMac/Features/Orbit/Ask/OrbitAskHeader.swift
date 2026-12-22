import AppKit
import Observation
import SwiftUI

/// What sits above an Ask conversation, for the window's toolbar to show there when it reaches that far.
@Observable
@MainActor
final class OrbitAskHeader {
    // MARK: - Types

    /// What the conversation puts in its header.
    struct Content {
        let history: @MainActor () -> NSView
        let threads: @MainActor () -> NSViewController
        let newThread: @MainActor () -> Void
        let actions: @MainActor () -> NSMenu
    }

    /// A part of the header made again for each conversation, which only the conversation's own view knows.
    struct Part<Content: View>: View {
        let header: OrbitAskHeader
        @ViewBuilder let content: () -> Content

        var body: some View {
            let _ = header.threadID
            content()
        }
    }

    // MARK: - Variables

    /// The conversation shown, or nil for a new one.
    var threadID: UUID?
    var showsThreadList = false
    var recentlySettledID: UUID?
    @ObservationIgnored var content: Content?

    // MARK: - Mutators

    /// Forgets the conversation, whose view is gone.
    func reset() {
        threadID = nil
        showsThreadList = false
        recentlySettledID = nil
        content = nil
    }
}
