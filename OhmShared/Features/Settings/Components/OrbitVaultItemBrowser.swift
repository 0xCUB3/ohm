import LocalAuthentication
import OhmCore
import SwiftUI

/// What the person can do with a Space's saved logins. Each secret asks for the device owner first.
struct OrbitVaultItemActions {
    let reveal: (UUID) async throws -> VaultSecret
    let save: (_ secret: VaultSecret, _ isNew: Bool) async throws -> Void
    let delete: ([VaultListItem]) async throws -> Void
    let makePassword: () -> String?
}

/// A login being added or changed.
private struct OrbitVaultDraft: Identifiable {
    let secret: VaultSecret
    let isNew: Bool
    var id: UUID { secret.id }

    static var new: OrbitVaultDraft {
        OrbitVaultDraft(
            secret: VaultSecret(
                id: UUID(), title: "", username: "", password: "", sites: [], notes: "", codeLink: nil),
            isNew: true)
    }
}

#if os(macOS)
    /// The saved logins and passkeys beside everything about the selected one, as the Passwords app lays
    /// out: search above the list, and adding and deleting below it.
    struct OrbitVaultItemBrowser<ExportButton: View>: View {
        // MARK: - Static Variables

        private static var listWidth: CGFloat { 250 }

        // MARK: - Variables

        /// The Space's items, or nil until they are read.
        let items: [VaultListItem]?
        let actions: OrbitVaultItemActions
        let policy: (UUID) -> Binding<VaultAgentPolicy?>
        let defaultPolicy: VaultAgentPolicy
        @ViewBuilder let exportSelection: (Set<UUID>) -> ExportButton

        @State private var query = ""
        @State private var selection: Set<UUID> = []
        @State private var draft: OrbitVaultDraft?
        @State private var deleting: [VaultListItem] = []
        @State private var failure: String?

        private var selected: [VaultListItem] { (items ?? []).filter { selection.contains($0.id) } }

        var body: some View {
            HStack(alignment: .top, spacing: OrbitSettingsMetrics.listSpacing) {
                VStack(alignment: .leading, spacing: OrbitSettingsMetrics.listSpacing) {
                    OrbitSettingsSearchField(text: $query).accessibilityLabel("Search passwords")
                    list
                    HStack {
                        Button("Add Password", systemImage: "plus") { draft = .new }
                        Button("Delete", systemImage: "minus") { deleting = selected }
                            .disabled(selection.isEmpty)
                    }
                    .orbitSettingsListButton()
                }
                .frame(width: Self.listWidth)
                VStack(alignment: .leading, spacing: OrbitSettingsMetrics.listSpacing) {
                    detail
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .orbitSettingsBorder()
                    if let failure { OrbitSettingsCaption(failure: failure) }
                }
            }
            .frame(height: 380)
            .padding(OrbitSettingsMetrics.margin)
            .sheet(item: $draft) { OrbitVaultItemEditor(draft: $0, actions: actions) }
            .orbitVaultDeletion(of: $deleting, actions: actions, failure: $failure)
            .onChange(of: selection) { failure = nil }
        }

        // MARK: - Actions - Layout

        private var list: some View {
            let matches = VaultListItem.matches(for: query, in: items ?? [])
            return List(matches, selection: $selection) { OrbitVaultItemRow(item: $0) }
                .listStyle(.bordered)
                .orbitSettingsBorder()
                .onDeleteCommand { deleting = selected }
                .overlay {
                    if items == nil {
                        ProgressView().controlSize(.small)
                    } else if matches.isEmpty {
                        Text(query.isEmpty ? "No Passwords" : "No Results").foregroundStyle(.tertiary)
                    }
                }
        }

        @ViewBuilder
        private var detail: some View {
            let selected = selected
            if let item = selected.first, selected.count == 1 {
                VStack(spacing: 0) {
                    ScrollView {
                        Form {
                            OrbitVaultItemDetail(
                                item: item, actions: actions, policy: policy(item.id), defaultPolicy: defaultPolicy)
                        }
                        .formStyle(.columns)
                        .padding(OrbitSettingsMetrics.margin)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                    HStack {
                        Spacer()
                        Button("Delete…") { deleting = [item] }
                        if !item.isPasskey { Button("Edit…") { edit(item) } }
                    }
                    .padding(12)
                }
                .id(item.id)
            } else if selected.count > 1 {
                VStack(spacing: OrbitSettingsMetrics.listSpacing) {
                    Text("\(selected.count) Selected").foregroundStyle(.secondary)
                    exportSelection(Set(selected.map(\.id)))
                }
            } else {
                Text("No Selection").font(.title3).foregroundStyle(.tertiary)
            }
        }

        private func edit(_ item: VaultListItem) {
            Task {
                do {
                    failure = nil
                    draft = OrbitVaultDraft(secret: try await actions.reveal(item.id), isNew: false)
                } catch {
                    failure = OrbitVaultFailure.message(for: error)
                }
            }
        }
    }
#else
    /// The saved logins and passkeys in a grouped form. One row opens at a time to show, copy and change
    /// what it holds.
    struct OrbitVaultItemSection: View {
        // MARK: - Variables

        /// The Space's items, or nil until they are read.
        let items: [VaultListItem]?
        let actions: OrbitVaultItemActions
        let policy: (UUID) -> Binding<VaultAgentPolicy?>
        let defaultPolicy: VaultAgentPolicy

        @State private var query = ""
        @State private var openID: UUID?
        @State private var draft: OrbitVaultDraft?
        @State private var deleting: [VaultListItem] = []
        @State private var failure: String?

        var body: some View {
            let matches = VaultListItem.matches(for: query, in: items ?? [])
            Section("Passwords") {
                if let items, !items.isEmpty {
                    TextField("Search", text: $query)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                Button("Add Password", systemImage: "plus") { draft = .new }
                if items == nil {
                    ProgressView()
                } else if matches.isEmpty {
                    Text(query.isEmpty ? "No Passwords" : "No Results").foregroundStyle(.secondary)
                }
                if let failure { Text(verbatim: failure).foregroundStyle(OhmStatusTone.danger.color) }
                ForEach(matches) { item in
                    DisclosureGroup(
                        isExpanded: Binding(
                            get: { openID == item.id }, set: { openID = $0 ? item.id : nil })
                    ) {
                        if openID == item.id {
                            OrbitVaultItemDetail(
                                item: item, actions: actions, policy: policy(item.id), defaultPolicy: defaultPolicy)
                            if !item.isPasskey { Button("Edit") { edit(item) } }
                            Button("Delete", role: .destructive) { deleting = [item] }
                        }
                    } label: {
                        OrbitVaultItemRow(item: item)
                    }
                }
            }
            .sheet(item: $draft) { OrbitVaultItemEditor(draft: $0, actions: actions) }
            .orbitVaultDeletion(of: $deleting, actions: actions, failure: $failure)
        }

        private func edit(_ item: VaultListItem) {
            Task {
                do {
                    failure = nil
                    draft = OrbitVaultDraft(secret: try await actions.reveal(item.id), isNew: false)
                } catch {
                    failure = OrbitVaultFailure.message(for: error)
                }
            }
        }
    }
#endif

// MARK: - Rows

private struct OrbitVaultItemRow: View {
    let item: VaultListItem

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: item.title).lineLimit(1)
                if !item.username.isEmpty {
                    Text(verbatim: item.username)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        } icon: {
            Image(systemName: item.symbol).foregroundStyle(Color.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Everything about a login or passkey. Its secrets stay dots until the device owner asks, and go back to
/// dots after a minute.
private struct OrbitVaultItemDetail: View {
    // MARK: - Static Variables

    private static let shownFor: Duration = .seconds(60)

    // MARK: - Variables

    let item: VaultListItem
    let actions: OrbitVaultItemActions
    @Binding var policy: VaultAgentPolicy?
    let defaultPolicy: VaultAgentPolicy

    /// What the login holds, while it shows.
    @State private var shown: VaultSecret?
    @State private var failure: String?

    // MARK: - Initializers

    init(
        item: VaultListItem, actions: OrbitVaultItemActions, policy: Binding<VaultAgentPolicy?>,
        defaultPolicy: VaultAgentPolicy
    ) {
        self.item = item
        self.actions = actions
        _policy = policy
        self.defaultPolicy = defaultPolicy
    }

    var body: some View {
        #if os(macOS)
            Text(verbatim: item.title).font(.headline).lineLimit(2)
        #endif
        if !item.username.isEmpty {
            row("User name") {
                value { Text(verbatim: item.username).lineLimit(1).truncationMode(.middle).textSelection(.enabled) }
                OrbitVaultCopyButton("Copy User Name") { item.username }
            }
        }
        if !item.isPasskey {
            row("Password") {
                value {
                    Text(verbatim: shown?.password ?? String(repeating: "•", count: 10))
                        .font(.body.monospaced())
                        .lineLimit(shown == nil ? 1 : 3)
                        .textSelection(.enabled)
                        .privacySensitive()
                }
                OrbitVaultCopyButton("Copy Password", isSecret: true) { await secret()?.password }
                Button(
                    shown == nil ? "Show Password" : "Hide Password",
                    systemImage: shown == nil ? "eye" : "eye.slash", action: toggle
                )
                .orbitVaultInlineButton()
            }
            .task(id: shown?.id) {
                guard shown != nil else { return }
                try? await Task.sleep(for: Self.shownFor)
                if !Task.isCancelled { shown = nil }
            }
        }
        if item.hasCode {
            row("Verification code") {
                value {
                    if let code = shown?.code { OrbitVaultCode(code: code) } else { Text(verbatim: "••• •••") }
                }
                OrbitVaultCopyButton("Copy Code", isSecret: true) { await secret()?.code?.generateCode() }
            }
        }
        row("Websites") {
            VStack(alignment: .leading) {
                ForEach(item.sites, id: \.self) { site in
                    #if os(macOS)
                        Button {
                            if let url = URL(string: site) { OrbitSettingsPlatform.openInOhm(url) }
                        } label: {
                            Text(verbatim: site).lineLimit(1).truncationMode(.middle)
                        }
                        .buttonStyle(.link)
                    #else
                        Text(verbatim: site).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    #endif
                }
            }
        }
        if item.hasNotes {
            row("Notes") {
                if let shown {
                    Text(verbatim: shown.notes).textSelection(.enabled).privacySensitive()
                } else {
                    Button("Show", action: toggle)
                }
            }
        }
        row(item.isPasskey ? "Created" : "Password changed") {
            Text(item.changedAt, format: .dateTime.year().month().day())
        }
        #if os(macOS)
            OrbitSettingsPopUp("Agent access", selection: $policy, width: 200) { policyChoices }
            OrbitSettingsCaption(failure: failure)
        #else
            Picker("Agent access", selection: $policy) { policyChoices }
            if let failure { Text(verbatim: failure).foregroundStyle(OhmStatusTone.danger.color) }
        #endif
    }

    // MARK: - Actions - Secrets

    private func toggle() {
        if shown != nil {
            shown = nil
        } else {
            Task { shown = await secret() }
        }
    }

    /// What the login holds, asking the device owner when it doesn't show.
    private func secret() async -> VaultSecret? {
        if let shown { return shown }
        failure = nil
        do {
            return try await actions.reveal(item.id)
        } catch {
            failure = OrbitVaultFailure.message(for: error)
            return nil
        }
    }

    // MARK: - Actions - Rows

    @ViewBuilder
    private var policyChoices: some View {
        Text("Default (\(defaultPolicy.title))").tag(VaultAgentPolicy?.none)
        Divider()
        ForEach(VaultAgentPolicy.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
    }

    private func value(@ViewBuilder content: () -> some View) -> some View {
        content().frame(maxWidth: 240, alignment: .leading)
    }

    private func row(_ title: LocalizedStringResource, @ViewBuilder content: () -> some View) -> some View {
        #if os(macOS)
            OrbitSettingsRow(title) { HStack(spacing: 6, content: content) }
        #else
            LabeledContent {
                HStack(content: content)
            } label: {
                Text(title)
            }
        #endif
    }
}

/// A verification code that changes with the clock, and how long it still works.
private struct OrbitVaultCode: View {
    let code: VaultTOTPConfiguration

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let digits = code.generateCode(at: context.date)
            let period = Double(code.period)
            let left = period - context.date.timeIntervalSince1970.truncatingRemainder(dividingBy: period)
            HStack(spacing: 6) {
                Text(verbatim: "\(digits.prefix(digits.count / 2)) \(digits.suffix(digits.count - digits.count / 2))")
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                    .privacySensitive()
                Text(verbatim: "\(Int(left.rounded(.up)))")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(left <= 5 ? AnyShapeStyle(OhmStatusTone.danger.color) : AnyShapeStyle(.secondary))
                    .accessibilityLabel("\(Int(left.rounded(.up))) seconds left")
            }
        }
    }
}

/// Copies one value, and shows for a moment that it did.
private struct OrbitVaultCopyButton: View {
    // MARK: - Variables

    let title: LocalizedStringKey
    let isSecret: Bool
    let value: () async -> String?
    @State private var copied = false

    // MARK: - Initializers

    init(_ title: LocalizedStringKey, isSecret: Bool = false, value: @escaping () async -> String?) {
        self.title = title
        self.isSecret = isSecret
        self.value = value
    }

    var body: some View {
        Button(title, systemImage: copied ? "checkmark" : "doc.on.doc") {
            Task {
                guard let value = await value() else { return }
                if isSecret {
                    OrbitSettingsPlatform.copySecret(value)
                } else {
                    OrbitSettingsPlatform.copyToPasteboard(value)
                }
                copied = true
                try? await Task.sleep(for: .seconds(1.2))
                copied = false
            }
        }
        .contentTransition(.symbolEffect(.replace))
        .orbitVaultInlineButton()
    }
}

// MARK: - Editing

/// Adds a login, or changes one.
private struct OrbitVaultItemEditor: View {
    // MARK: - Variables

    let draft: OrbitVaultDraft
    let actions: OrbitVaultItemActions

    @Environment(\.dismiss) private var dismiss
    @State private var secret: VaultSecret
    /// The websites as text, after the one a saved login keeps.
    @State private var websites: String
    @State private var setupKey: String
    @State private var isSaving = false
    @State private var failure: String?

    // MARK: - Initializers

    init(draft: OrbitVaultDraft, actions: OrbitVaultItemActions) {
        self.draft = draft
        self.actions = actions
        _secret = State(initialValue: draft.secret)
        _websites = State(initialValue: draft.secret.sites.dropFirst().map(\.description).joined(separator: ", "))
        _setupKey = State(initialValue: draft.secret.codeLink ?? "")
    }

    private var canSave: Bool {
        !isSaving && !(secret.password.isEmpty && setupKey.isEmpty)
            && !(draft.isNew && websites.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    var body: some View {
        #if os(macOS)
            VStack(alignment: .trailing, spacing: 16) {
                Form { fields }
                    .formStyle(.columns)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Save", action: save).keyboardShortcut(.defaultAction).disabled(!canSave)
                }
            }
            .padding(OrbitSettingsMetrics.margin)
            .frame(width: 480)
        #else
            NavigationStack {
                Form { fields }
                    .navigationTitle(draft.isNew ? "New Password" : "Edit Password")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save", action: save).disabled(!canSave)
                        }
                    }
            }
        #endif
    }

    // MARK: - Actions - Layout

    @ViewBuilder
    private var fields: some View {
        if let origin = draft.secret.sites.first {
            LabeledContent("Saved for:") { Text(verbatim: origin.description).lineLimit(1).truncationMode(.middle) }
            field("Other websites:", text: $websites, prompt: "example.com, example.org")
        } else {
            field("Website:", text: $websites, prompt: "example.com")
        }
        field("Title:", text: $secret.title, prompt: "Optional")
        field("User name:", text: $secret.username)
        LabeledContent("Password:") {
            HStack {
                TextField("Password", text: $secret.password)
                    .labelsHidden()
                    .font(.body.monospaced())
                    .privacySensitive()
                    .orbitVaultPlainEntry()
                Button("Generate") { secret.password = actions.makePassword() ?? secret.password }
            }
        }
        field("Setup key:", text: $setupKey, prompt: "For verification codes")
        TextField("Notes:", text: $secret.notes, axis: .vertical).lineLimit(3...6)
        if let failure {
            Text(verbatim: failure).font(.subheadline).foregroundStyle(OhmStatusTone.danger.color)
        }
    }

    private func field(
        _ title: LocalizedStringKey, text: Binding<String>, prompt: LocalizedStringKey = ""
    ) -> some View {
        TextField(title, text: text, prompt: Text(prompt)).orbitVaultPlainEntry()
    }

    // MARK: - Actions - Saving

    private func save() {
        var secret = secret
        do {
            let added = try websites.split(separator: ",").map { try VaultSecrets.site(String($0)) }
            secret.sites = Array(draft.secret.sites.prefix(1)) + added
            secret.codeLink = try VaultSecrets.codeLink(setupKey)
        } catch {
            failure = OrbitVaultFailure.message(for: error)
            return
        }
        isSaving = true
        failure = nil
        Task { [secret] in
            do {
                try await actions.save(secret, draft.isNew)
                dismiss()
            } catch {
                failure = OrbitVaultFailure.message(for: error)
                isSaving = false
            }
        }
    }
}

/// What went wrong, in words for the person. Nothing a login holds appears in it.
private enum OrbitVaultFailure {
    /// Nil when the person backed out themselves.
    static func message(for error: any Error) -> String? {
        switch error {
        case is CancellationError, OhmVaultError.userDeclined: nil
        case let error as NSError where error.domain == LAErrorDomain: nil
        case let error as VaultSecrets.Failure: error.errorDescription
        case OhmVaultError.lockedSpaceBlocked:
            String(localized: "This Space is locked. Unlock it, then try again.")
        case CredentialVaultError.missingCredential:
            String(localized: "This password is no longer saved.")
        case CredentialVaultError.insecureOrigin:
            String(localized: "Ohm saves passwords only for websites that use HTTPS.")
        case CredentialVaultError.credentialManagerDisabled:
            String(localized: "Passwords are turned off in this Space.")
        default: String(localized: "Ohm couldn’t reach the Keychain. Nothing was changed.")
        }
    }
}

extension View {
    fileprivate func orbitVaultInlineButton() -> some View {
        labelStyle(.iconOnly).buttonStyle(.borderless)
    }

    /// Leaves what is typed exactly as typed.
    fileprivate func orbitVaultPlainEntry() -> some View {
        #if os(macOS)
            autocorrectionDisabled()
        #else
            autocorrectionDisabled().textInputAutocapitalization(.never)
        #endif
    }

    /// Asks before `items` are deleted for good.
    fileprivate func orbitVaultDeletion(
        of items: Binding<[VaultListItem]>, actions: OrbitVaultItemActions, failure: Binding<String?>
    ) -> some View {
        let count = items.wrappedValue.count
        return confirmationDialog(
            count == 1 ? "Delete “\(items.wrappedValue[0].title)”?" : "Delete \(count) passwords?",
            isPresented: Binding(get: { !items.wrappedValue.isEmpty }, set: { if !$0 { items.wrappedValue = [] } })
        ) {
            Button("Delete", role: .destructive) {
                let doomed = items.wrappedValue
                Task {
                    do {
                        try await actions.delete(doomed)
                    } catch {
                        failure.wrappedValue = OrbitVaultFailure.message(for: error)
                    }
                }
            }
        } message: {
            Text("You can’t undo this. Passwords kept in Apple Passwords stay there.")
        }
    }
}
