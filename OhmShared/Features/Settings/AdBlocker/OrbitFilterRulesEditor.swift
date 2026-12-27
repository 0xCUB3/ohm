import SwiftUI
import UniformTypeIdentifiers

/// A plain editor for filter rules: the person's own, or a list they added as
/// text. It names each line Ohm can't use and why, and leads to it, and takes
/// rules from a file or puts them in one.
struct OrbitFilterRulesEditor: View {
    // MARK: - Variables

    let core: OhmKernel
    let title: String
    let save: (String) throws(Rejection) -> Void

    @State private var text: String
    @State private var problems: [FilterProblem] = []
    @State private var shownLine: Int?
    @State private var failure: String?
    @State private var choosesFile = false
    @State private var export: OrbitFilterFile?
    private let saved: String

    @Environment(\.dismiss) private var dismiss

    // MARK: - Initializers

    init(core: OhmKernel, title: String, text: String, save: @escaping (String) throws(Rejection) -> Void) {
        self.core = core
        self.title = title
        self.save = save
        saved = text
        _text = State(initialValue: text)
    }

    // MARK: - Body

    var body: some View {
        content
            .task(id: text) {
                // Checks once the person pauses.
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                let (core, text) = (core, text)
                let found = await Task.detached { (try? core.query(CheckFilters(text: text))) ?? [] }.value
                if !Task.isCancelled { problems = found }
            }
            .fileImporter(isPresented: $choosesFile, allowedContentTypes: [.plainText, .data]) { result in
                do { try append(contentsOf: result.get()) } catch { failure = error.localizedDescription }
            }
            .orbitFilterFileExporter($export)
            .interactiveDismissDisabled(text != saved)
    }

    #if os(macOS)
        private var content: some View {
            VStack(alignment: .leading, spacing: 12) {
                Text(verbatim: title).font(.headline)
                editor.orbitSettingsBorder()
                if !problems.isEmpty { problemList.frame(height: min(CGFloat(problems.count), 4) * 20) }
                OrbitSettingsCaption(failure: failure)
                HStack {
                    Button("Import…") { choosesFile = true }
                    Button("Export…", action: exportFile).disabled(text.isEmpty)
                    Spacer()
                    Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Save", action: commit).keyboardShortcut("s").disabled(text == saved)
                }
            }
            .padding(OrbitSettingsMetrics.margin)
            .frame(width: 720, height: 520)
        }
    #else
        private var content: some View {
            NavigationStack {
                editor
                    .safeAreaInset(edge: .bottom) {
                        if !problems.isEmpty || failure != nil {
                            VStack(alignment: .leading, spacing: 8) {
                                if let failure { Text(verbatim: failure).foregroundStyle(OhmStatusTone.danger.color) }
                                if !problems.isEmpty { problemList.frame(maxHeight: 110) }
                            }
                            .font(.footnote)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.bar)
                        }
                    }
                    .navigationTitle(title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel", systemImage: "xmark", role: .cancel) { dismiss() }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save", systemImage: "checkmark", action: commit).disabled(text == saved)
                        }
                        ToolbarItem(placement: .secondaryAction) {
                            Button("Import…", systemImage: "square.and.arrow.down") { choosesFile = true }
                        }
                        ToolbarItem(placement: .secondaryAction) {
                            Button("Export…", systemImage: "square.and.arrow.up", action: exportFile)
                                .disabled(text.isEmpty)
                        }
                    }
            }
        }
    #endif

    private var editor: some View {
        OrbitFilterTextView(text: $text, problems: problems, shownLine: $shownLine)
    }

    private var problemList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(problems, id: \.line) { problem in
                    Button {
                        shownLine = problem.line
                    } label: {
                        Label(
                            "Line \(problem.line): \(String(localized: problem.kind.text))",
                            systemImage: "exclamationmark.circle.fill"
                        )
                        .foregroundStyle(OhmStatusTone.danger.color)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Actions

    private func commit() {
        do throws(Rejection) {
            try save(text)
            dismiss()
        } catch {
            failure = error.explanation
        }
    }

    private func append(contentsOf file: URL) throws {
        let isScoped = file.startAccessingSecurityScopedResource()
        defer { if isScoped { file.stopAccessingSecurityScopedResource() } }
        let added = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        text += (text.isEmpty || text.hasSuffix("\n") ? "" : "\n") + added
        failure = nil
    }

    private func exportFile() {
        export = OrbitFilterFile(text: text, type: .plainText, name: title)
    }
}

/// A text file the ad blocker's screens export.
struct OrbitFilterFile: FileDocument {
    static let readableContentTypes: [UTType] = []
    static let writableContentTypes: [UTType] = [.plainText, .json]

    let text: String
    let type: UTType
    let name: String

    init(text: String, type: UTType, name: String) {
        self.text = text
        self.type = type
        self.name = name
    }

    init(configuration: ReadConfiguration) throws { throw CocoaError(.featureUnsupported) }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

extension View {
    /// Asks where to put `file`, while there is one.
    func orbitFilterFileExporter(_ file: Binding<OrbitFilterFile?>) -> some View {
        fileExporter(
            isPresented: Binding(get: { file.wrappedValue != nil }, set: { if !$0 { file.wrappedValue = nil } }),
            document: file.wrappedValue, contentType: file.wrappedValue?.type ?? .plainText,
            defaultFilename: file.wrappedValue?.name
        ) { _ in }
    }
}
