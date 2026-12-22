#if OHM_CHROMIUM_HOST
    import SwiftUI

    /// What a page shows while Chromium comes to this Mac for the first time.
    struct ChromiumEngineWaitingView: View {
        // MARK: - Variables

        let store: ChromiumEngineStore
        let retry: () -> Void

        // MARK: - Body

        var body: some View {
            Group {
                switch store.state {
                case .fetching(let part):
                    waiting(progress: part)
                case .unpacking:
                    waiting(progress: nil)
                case .failed(let reason):
                    ContentUnavailableView {
                        Text("Couldn't Get Chromium")
                    } description: {
                        Text(reason)
                    } actions: {
                        Button("Try Again", action: retry)
                    }
                case .missing, .ready:
                    Color.clear
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }

        private func waiting(progress: Double?) -> some View {
            VStack(spacing: 10) {
                Text("Getting Chromium")
                    .font(.headline)
                ProgressView(value: progress)
                    .frame(width: 220)
                if let size = store.package?.size {
                    Text("\(size.formatted(.byteCount(style: .file))), only this once")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
#endif
