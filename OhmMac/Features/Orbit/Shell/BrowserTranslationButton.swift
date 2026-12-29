import SwiftUI

/// Offers to translate a page in another language beside its address, as
/// Safari does, shows how far it is, and offers the original afterwards.
struct BrowserTranslationButton: View {
    // MARK: - Variables

    let page: BrowserPage

    private var translation: BrowserPageTranslation { page.translation }

    private var isShown: Bool {
        guard !page.readerModeState.isActive else { return false }
        return translation.phase == .offered || translation.isWorking || translation.phase == .translated
    }

    // MARK: - Body

    var body: some View {
        if isShown {
            Menu {
                Section {
                    BrowserTranslationMenuItem(translation: translation)
                } header: {
                    if translation.phase == .offered {
                        Text("Page in \(translation.sourceName)")
                    } else {
                        Text("\(translation.sourceName) to \(translation.targetName)")
                    }
                }
                .labelStyle(.titleAndIcon)
            } label: {
                // One frame for the icon and the spinner, so the address never moves as one takes the other's place.
                label.frame(width: 16, height: 16)
            }
            .menuStyle(.button)
            .buttonStyle(BrowserFieldButtonStyle())
            .menuIndicator(.hidden)
            .fixedSize()
            .help(Text(translation.actionTitle))
            .accessibilityLabel(Text("Translation"))
            .accessibilityValue(status)
        }
    }

    // MARK: - Actions - Subviews

    @ViewBuilder
    private var label: some View {
        if translation.isWorking {
            if let progress = translation.progress {
                ProgressView(value: progress).progressViewStyle(.circular).controlSize(.small)
            } else {
                ProgressView().controlSize(.small)
            }
        } else {
            Image(systemName: "translate")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(translation.phase == .translated ? AnyShapeStyle(.tint) : AnyShapeStyle(.foreground))
        }
    }

    private var status: Text {
        switch translation.phase {
        case .none, .unavailable: Text(verbatim: "")
        case .offered: Text("Page in \(translation.sourceName)")
        case .translating: Text("Translating…")
        case .translated: Text("Translated to \(translation.targetName)")
        }
    }
}
