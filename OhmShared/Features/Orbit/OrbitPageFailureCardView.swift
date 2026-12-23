import SwiftUI

/// Shared page-load and process-failure card rendered across macOS and iOS.
struct OrbitPageFailureCardView: View {
    // MARK: - Variables

    let title: String
    let symbol: String
    let message: String?
    let onRetry: () -> Void
    var onGoBack: (() -> Void)? = nil
    /// Goes on to a site whose certificate couldn't be verified.
    var onVisit: (() -> Void)? = nil

    private var backgroundColor: Color {
        #if os(macOS)
            Color(nsColor: .windowBackgroundColor)
        #else
            Color(uiColor: .systemBackground)
        #endif
    }

    // MARK: - Initializers

    init(
        title: String,
        symbol: String,
        message: String? = nil,
        onRetry: @escaping () -> Void,
        onGoBack: (() -> Void)? = nil,
        onVisit: (() -> Void)? = nil
    ) {
        self.title = title
        self.symbol = symbol
        self.message = message
        self.onRetry = onRetry
        self.onGoBack = onGoBack
        self.onVisit = onVisit
    }

    init(
        failure: PageFailure,
        onRetry: @escaping () -> Void,
        onGoBack: (() -> Void)? = nil,
        onVisit: (() -> Void)? = nil
    ) {
        let host =
            failure.url
            .flatMap(URL.init(string:))
            .flatMap { url in
                guard let host = url.host(), !host.isEmpty else { return nil }
                return host
            }
            ?? String(localized: WindowChromeLabel.failingSite.text)
        let template = String(localized: failure.error.message)
        let message = template.contains("%@") ? String(format: template, host) : template
        self.init(
            title: String(localized: failure.error.title),
            symbol: failure.error.symbol,
            message: message,
            onRetry: onRetry,
            onGoBack: onGoBack,
            onVisit: onVisit
        )
    }

    // MARK: - Body

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            if let message, !message.isEmpty {
                Text(verbatim: message)
            }
        } actions: {
            button("Try Again", action: onRetry)
            if let onGoBack { button("Go Back", action: onGoBack) }
            if let onVisit { button("Visit Website", action: onVisit) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(backgroundColor)
    }

    private func button(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.bordered)
            #if !os(macOS)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
            #endif
    }
}
