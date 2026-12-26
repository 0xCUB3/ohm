import SwiftUI

/// Gets or removes an engine that comes apart from the app.
struct OrbitEngineDownloadRow: View {
    // MARK: - Variables

    let title: String
    let engine: any EngineInstallation

    private func amount(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file)) }

    // MARK: - Body

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                switch engine.state {
                case .missing, .failed:
                    Button("Download…", action: engine.download)
                case .fetching(let part):
                    ProgressView(value: part).frame(width: 120)
                    Button("Cancel", action: engine.cancel)
                case .unpacking:
                    ProgressView().controlSize(.small)
                    Text("Installing…").foregroundStyle(.secondary)
                case .ready:
                    Text(verbatim: engine.version)
                    Button("Remove", action: engine.remove)
                        .disabled(engine.isRunning)
                }
            }
        } label: {
            Text(verbatim: "\(title):")
        }
        switch engine.state {
        case .failed(let reason):
            OrbitSettingsCaption(failure: reason)
        case .ready where engine.isRunning:
            OrbitSettingsCaption(Text("To remove it, quit Ohm and open it again first."))
        case .ready:
            OrbitSettingsCaption(
                Text("Takes \(amount(engine.sizeOnDisk)) on this Mac, and nothing else until a page uses it."))
        case .missing, .fetching, .unpacking:
            OrbitSettingsCaption(
                Text("For sites that need a different engine. A \(amount(engine.size)) download."))
        }
    }
}
