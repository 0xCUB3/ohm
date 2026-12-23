#if os(macOS)
    import OhmCore
    import SwiftUI

    /// The switch that lets Full Access do everything without asking, which belongs to this Mac alone.
    struct OrbitAskQuestionsRow: View {
        // MARK: - Variables

        let hasFullAccess: Bool
        @State private var questions = OhmAskQuestions.current
        @State private var isChecking = false

        // MARK: - Body

        var body: some View {
            Toggle(
                "Never ask in Full Access",
                isOn: Binding(
                    get: { questions == .none },
                    set: { wanted in
                        guard wanted else {
                            questions = OhmAskQuestions.askEverything()
                            return
                        }
                        isChecking = true
                        Task {
                            questions = await OhmAskQuestions.askNothing()
                            isChecking = false
                        }
                    })
            )
            .disabled(isChecking)
            .accessibilityIdentifier("orbit-ask-no-questions")
            OrbitSettingsCaption(
                Text(
                    "Ask, and agents that use the ohm command, won’t check with you before they pay, send text from a page you’re signed in to somewhere else, or change the instructions later chats follow. A page that tricks one could spend your money or give away something private. For this Mac only."
                ), underCheckbox: true)
            if questions == .exceptPayments {
                OrbitSettingsCaption(Text("You already let it pay without asking."), underCheckbox: true)
                Button("Ask About Payments Again") { questions = OhmAskQuestions.askEverything() }
            } else if !hasFullAccess {
                OrbitSettingsCaption(
                    Text("Works only when Agent permissions is Full Access."), underCheckbox: true)
            }
        }
    }
#endif
