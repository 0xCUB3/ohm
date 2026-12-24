import SwiftUI

/// Asks the device's owner to unlock a Space, wherever a locked one shows.
struct SpaceUnlockButton: View {
    // MARK: - Variables

    let space: SpaceModel
    let access: BrowserSpaceAccessController
    var onUnlocked: () -> Void = {}

    // MARK: - Body

    var body: some View {
        if SystemBrowserDeviceAuthenticator.isAvailable {
            let isAsking = access.lock(of: space) == .asking
            Button(isAsking ? "Unlocking…" : "Unlock") {
                Task { if await access.unlock(space) { onUnlocked() } }
            }
            .disabled(isAsking)
        } else {
            Text("Set a password for this device to unlock Spaces.")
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
        if let failure { Text(verbatim: failure).font(.caption).foregroundStyle(.red) }
    }

    private var title: LocalizedStringKey {
        #if os(macOS)
            "Require Touch ID or password"
        #else
            "Require Face ID, Touch ID or passcode"
        #endif
    }
}
