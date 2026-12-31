import SwiftUI

// MARK: - Types

private struct WhatsNewRelease: Decodable {
    struct Entry: Decodable, Identifiable {
        let id: String
        let message: String
    }

    let version: String
    let new: [Entry]
    let improved: [Entry]
    let fixed: [Entry]
}

struct OrbitWhatsNewView: View {
    // MARK: - Static Variables

    #if os(macOS)
        static let windowHeight: CGFloat = 540
    #endif

    private static let installedVersion = BrowserAboutBuildInformation.current.version
    private static let releases: [WhatsNewRelease] = {
        // The Chromium packager moves the UI framework's resources into the app.
        guard let url = Bundle.main.url(forResource: "WhatsNew", withExtension: "json"),
            let data = try? Data(contentsOf: url)
        else { return [] }
        return (try? JSONDecoder().decode([WhatsNewRelease].self, from: data)) ?? []
    }()

    // MARK: - Variables

    let onDone: () -> Void
    #if os(macOS)
        @Environment(\.colorScheme) private var colorScheme
    #endif

    // MARK: - Body

    var body: some View {
        #if os(macOS)
            let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
            VStack(spacing: 0) {
                HStack {
                    Text("What’s New").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Done", action: onDone).keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, OrbitSettingsMetrics.margin)
                .padding(.vertical, 14)
                Divider()
                changes.orbitScrollEdgeFade(top: 0, bottom: 18)
            }
            .frame(maxWidth: OrbitSettingsMetrics.sheetWidth, maxHeight: Self.windowHeight)
            .background(OrbitGround.raised(for: colorScheme))
            .clipShape(shape)
            .overlay { shape.strokeBorder(.separator, lineWidth: 0.5) }
            .padding(OrbitSettingsMetrics.margin)
            .accessibilityElement(children: .contain)
            .accessibilityAction(.escape, onDone)
        #else
            changes
                .navigationTitle("What’s New")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", action: onDone).keyboardShortcut(.cancelAction)
                    }
                }
        #endif
    }

    private var changes: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if Self.releases.isEmpty {
                    ContentUnavailableView(
                        "No Release Notes", systemImage: "doc.text",
                        description: Text("Version \(Self.installedVersion)"))
                } else if Self.releases.first?.version != Self.installedVersion {
                    Text("Version \(Self.installedVersion)").foregroundStyle(.secondary)
                }
                ForEach(Self.releases, id: \.version) { release in
                    if release.version != Self.releases.first?.version { Divider() }
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(verbatim: "Ohm \(release.version)").font(.title3.bold())
                            if release.version == Self.installedVersion {
                                Text("Installed").font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isHeader)
                        group("New", release.new)
                        group("Improved", release.improved)
                        group("Fixed", release.fixed)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
    }

    // MARK: - Actions - Drawing

    @ViewBuilder
    private func group(_ title: LocalizedStringResource, _ entries: [WhatsNewRelease.Entry]) -> some View {
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 9).padding(.vertical, 3)
                    .background(.fill.tertiary, in: .capsule)
                    .accessibilityAddTraits(.isHeader)
                ForEach(entries) { entry in
                    Text(verbatim: entry.message).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    #if !os(macOS)
        // MARK: - Actions - Search

        static func matchesSearch(_ query: String) -> Bool {
            let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
            return query.isEmpty
                || [String(localized: "What’s New"), "What's New", "release notes", "updates", "changelog"]
                    .contains { $0.localizedStandardContains(query) }
        }
    #endif
}

// MARK: - Presentation

private struct OrbitWhatsNewPresentation: ViewModifier {
    // MARK: - Variables

    @Binding var isPresented: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // MARK: - Body

    func body(content: Content) -> some View {
        #if os(macOS)
            content
                .disabled(isPresented)
                .accessibilityHidden(isPresented)
                .blur(radius: isPresented ? 10 : 0)
                .overlay {
                    ZStack {
                        if isPresented {
                            Button {
                                isPresented = false
                            } label: {
                                // The toolbar above isn't dimmed, so this begins softly under it.
                                Color.black.opacity(0.18).orbitScrollEdgeFade(top: 40, bottom: 0)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .focusable(false)
                            .accessibilityHidden(true)
                            .transition(.opacity)
                            OrbitWhatsNewView { isPresented = false }
                                .accessibilityAddTraits(.isModal)
                                .transition(OhmMotion.inPlaceTransition)
                        }
                    }
                }
                .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: isPresented)
        #else
            content.sheet(isPresented: $isPresented) {
                NavigationStack {
                    OrbitWhatsNewView { isPresented = false }
                }
                .presentationDetents([.medium, .large])
            }
        #endif
    }
}

extension View {
    func orbitWhatsNew(isPresented: Binding<Bool>) -> some View {
        modifier(OrbitWhatsNewPresentation(isPresented: isPresented))
    }
}
