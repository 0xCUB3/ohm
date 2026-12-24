import OhmCore
import SwiftUI

/// What the detail column shows: the selected item, or how many are.
struct OrbitPasswordsSelection: View {
    // MARK: - Variables

    let model: OrbitPasswordsModel

    var body: some View {
        let selected = model.selected
        Group {
            if let item = selected.first, selected.count == 1 {
                OrbitPasswordDetail(model: model, item: item).id(item.id)
            } else if selected.count > 1 {
                several(selected)
            } else {
                Text("No Item Selected").font(.title2).foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #if os(macOS)
            // The window's title names the list, as in Passwords.
            .navigationTitle(Text(model.category.title))
            .toolbar {
                if #available(macOS 26, *) {
                    ToolbarSpacer(.flexible)
                } else {
                    ToolbarItem { Spacer() }
                }
                // It stays for what can't be edited, or the list's buttons would move into its place.
                ToolbarItem {
                    let login = selected.count == 1 ? selected.first(where: \.hasPassword) : nil
                    Button("Edit") { if let login { Task { await model.edit(login) } } }.disabled(login == nil)
                }
            }
        #endif
    }

    // MARK: - Actions - Layout

    private func several(_ items: [VaultListItem]) -> some View {
        VStack(spacing: 14) {
            Text("\(items.count) Items Selected").font(.title2).foregroundStyle(.secondary)
            HStack {
                OrbitVaultExportButton(
                    title: "Export Selected…", ids: Set(items.map(\.id)), browser: model.browser, vault: model.vault
                )
                .disabled(model.vault.imports.isPending)
                Button("Delete…") { model.deleting = items }
            }
        }
    }
}

/// Everything about a login, passkey or account from elsewhere on one card. Its password stays dots until the person asks, and
/// goes back to dots after a minute; only a code, notes and what it was before are read by themselves.
private struct OrbitPasswordDetail: View {
    // MARK: - Static Variables

    private static let shownFor: Duration = .seconds(60)
    private static let dateFormat = Date.FormatStyle(date: .abbreviated, time: .omitted)
    private static let maskedPassword = String(repeating: "•", count: 12)

    // MARK: - Variables

    let model: OrbitPasswordsModel
    let item: VaultListItem

    @State private var password: String?
    @State private var code: VaultTOTPConfiguration?
    @State private var notes: String?
    @State private var lastAgentUse: Date?
    @State private var earlier: [VaultSecret.Earlier] = []

    var body: some View {
        Form {
            Section {
                header
                if !item.username.isEmpty {
                    OrbitPasswordRowValue("User Name", copy: "Copy User Name", read: { item.username }) {
                        Text(verbatim: item.username).truncationMode(.middle)
                    }
                }
                if item.isPasskey {
                    LabeledContent("Passkey") { Text("Created \(item.createdAt, format: Self.dateFormat)") }
                } else if let provider = item.provider {
                    LabeledContent("Sign In With") { Text(verbatim: provider.title) }
                } else {
                    passwordRow
                }
                if item.hasCode {
                    OrbitPasswordRowValue(
                        "Verification Code", copy: "Copy Verification Code", isSecret: true,
                        read: { await secret()?.code?.generateCode() }
                    ) {
                        if let code { OrbitPasswordCode(code: code) } else { Text(verbatim: "••• •••") }
                    }
                }
                ForEach(item.sites, id: \.self) { website($0) }
                Picker("Agent Access", selection: policy) {
                    if let choice = model.vault.defaultPolicy {
                        Text("Default (\(choice.title))").tag(VaultAgentPolicy?.none)
                    } else {
                        Text("Default").tag(VaultAgentPolicy?.none)
                    }
                    Divider()
                    ForEach(VaultAgentPolicy.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                }
                if let lastAgentUse {
                    LabeledContent("Used by Ask") {
                        Text(lastAgentUse, format: .dateTime.month().day().hour().minute())
                    }
                }
            }
            if item.hasNotes {
                Section("Notes") {
                    Text(verbatim: notes ?? "").textSelection(.enabled).privacySensitive()
                }
            }
            if !earlier.isEmpty {
                Section("Earlier Passwords") {
                    ForEach(earlier) { was in
                        OrbitPasswordRowValue(
                            "From \(was.changedAt, format: Self.dateFormat)", copy: "Copy Password", isSecret: true,
                            read: { was.password }
                        ) { Text(verbatim: Self.maskedPassword) }
                    }
                }
            }
            if let failure = model.failure {
                Text(verbatim: failure).font(.subheadline).foregroundStyle(OhmStatusTone.danger.color)
            }
            if !item.hasPassword {
                Section {
                    Button(item.isPasskey ? "Delete Passkey…" : "Delete…", role: .destructive) {
                        model.deleting = [item]
                    }
                }
            }
        }
        .formStyle(.grouped)
        #if os(iOS)
            .contentMargins(.top, 8, for: .scrollContent)
            .navigationBarTitleDisplayMode(.inline)
        #endif
        #if os(iOS)
            .toolbar {
                if item.hasPassword {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Edit") { Task { await model.edit(item) } }
                    }
                }
            }
        #endif
        .task { lastAgentUse = await model.vault.lastAgentUse(of: item.id) }
        .task(id: item.changedAt) {
            guard item.hasPassword || item.hasNotes, let secret = await secret() else { return }
            code = secret.code
            notes = secret.notes
            earlier = secret.earlier
        }
        .task(id: password) {
            guard password != nil else { return }
            try? await Task.sleep(for: Self.shownFor)
            if !Task.isCancelled { password = nil }
        }
        // An edited login shows its new values only once asked.
        .onChange(of: model.loadKey) { password = nil }
    }

