import SwiftUI

/// Settings for the swipe actions, in the rows each platform's Settings has.
struct AskChatSwipeSettings: View {
    // MARK: - Variables

    @AppStorage(AskChatSwipes.storageKey) private var swipes = AskChatSwipes.standard

    // MARK: - Body

    var body: some View {
        #if os(macOS)
            OrbitSettingsRow("Swipe a chat left") {
                HStack {
                    Picker("Full swipe", selection: $swipes.full) { options(AskChatAction.allCases) }
                        .orbitSettingsPopUpWidth(OrbitSettingsMetrics.compactPopUpWidth)
                        .help("What a full swipe does, and the first button")
                    Picker("Second button", selection: $swipes.second) { options(seconds) }
                        .orbitSettingsPopUpWidth(OrbitSettingsMetrics.compactPopUpWidth)
                        .help("The second button")
                }
                .labelsHidden()
            }
        #else
            Section {
                Picker("Full Swipe", selection: $swipes.full) { options(AskChatAction.allCases) }
                Picker("Second Button", selection: $swipes.second) { options(seconds) }
                if swipes != .standard { Button("Reset Swipe Actions") { swipes = .standard } }
            } header: {
                Text("Swipe Actions")
            } footer: {
                Text("A full swipe runs the first button.")
            }
        #endif
    }

    private var seconds: [AskChatAction] { AskChatAction.allCases.filter { $0 != swipes.full } }

    // MARK: - Actions - Options

    private func options(_ actions: [AskChatAction]) -> some View {
        ForEach(actions) { Text(verbatim: $0.title).tag($0) }
    }
}
