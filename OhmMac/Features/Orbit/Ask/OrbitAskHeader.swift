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

    /// The chat just settled, as it was before.
    struct Settled: Equatable {
        let chat: BrowserAskThread
        let wasOpen: Bool
    }

    /// A part of the header made again for each conversation, which only the conversation's own view knows.
    struct Part<Content: View>: View {
        let header: OrbitAskHeader
        @ViewBuilder let content: () -> Content

        var body: some View {
            content()
        }
    }

    // MARK: - Variables

    /// The repository of the conversation's folder.
    let git = OrbitAskGitModel()
    var showsThreadList = false
    /// Counts the times the chat list opened, from the title or from the toolbar's overflow menu.
    var threadListOpenings = 0
    var recentlySettled: Settled?
    @ObservationIgnored var content: Content? { didSet { if content != nil { contentRevision += 1 } } }
    /// Counts the conversations that took the header, for what was made before one did.
    private(set) var contentRevision = 0

    // MARK: - Mutators

    /// Forgets the conversation, whose view is gone.
    func reset() {
        showsThreadList = false
        recentlySettled = nil
        content = nil
        git.follow(nil)
    }
}