    // MARK: - Actions - Rows

    private var header: some View {
        HStack(spacing: 14) {
            OrbitSiteIcon(name: item.title, sites: item.sites, size: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.title).font(.title2.bold()).lineLimit(2).textSelection(.enabled)
                Text("Last modified \(item.changedAt, format: Self.dateFormat)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
    }

    private var passwordRow: some View {
        OrbitPasswordRowValue(
            "Password", copy: "Copy Password", isSecret: true, read: readPassword
        ) {
            Text(verbatim: password ?? Self.maskedPassword)
                .font(password == nil ? .body : .body.monospaced())
                .lineLimit(password == nil ? 1 : 3)
                .privacySensitive()
        } accessory: {
            Button(
                password == nil ? "Show Password" : "Hide Password",
                systemImage: password == nil ? "eye" : "eye.slash"
            ) {
                if password == nil {
                    Task { password = await readPassword() }
                } else {
                    password = nil
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help(password == nil ? "Show Password" : "Hide Password")
        }
    }

    private func website(_ site: CredentialOrigin) -> some View {
        LabeledContent("Website") {
            #if os(macOS)
                Button {
                    if let url = URL(string: site.description) { OrbitSettingsPlatform.openInOhm(url) }
                } label: {
                    Text(verbatim: site.shortName).lineLimit(1).truncationMode(.middle)
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help("Open Website")
            #else
                Text(verbatim: site.shortName).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            #endif
        }
    }

    // MARK: - Actions - Values

    private var policy: Binding<VaultAgentPolicy?> {
        Binding(get: { model.policy(of: item) }, set: { model.setPolicy($0, of: item) })
    }

    /// What the login holds, read again for each use rather than kept.
    private func secret() async -> VaultSecret? { await model.reveal(item) }

    private func readPassword() async -> String? { await secret()?.password }
}

/// A row of the card whose value copies when it is clicked, as in Passwords.
private struct OrbitPasswordRowValue<Value: View, Accessory: View>: View {
    // MARK: - Variables

    let title: LocalizedStringKey
    let copy: LocalizedStringKey
    let isSecret: Bool
    let read: () async -> String?
    @ViewBuilder let label: Value
    @ViewBuilder let accessory: Accessory

    @State private var hasCopied = false

    // MARK: - Initializers

    init(
        _ title: LocalizedStringKey, copy: LocalizedStringKey, isSecret: Bool = false,
        read: @escaping () async -> String?, @ViewBuilder label: () -> Value, @ViewBuilder accessory: () -> Accessory
    ) {
        self.title = title
        self.copy = copy
        self.isSecret = isSecret
        self.read = read
        self.label = label()
        self.accessory = accessory()
    }

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 8) {
                Button(action: copyValue) {
                    // The value keeps its place, so nothing moves as it says that it was copied.
                    label
                        .lineLimit(1)
                        .opacity(hasCopied ? 0 : 1)
                        .overlay(alignment: .trailing) { if hasCopied { Text("Copied").fixedSize() } }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(copy)
                .accessibilityHint(copy)
                accessory
            }
            .foregroundStyle(.secondary)
        }
    }

    // MARK: - Actions - Copying

    private func copyValue() {
        Task {
            guard let value = await read() else { return }
            if isSecret {
                OrbitSettingsPlatform.copySecret(value)
            } else {
                OrbitSettingsPlatform.copyToPasteboard(value)
            }
            withAnimation { hasCopied = true }
            try? await Task.sleep(for: .seconds(1.2))
            withAnimation { hasCopied = false }
        }
    }
}

extension OrbitPasswordRowValue where Accessory == EmptyView {
    init(
        _ title: LocalizedStringKey, copy: LocalizedStringKey, isSecret: Bool = false,
        read: @escaping () async -> String?, @ViewBuilder label: () -> Value
    ) {
        self.init(title, copy: copy, isSecret: isSecret, read: read, label: label, accessory: { EmptyView() })
    }
}

/// A verification code that changes with the clock, in a ring that empties as its time runs out.
private struct OrbitPasswordCode: View {
    // MARK: - Variables

    let code: VaultTOTPConfiguration

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let digits = code.generateCode(at: context.date)
            let period = Double(code.period)
            let left = period - context.date.timeIntervalSince1970.truncatingRemainder(dividingBy: period)
            HStack(spacing: 8) {
                Text(verbatim: "\(digits.prefix(digits.count / 2)) \(digits.suffix(digits.count - digits.count / 2))")
                    .monospacedDigit()
                    .privacySensitive()
                Circle()
                    .stroke(.quaternary, lineWidth: 2.5)
                    .overlay {
                        Circle()
                            .trim(from: 0, to: left / period)
                            .stroke(
                                left <= 5 ? AnyShapeStyle(OhmStatusTone.danger.color) : AnyShapeStyle(.tint),
                                style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                            )
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 14, height: 14)
                    .accessibilityLabel("\(Int(left.rounded(.up))) seconds left")
            }
        }
    }
}
