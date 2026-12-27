import SwiftUI

struct BrowserLaunchRecoveryView<Value>: View {
    // MARK: - Variables

    let launch: BrowserApplicationLaunch<Value>
    @State private var confirmsRestore = false

    // MARK: - Body

    var body: some View {
        if let failure = launch.failure {
            VStack(spacing: 16) {
                Text("Ohm couldn’t open your session.").font(.headline)
                Text(failure.localizedDescription).foregroundStyle(.secondary)
                if let error = launch.recoveryError {
                    Text(error).font(.callout).foregroundStyle(OhmStatusTone.danger.color)
                }
                Button("Try Again", action: launch.retry).keyboardShortcut(.defaultAction)
                if let date = failure.checkpointDate {
                    let when = date.formatted(date: .abbreviated, time: .shortened)
                    Button("Restore from \(when)") { confirmsRestore = true }
                        .confirmationDialog(
                            "Restore from \(when)?", isPresented: $confirmsRestore, titleVisibility: .visible
                        ) {
                            Button("Restore", role: .destructive, action: launch.restore)
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("Changes made after this checkpoint won’t appear in the restored session.")
                        }
                }
            }
            .multilineTextAlignment(.center)
            .padding(24)
        }
    }
}
