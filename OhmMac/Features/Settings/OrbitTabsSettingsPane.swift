import SwiftUI

struct OrbitTabsSettingsPane: View {
    // MARK: - Variables

    let core: OhmKernel

    @Bindable private var preferences = BrowserAppPreferenceStore.shared
    @AppStorage(BrowserTabLayout.storageKey) private var layout = BrowserTabLayout.standard
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        OrbitSettingsForm {
            OrbitSettingsPictures(
                title: "Tab layout", choices: BrowserTabLayout.all, selection: BrowserTabLayout.selection(for: $layout)
            ) {
                $0.title
            } picture: {
                preview($0)
            }

            OrbitSettingsPopUp("New tabs open at", selection: $preferences.newTabPosition) {
                ForEach(NewTabPosition.all, id: \.self) { position in
                    Text(layout.title(for: position, layoutDirection: layoutDirection)).tag(position)
                }
            }
            .orbitSettingsGroup()

            OrbitSettingsRow("Navigation") {
                Toggle(isOn: focusesNewTabs) { Text("When a link opens a new tab, make it active") }
            }
            .orbitSettingsGroup()
            OrbitSettingsCaption(
                Text("Press ⇧⌘ as you click a link to do the opposite."), underCheckbox: true)

            OrbitSettingsRow("Links") {
                Toggle(
                    "Open links from other apps in a Mini Window",
                    isOn: $preferences.opensExternalLinksInMiniWindow)
            }
            .orbitSettingsGroup()

            OrbitSettingsRow("Windows") {
                Toggle("Closing the last tab closes the window", isOn: $preferences.closesWindowWithLastTab)
            }
            .orbitSettingsGroup()

            OrbitSettingsRow("Picture in Picture") {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(isOn: $preferences.automaticallyEntersPictureInPicture) {
                        Text(SettingsItem.automaticallyEntersPictureInPicture.title)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle(isOn: $preferences.floatsVideoOnAppSwitch) {
                            Text(SettingsItem.floatsVideoOnAppSwitch.title)
                        }
                        Toggle(isOn: $preferences.floatsVideoOnDesktopSwitch) {
                            Text(SettingsItem.floatsVideoOnDesktopSwitch.title)
                        }
                        Toggle(isOn: $preferences.floatsMutedVideo) { Text(SettingsItem.floatsMutedVideo.title) }
                        Toggle(isOn: $preferences.redocksVideoOnFocus) { Text(SettingsItem.redocksVideoOnFocus.title) }
                    }
                    .padding(.leading, OrbitSettingsMetrics.checkboxIndent)
                    .disabled(!preferences.automaticallyEntersPictureInPicture)
                }
            }
            .orbitSettingsGroup()
        }
    }

    private var focusesNewTabs: Binding<Bool> {
        Binding(
            get: { core.state.linkPreferences?.focusesNewTabs == true },
            set: { _ = try? core.send(SetLinkBehavior(behavior: .focusesNewTabs, isOn: $0)) })
    }

    // MARK: - Actions - Drawing

    /// Draws a miniature window representing `option` in the macOS 26/27 chrome style.
    @ViewBuilder
    private func preview(_ option: BrowserTabLayout) -> some View {
        if option.showsSidebar {
            verticalPreview
        } else if option.inline {
            compactPreview
        } else {
            separatePreview
        }
    }

    private var chromeGround: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            Rectangle().fill(.ultraThinMaterial)
        }
    }

    private var separatePreview: some View {
        VStack(spacing: 0) {
            VStack(spacing: 3) {
                HStack(spacing: 0) {
                    OrbitSettingsPictureLights()
                    Spacer(minLength: 0)
                    miniPill(width: 24, height: 6) {
                        Capsule().fill(.secondary.opacity(0.32)).frame(width: 12, height: 2)
                    }
                    Spacer(minLength: 0)
                    miniCircle(size: 6)
                }
                HStack(spacing: 2) {
                    miniPill(height: 6)
                    miniPill(isAccent: true, height: 6)
                    miniPill(height: 6)
                }
            }
            .padding(.horizontal, 4)
            .padding(.top, 4)
            .padding(.bottom, 3)
            .background { chromeGround }

            Rectangle().fill(.separator.opacity(0.55)).frame(height: 0.5)

            miniPageLines(topPadding: 5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color(nsColor: .textBackgroundColor))
        }
        .frame(width: 70, height: 48)
    }

    private var compactPreview: some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                OrbitSettingsPictureLights()
                Spacer(minLength: 0)
                HStack(spacing: 2) {
                    miniPill(width: 10, height: 7)
                    miniPill(isAccent: true, width: 21, height: 7) {
                        Capsule().fill(Color.white.opacity(0.55)).frame(width: 11, height: 2)
                    }
                    miniPill(width: 10, height: 7)
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
            .background { chromeGround }

            Rectangle().fill(.separator.opacity(0.55)).frame(height: 0.5)

            miniPageLines(topPadding: 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color(nsColor: .textBackgroundColor))
        }
        .frame(width: 70, height: 48)
    }

    private var verticalPreview: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 2) {
                    OrbitSettingsPictureLights()
                    Spacer(minLength: 0)
                    miniCircle(size: 5.5)
                }
                .padding(.bottom, 3)

                miniPill(height: 6) {
                    Capsule().fill(.secondary.opacity(0.32)).frame(width: 10, height: 2)
                }
                .padding(.bottom, 4)

                VStack(spacing: 2.5) {
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(Color.accentColor)
                        .frame(height: 5.5)
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(.secondary.opacity(0.24))
                        .frame(height: 4.5)
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(.secondary.opacity(0.20))
                        .frame(height: 4.5)
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 3.5)
            .padding(.trailing, 3)
            .padding(.vertical, 4)
            .frame(width: 26, height: 48, alignment: .topLeading)

            let cardShape = RoundedRectangle(cornerRadius: 4.5, style: .continuous)
            miniPageLines(topPadding: 5, leadingPadding: 4.5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background {
                    cardShape
                        .fill(Color(nsColor: .textBackgroundColor))
                        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.36 : 0.09), radius: 1.5, y: 0.5)
                }
                .clipShape(cardShape)
                .padding([.vertical, .trailing], 3)
        }
        .frame(width: 70, height: 48)
        .background { chromeGround }
    }

    private func miniPill<Content: View>(
        isAccent: Bool = false, width: CGFloat? = nil, height: CGFloat = 6,
        @ViewBuilder content: () -> Content = { EmptyView() }
    ) -> some View {
        Capsule()
            .fill(isAccent ? Color.accentColor : Color(nsColor: .controlBackgroundColor))
            .overlay {
                if !isAccent {
                    Capsule().strokeBorder(.separator.opacity(0.6), lineWidth: 0.5)
                }
            }
            .overlay { content() }
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil)
    }

    private func miniCircle(size: CGFloat) -> some View {
        Circle()
            .fill(Color(nsColor: .controlBackgroundColor))
            .overlay { Circle().strokeBorder(.separator.opacity(0.6), lineWidth: 0.5) }
            .frame(width: size, height: size)
    }

    private func miniPageLines(topPadding: CGFloat, leadingPadding: CGFloat = 6) -> some View {
        VStack(alignment: .leading, spacing: 3.5) {
            Capsule().fill(.secondary.opacity(0.28)).frame(width: 22, height: 3)
            Capsule().fill(.secondary.opacity(0.16)).frame(width: 32, height: 2.5)
            Capsule().fill(.secondary.opacity(0.12)).frame(width: 26, height: 2.5)
        }
        .padding(.top, topPadding)
        .padding(.leading, leadingPadding)
    }
}
