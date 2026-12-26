import SwiftUI

/// The saved logins for the site a handed over page is on. Choosing a part of one types it in the focused field there.
struct OrbitLivePasswordsMenu: View {
    // MARK: - Types

    /// What the list was read for. It is read again once any of it changes.
    private struct LoadKey: Equatable {
        let origin: String?
        let lockedSpaces: Set<UUID>
    }

    // MARK: - Variables

    let controller: AskTakeoverController
    let spaceAccess: BrowserSpaceAccessController
    @State private var passwords: OrbitLivePasswords
    @State private var filling: Task<Void, Never>?

    // MARK: - Initializers

    init(
        controller: AskTakeoverController, browser: BrowserStore, spaceAccess: BrowserSpaceAccessController,
        vault: OhmAgentVaultController
    ) {
        (self.controller, self.spaceAccess) = (controller, spaceAccess)
        _passwords = State(
            initialValue: OrbitLivePasswords(browser: browser, spaceAccess: spaceAccess, secrets: vault.secrets))
    }

    // MARK: - Body

    var body: some View {
        Menu {
            Group {
                if passwords.logins.isEmpty {
                    Button("No Saved Passwords", systemImage: "key.slash") {}.disabled(true)
                }
                ForEach(passwords.logins) { login in
                    Section {
                        if !login.username.isEmpty {
                            Button("Username", systemImage: "person") { controller.sendText(login.username) }
                        }
                        Button("Password", systemImage: "key.fill") { fill(.password, of: login) }
                        if login.hasCode {
                            Button("Verification Code", systemImage: "number") { fill(.code, of: login) }
                        }
                    } header: {
                        Label(login.username.nilIfEmpty ?? login.title, systemImage: "person.crop.circle")
                            .labelStyle(.titleAndIcon)
                    }
                }
            }
            .labelStyle(.titleAndIcon)
        } label: {
            Label("Passwords", systemImage: "key.fill").labelStyle(.iconOnly)
        }
        .menuStyle(.button).menuIndicator(.hidden)
        .disabled(!controller.acceptsInput)
        .help(Text("Passwords"))
        .accessibilityIdentifier("orbit-live-passwords")
        .task(id: LoadKey(origin: controller.siteOrigin, lockedSpaces: spaceAccess.lockedSpaceIDs)) {
            await passwords.load(for: controller.siteOrigin)
        }
        .onDisappear { filling?.cancel() }
    }

    // MARK: - Actions

    private func fill(_ part: OrbitLivePasswords.Part, of login: OrbitLivePasswords.Login) {
        guard let origin = controller.siteOrigin else { return }
        filling?.cancel()
        filling = Task {
            do {
                let secret = try await passwords.read(part, of: login.id, for: origin)
                guard !Task.isCancelled else { return }
                controller.sendSecret(secret, for: origin)
                await passwords.noteUse(of: login.id)
            } catch {
                guard !Task.isCancelled, let message = OrbitPasswordsModel.message(for: error) else { return }
                controller.tell(message)
            }
        }
    }
}
