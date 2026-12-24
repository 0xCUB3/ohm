import OhmCore
import SwiftUI

/// Adds a login, or changes one.
struct OrbitPasswordEditor: View {
    // MARK: - Variables

    let model: OrbitPasswordsModel
    let draft: OrbitPasswordDraft

    @Environment(\.dismiss) private var dismiss
    @State private var secret: VaultSecret
    /// The websites as text, after the one a saved login keeps.
    @State private var websites: String
    @State private var setupKey: String
    @State private var isSaving = false
    @State private var failure: String?

    // MARK: - Initializers

    init(model: OrbitPasswordsModel, draft: OrbitPasswordDraft) {
        self.model = model
        self.draft = draft
        _secret = State(initialValue: draft.secret)
        _websites = State(initialValue: draft.secret.sites.dropFirst().map(\.description).joined(separator: ", "))
        _setupKey = State(initialValue: draft.secret.codeLink ?? "")
    }

    private var canSave: Bool {
        !isSaving && !(secret.password.isEmpty && setupKey.isEmpty)
            && !(draft.isNew && websites.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    private var title: LocalizedStringKey { draft.isNew ? "New Password" : "Edit Password" }

    var body: some View {
        NavigationStack {
            Form {
                fields
                if !draft.isNew {
                    Section { Button("Delete Password…", role: .destructive, action: delete) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(title)
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(!canSave) }
            }
        }
        #if os(macOS)
            .frame(width: 460, height: draft.isNew ? 440 : 520)
        #endif
    }

    // MARK: - Actions - Layout

    @ViewBuilder
    private var fields: some View {
        Section {
            field("Title", text: $secret.title, prompt: "Optional")
            field("User Name", text: $secret.username, prompt: "user")
            field("Password", text: $secret.password, prompt: "password").privacySensitive()
            Button("Create Strong Password") { secret.password = model.makePassword() ?? secret.password }
        }
        Section {
            if let origin = draft.secret.sites.first {
                LabeledContent("Website") {
                    Text(verbatim: origin.shortName).lineLimit(1).truncationMode(.middle)
                }
                field("Other Websites", text: $websites, prompt: "example.com, example.org")
            } else {
                field("Website", text: $websites, prompt: "example.com")
            }
            field("Setup Key", text: $setupKey, prompt: "For verification codes")
        }
        Section("Notes") {
            TextField("Notes", text: $secret.notes, prompt: Text("Add Notes"), axis: .vertical)
                .labelsHidden()
                .lineLimit(3...6)
        }
        if let failure {
            Text(verbatim: failure).font(.subheadline).foregroundStyle(OhmStatusTone.danger.color)
        }
    }

    /// A field that leaves what is typed exactly as typed.
    private func field(
        _ title: LocalizedStringKey, text: Binding<String>, prompt: LocalizedStringKey
    ) -> some View {
        LabeledContent(title) {
            TextField(title, text: text, prompt: Text(prompt))
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .autocorrectionDisabled()
                #if os(iOS)
                    .textInputAutocapitalization(.never)
                #endif
        }
    }

    // MARK: - Actions - Saving

    private func save() {
        var secret = secret
        do {
            let added = try websites.split(separator: ",").map { try VaultSecrets.site(String($0)) }
            secret.sites = Array(draft.secret.sites.prefix(1)) + added
            secret.codeLink = try VaultSecrets.codeLink(setupKey)
        } catch {
            failure = OrbitPasswordsModel.message(for: error)
            return
        }
        isSaving = true
        failure = nil
        Task { [secret] in
            do {
                try await model.save(secret, isNew: draft.isNew)
                dismiss()
            } catch {
                failure = OrbitPasswordsModel.message(for: error)
                isSaving = false
            }
        }
    }

    /// Asks over the list, once this sheet is out of the way.
    private func delete() {
        let doomed = (model.items ?? []).filter { $0.id == draft.id }
        dismiss()
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            model.deleting = doomed
        }
    }
}
