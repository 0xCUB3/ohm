import LocalAuthentication
import SwiftUI

/// Asks the device's owner to unlock a Space, wherever a locked one shows.
struct SpaceUnlockButton: View {
    // MARK: - Variables

    let space: SpaceModel
    let access: BrowserSpaceAccessController
    var onUnlocked: () -> Void = {}

    @State private var failure: String?

    // MARK: - Body

    var body: some View {
        if SystemBrowserDeviceAuthenticator.isAvailable {
            let isAsking = access.lock(of: space) == .asking
            VStack(spacing: 8) {
                Button(isAsking ? "Unlocking…" : "Unlock", action: unlock).disabled(isAsking)
                if let failure {
                    Text(verbatim: failure)
                        .font(.caption)
                        .foregroundStyle(OhmStatusTone.danger.color)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .onChange(of: space.id) { failure = nil }
        } else {
            Text("Set a password for this device to unlock Spaces.")
        }
    }

    // MARK: - Actions

    private func unlock() {
        failure = nil
        Task {
            do {
                if try await access.unlockUnlessCanceled(space) { onUnlocked() }
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

/// Whether a Space asks for the device's owner before it shows. Shown only
/// while the Space is, so taking the lock away needs the owner too.
struct SpaceLockToggle: View {
    // MARK: - Variables

    let browser: BrowserStore
    let space: SpaceModel

    @State private var failure: String?

    // MARK: - Body

    var body: some View {
        Toggle(
            title,
            isOn: Binding {
                space.settings.requiresAuthentication
            } set: { asks in
                failure = browser.setSpaceLock(asks, in: space.id)?.localizedDescription
            }
        )
        .disabled(!space.settings.requiresAuthentication && !SystemBrowserDeviceAuthenticator.isAvailable)
        if let failure { Text(verbatim: failure).font(.caption).foregroundStyle(OhmStatusTone.danger.color) }
    }

    private var title: LocalizedStringKey {
        #if os(macOS)
            "Require Touch ID or password"
        #else
            "Require Face ID, Touch ID or passcode"
        #endif
    }
}

extension BrowserSpaceAccessController {
    /// Unlocks a Space for a view that says why it could not. Canceling is an answer, which needs no explanation.
    func unlockUnlessCanceled(_ space: SpaceModel) async throws -> Bool {
        do {
            return try await requestUnlock(of: space)
        } catch let error as LAError where [.userCancel, .appCancel, .systemCancel].contains(error.code) {
            return false
        }
    }
}
