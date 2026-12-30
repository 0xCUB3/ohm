import SwiftUI

/// Shared page-load and process-failure card rendered across macOS and iOS.
struct OrbitPageFailureCardView: View {
    // MARK: - Variables

    let title: String
    let symbol: String
    let message: String?
    private var suggestion: LocalizedStringResource?
    private var code: String?
    private var onCopyLink: (() -> Void)?
    private var onReportProblem: (() -> Void)?
    private var onSwitchEngine: (() -> Void)?
    private var onFixSite: (() -> Void)?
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
        onVisit: (() -> Void)? = nil,
        onCopyLink: (() -> Void)? = nil,
        onReportProblem: (() -> Void)? = nil,
        onSwitchEngine: (() -> Void)? = nil,
        onFixSite: (() -> Void)? = nil
    ) {
        self.title = title
        self.symbol = symbol
        self.message = message
        self.onRetry = onRetry
        self.onGoBack = onGoBack
        self.onVisit = onVisit
        self.onCopyLink = onCopyLink
        self.onReportProblem = onReportProblem
        self.onSwitchEngine = onSwitchEngine
        self.onFixSite = onFixSite
    }

    init(
        failure: PageFailure,
        onRetry: @escaping () -> Void,
        onGoBack: (() -> Void)? = nil,
        onVisit: (() -> Void)? = nil,
        onCopyLink: (() -> Void)? = nil,
        onReportProblem: (() -> Void)? = nil,
        onSwitchEngine: (() -> Void)? = nil,
        onFixSite: (() -> Void)? = nil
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
            onVisit: onVisit, onCopyLink: onCopyLink, onReportProblem: onReportProblem,
            onSwitchEngine: onSwitchEngine, onFixSite: onFixSite
        )
        suggestion = failure.error.primarySuggestion
        code = failure.error.code
    }

    private var hasMoreActions: Bool {
        (onSwitchEngine != nil && onGoBack != nil) || onFixSite != nil || onCopyLink != nil || onReportProblem != nil
            || onVisit != nil
    }

    // MARK: - Body

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            if let message, !message.isEmpty {
                Text(verbatim: message)
            }
            if let suggestion { Text(suggestion) }
            if let code { Text(verbatim: code).font(.caption.monospaced()).foregroundStyle(.secondary) }
        } actions: {
            primaryButton("Try Again", action: onRetry).keyboardShortcut(.defaultAction)
            if let onSwitchEngine {
                button("Compatibility Engine", action: onSwitchEngine)
            } else if let onGoBack {
                button("Go Back", action: onGoBack)
            }
            if hasMoreActions {
                moreMenu
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(backgroundColor)
    }

    private var moreMenu: some View {
        Menu {
            Group {
                if onSwitchEngine != nil, let onGoBack {
                    Button("Go Back", systemImage: "chevron.backward", action: onGoBack)
                }
                if let onFixSite {
                    Button("Fix This Site", systemImage: "wrench.and.screwdriver", action: onFixSite)
                }
                if let onCopyLink {
                    Button("Copy Link", systemImage: "link", action: onCopyLink)
                }
                if let onReportProblem {
                    Button("Report a Problem", systemImage: "exclamationmark.bubble", action: onReportProblem)
                }
                if let onVisit {
                    Divider()
                    Button(
                        "Visit Website", systemImage: "exclamationmark.shield", role: .destructive, action: onVisit)
                }
            }
            .labelStyle(.titleAndIcon)
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuIndicator(.hidden)
        .buttonStyle(.bordered)
        #if !os(macOS)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
        #endif
        .help(String(localized: "More Actions"))
        .accessibilityLabel(String(localized: "More Actions"))
    }

    private func primaryButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.borderedProminent)
            #if !os(macOS)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
            #endif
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
