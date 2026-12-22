#if OHM_CHROMIUM_HOST
    import SwiftUI

    /// What a page shows while Chromium comes to this Mac for the first time.
    struct ChromiumEngineWaitingView: View {
        // MARK: - Variables

        let store: ChromiumEngineStore
        let retry: () -> Void
        /// Opens the page with WebKit instead.
        let leave: () -> Void

        // MARK: - Body

        var body: some View {
            Group {
                switch store.state {
                case .fetching(let part):
                    waiting("Getting Chromium", progress: part)
                case .unpacking:
                    waiting("Installing Chromium", progress: nil)
                case .failed(let reason):
                    OrbitPageFailureCardView(
                        title: String(localized: "Couldn't Get Chromium"), symbol: "arrow.down.circle",
                        message: reason, onRetry: retry
                    )
                    .safeAreaInset(edge: .bottom) {
                        Button("Open with WebKit", action: leave)
                            .padding(.bottom, 40)
                    }
                case .missing:
                    Button("Get Chromium", action: retry)
                case .ready:
                    Color.clear
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
        }

        private func waiting(_ title: LocalizedStringKey, progress: Double?) -> some View {
            VStack(spacing: 10) {
                Text(title)
                    .font(.headline)
                ProgressView(value: progress)
                    .frame(width: 220)
                if let size = store.package?.size {
                    Text("\(size.formatted(.byteCount(style: .file))), only this once")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Button("Open with WebKit", action: leave)
                    .padding(.top, 6)
            }
        }
    }
#endif
