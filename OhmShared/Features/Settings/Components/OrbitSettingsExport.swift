import SwiftUI
import UniformTypeIdentifiers

/// A file on its way out of Settings, to wherever the person puts it.
struct OrbitSettingsExport: FileDocument {
    // MARK: - Static Variables

    static let readableContentTypes: [UTType] = []
    static let writableContentTypes: [UTType] = [.plainText, .json]

    // MARK: - Variables

    let data: Data
    let type: UTType
    let name: String

    // MARK: - Initializers

    init(_ data: Data, type: UTType, name: String) {
        (self.data, self.type, self.name) = (data, type, name)
    }

    init(configuration: ReadConfiguration) throws { throw CocoaError(.featureUnsupported) }

    // MARK: - Actions

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

extension View {
    /// Asks where to put `file`, while there is one, and says in `failure` why it couldn't be saved.
    func orbitSettingsExporter(_ file: Binding<OrbitSettingsExport?>, failure: Binding<String?>) -> some View {
        fileExporter(
            isPresented: Binding(get: { file.wrappedValue != nil }, set: { if !$0 { file.wrappedValue = nil } }),
            document: file.wrappedValue, contentType: file.wrappedValue?.type ?? .plainText,
            defaultFilename: file.wrappedValue?.name
        ) { if case .failure(let error) = $0 { failure.wrappedValue = error.localizedDescription } }
    }
}

extension URL {
    /// The text of a file the person picked, which a sandboxed Ohm may read only while it says so.
    func readPickedText() throws -> String {
        let isScoped = startAccessingSecurityScopedResource()
        defer { if isScoped { stopAccessingSecurityScopedResource() } }
        return String(decoding: try Data(contentsOf: self), as: UTF8.self)
    }
}
