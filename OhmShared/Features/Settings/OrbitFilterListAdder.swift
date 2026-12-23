import SwiftUI
import UniformTypeIdentifiers

/// Adds a filter list by its address, from pasted text or from files, as wBlock does.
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
    @Binding var error: String?

    @State private var source = Source.address
    @State private var address = ""
    @State private var name = ""
    @State private var rules = ""
    @State private var choosesFiles = false

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Add from", selection: $source) {
                ForEach(Source.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            switch source {
            case .address:
                HStack {
                    TextField(
                        String(localized: SettingsLabel.filterListAddress.text), text: $address,
                        prompt: Text(verbatim: "https://example.com/list.txt")
                    )
                    .labelsHidden()
                    #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                    #endif
                    .onSubmit(addAddress)
                    addButton(isReady: !Self.isBlank(address), action: addAddress)
                }
            case .text:
                HStack {
                    TextField("Name", text: $name).labelsHidden()
                    addButton(isReady: !Self.isBlank(rules)) {
                        if add(rules, named: Self.isBlank(name) ? String(localized: "Pasted List") : name) {
                            name = ""
                            rules = ""
                        }
                    }
                }
                TextEditor(text: $rules)
                    .font(.callout.monospaced())
                    .frame(height: 110)
                    .border(.separator)
                    .accessibilityLabel("Filter rules")
            case .file:
                Button("Choose Files…") { choosesFiles = true }.buttonStyle(.bordered)
            }
            if source != .address {
                Text("It doesn’t update by itself. Remove it and add it again to replace it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .autocorrectionDisabled()
        .onChange(of: source) { error = nil }
        .onChange(of: address) { error = nil }
        .fileImporter(isPresented: $choosesFiles, allowedContentTypes: [.data], allowsMultipleSelection: true) {
            result in
            do {
                for file in try result.get() where try !add(contentsOf: file) { break }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func addButton(isReady: Bool, action: @escaping () -> Void) -> some View {
        Button(String(localized: SettingsLabel.addFilterList.text), action: action).disabled(!isReady)
    }

    // MARK: - Actions

    private static func isBlank(_ text: String) -> Bool {
        text.allSatisfy(\.isWhitespace)
    }

    private func addAddress() {
        guard !Self.isBlank(address) else { return }
        do {
            error = try core.query(CheckCustomFilterList(url: address)).visit(with: AddressCheck())
            guard error == nil else { return }
            _ = try core.send(AddCustomFilterList(id: UUID(), url: address))
            address = ""
        } catch {
            self.error = error.explanation
        }
    }

    private func add(contentsOf file: URL) throws -> Bool {
        let isScoped = file.startAccessingSecurityScopedResource()
        defer { if isScoped { file.stopAccessingSecurityScopedResource() } }
        let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        guard add(text, named: file.deletingPathExtension().lastPathComponent) else {
            error = error.map { "\(file.lastPathComponent): \($0)" }
            return false
        }
        return true
    }

    private func add(_ text: String, named name: String) -> Bool {
        do {
            _ = try core.send(AddFilterListText(id: UUID(), name: name, text: text))
            error = nil
            return true
        } catch {
            self.error =
                error.customFilterListLimitReached.map {
                    String(format: String(localized: SettingsLabel.customFilterListLimitReached.text), Int64($0.limit))
                } ?? error.explanation
            return false
        }
    }
}
