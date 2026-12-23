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
            OrbitSettingsRow("Questions") {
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
            }
            .orbitSettingsGroup()
            OrbitSettingsCaption(
                Text(
                    "Ask won’t check with you before it pays, or before it sends text from a page you’re signed in to somewhere else. A page that tricks it could spend your money or give away something private. For this Mac only."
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
