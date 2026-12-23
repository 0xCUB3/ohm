import SwiftUI
import UniformTypeIdentifiers

/// Adds filter lists by address, from pasted text or from files, as wBlock
/// does, and says which list to show once it has.
struct OrbitFilterListAdder: View {
    // MARK: - Types

    private enum Source: CaseIterable {
        case address, text, file

        var title: LocalizedStringResource {
            switch self {
            case .address: "URL"
            case .text: "Text"
            case .file: "File"
            }
        }
    }

    private struct AddressCheck: CustomFilterListCheckVisitor {
        func customFilterListReady(_ value: CustomFilterListReady) -> String? { nil }
        func customFilterListRejected(_ value: CustomFilterListRejected) -> String? { value.message }
    }

    // MARK: - Variables

    let core: OhmKernel
    let onAdd: (UUID) -> Void

    @State private var source = Source.address
    @State private var addresses = ""
    @State private var name = ""
    @State private var rules = ""
    @State private var choosesFiles = false
    @State private var failure: String?

    @Environment(\.dismiss) private var dismiss

    private var isReady: Bool {
        switch source {
        case .address: !Self.isBlank(addresses)
        case .text: !Self.isBlank(rules)
        case .file: true
        }
    }

    // MARK: - Body

    var body: some View {
        content
            .autocorrectionDisabled()
            .onChange(of: source) { failure = nil }
            .fileImporter(isPresented: $choosesFiles, allowedContentTypes: [.data], allowsMultipleSelection: true) {
                result in
                do {
                    try addFiles(result.get())
                } catch {
                    failure = error.localizedDescription
                }
            }
    }

    #if os(macOS)
        private var content: some View {
            VStack(alignment: .leading, spacing: 12) {
                Text("Add Filter List").font(.headline)
                sourcePicker
                fields
                OrbitSettingsCaption(failure: failure)
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    addButton.keyboardShortcut(.defaultAction)
                }
            }
            .padding(OrbitSettingsMetrics.margin)
            .frame(width: 460)
        }
    #else
        private var content: some View {
            NavigationStack {
                Form {
                    Section { sourcePicker }.listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                    Section {
                        fields
                    } footer: {
                        if let failure { Text(verbatim: failure).foregroundStyle(.red) }
                    }
                }
                .navigationTitle("Add Filter List")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", systemImage: "xmark", role: .cancel) { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) { addButton }
                }
            }
            .presentationDetents([.medium, .large])
        }
    #endif

    private var sourcePicker: some View {
        Picker("Add from", selection: $source) {
            ForEach(Source.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    @ViewBuilder
    private var fields: some View {
        switch source {
        case .address:
            TextField(
                String(localized: SettingsLabel.filterListAddress.text), text: $addresses,
                prompt: Text(verbatim: "https://example.com/list.txt"), axis: .vertical
            )
            .lineLimit(1...5)
            .labelsHidden()
            #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
            #endif
        case .text:
            TextField("Name", text: $name, prompt: Text("Name")).labelsHidden()
            TextEditor(text: $rules)
                .font(.callout.monospaced())
                .frame(height: 140)
                .overlay(alignment: .topLeading) {
                    if rules.isEmpty {
                        Text("Paste rules").foregroundStyle(.tertiary).padding(.leading, 5).padding(.top, 8)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                #if os(macOS)
                    .orbitSettingsBorder()
                #else
                    .padding(.leading, -5)
                #endif
                .accessibilityLabel("Filter rules")
        case .file:
            Text("Choose one or more files with filter rules.").foregroundStyle(.secondary)
        }
    }

    private var addButton: some View {
        Button(source == .file ? "Choose…" : "Add", action: add).disabled(!isReady)
    }

    // MARK: - Actions

    private static func isBlank(_ text: String) -> Bool {
        text.allSatisfy(\.isWhitespace)
    }

    private func add() {
        switch source {
        case .address: addAddresses()
        case .text:
            if let id = add(rules, named: Self.isBlank(name) ? String(localized: "Pasted List") : name) { finish(id) }
        case .file: choosesFiles = true
        }
    }

    private func finish(_ id: UUID) {
        onAdd(id)
        dismiss()
    }

    /// Adds each of the addresses, one a line. The ones that can't be added stay
    /// in the field, with why.
    private func addAddresses() {
        failure = nil
        var added: UUID?
        addresses = addresses.split(whereSeparator: \.isWhitespace).map(String.init)
            .filter { address in
                guard let id = add(address) else { return true }
                added = id
                return false
            }
            .joined(separator: "\n")
        if addresses.isEmpty, let added { finish(added) }
    }

    /// Adds the list at `address`, and answers which list that is: one of the
    /// catalog's, when it has it.
    private func add(_ address: String) -> UUID? {
        do throws(Rejection) {
            failure = try core.query(CheckCustomFilterList(url: address)).visit(with: AddressCheck())
            guard failure == nil else { return nil }
            let id = UUID()
            _ = try core.send(AddCustomFilterList(id: id, url: address))
            let lists = core.state.filterLists
            return lists.customLists.first { $0.list.id == id || $0.list.url == address }?.list.id
                ?? lists.lists.first { $0.list.source == address || $0.list.mirror == address }?.id ?? id
        } catch {
            failure = error.explanation
            return nil
        }
    }

    private func addFiles(_ files: [URL]) throws {
        failure = nil
        var added: UUID?
        for file in files {
            let isScoped = file.startAccessingSecurityScopedResource()
            defer { if isScoped { file.stopAccessingSecurityScopedResource() } }
            let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
            guard let id = add(text, named: file.deletingPathExtension().lastPathComponent) else {
                failure = failure.map { "\(file.lastPathComponent): \($0)" }
                return
            }
            added = id
        }
        if let added { finish(added) }
    }

    private func add(_ text: String, named name: String) -> UUID? {
        do throws(Rejection) {
            let id = UUID()
            _ = try core.send(AddFilterListText(id: id, name: name, text: text))
            return id
        } catch {
            failure =
                error.customFilterListLimitReached.map {
                    String(format: String(localized: SettingsLabel.customFilterListLimitReached.text), Int64($0.limit))
                } ?? error.explanation
            return nil
        }
    }
}
