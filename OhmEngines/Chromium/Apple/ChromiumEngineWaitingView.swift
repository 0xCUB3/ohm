#if OHM_CHROMIUM_HOST
    import SwiftUI

    /// What a page shows while Chromium isn't on this Mac: whether to download
    /// it, how far that is, and the way to open the page without it.
    struct ChromiumEngineWaitingView: View {
        // MARK: - Variables

        let store: ChromiumEngineStore
        /// Opens the page with WebKit instead.
        let leave: () -> Void

        // MARK: - Body

        var body: some View {
            Group {
                switch store.state {
                case .missing:
                    question(
                        "This page opens in Chromium",
                        String(
                            localized:
                                "Chromium isn’t on this Mac yet. It’s a \(store.size.formatted(.byteCount(style: .file))) download, and takes \(store.sizeOnDisk.formatted(.byteCount(style: .file))) once it’s here."
                        ), action: "Download Chromium")
                case .failed(let reason):
                    question("Couldn’t Get Chromium", reason, action: "Try Again")
                case .fetching(let part):
                    waiting("Getting Chromium", progress: part)
                case .unpacking:
                    waiting("Installing Chromium", progress: nil)
                case .ready:
                    Color.clear
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
        }

        private func question(
            _ title: LocalizedStringKey, _ message: String, action: LocalizedStringKey
        ) -> some View {
            ContentUnavailableView {
                Label(title, systemImage: "arrow.down.circle")
            } description: {
                Text(verbatim: message)
            } actions: {
                HStack {
                    Button("Open with WebKit", action: leave)
                    Button(action, action: store.download)
                        .buttonStyle(.borderedProminent)
                }
            }
        }

        private func waiting(_ title: LocalizedStringKey, progress: Double?) -> some View {
            VStack(spacing: 10) {
                Text(title)
                    .font(.headline)
                ProgressView(value: progress)
                    .frame(width: 220)
                Button("Open with WebKit", action: leave)
                    .padding(.top, 6)
            }
        }
    }
#endif
