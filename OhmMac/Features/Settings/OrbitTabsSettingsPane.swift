import SwiftUI

struct OrbitTabsSettingsPane: View {
    // MARK: - Variables

    let core: OhmKernel

    @Bindable private var preferences = BrowserAppPreferenceStore.shared
    @AppStorage(BrowserTabLayout.storageKey) private var layout = BrowserTabLayout.standard
    @AppStorage(OrbitGeneralSettingsPane.workingShelfKey) private var workingShelfEnabled = true

    var body: some View {
        OrbitSettingsForm(labelWidth: OrbitSettingsMetrics.labelWidth) {
            OrbitSettingsPictures(title: "Tab layout", choices: BrowserTabLayout.all, selection: $layout) {
                $0.title
            } picture: {
                preview($0)
            }

            OrbitSettingsRow("Navigation") {
                Toggle(isOn: focusesNewTabs) { Text("When a link opens a new tab, make it active") }
            }
            .orbitSettingsGroup()
            OrbitSettingsCaption(
                Text("Hold Shift as you open a link to do the opposite."), underCheckbox: true)

            OrbitSettingsRow("Windows") {
                Toggle("Closing the last tab closes the window", isOn: $preferences.closesWindowWithLastTab)
            }
            .orbitSettingsGroup()

            OrbitSettingsRow("Picture in Picture") {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(isOn: $preferences.automaticallyEntersPictureInPicture) {
                        Text(SettingsItem.automaticallyEntersPictureInPicture.title)
                    }
                    Toggle(isOn: $preferences.floatsVideoOnAppSwitch) {
                        Text(SettingsItem.floatsVideoOnAppSwitch.title)
                    }
                    Toggle(isOn: $preferences.floatsVideoOnDesktopSwitch) {
                        Text(SettingsItem.floatsVideoOnDesktopSwitch.title)
                    }
                    Toggle(isOn: $preferences.floatsMutedVideo) { Text(SettingsItem.floatsMutedVideo.title) }
                    Toggle(isOn: $preferences.redocksVideoOnFocus) { Text(SettingsItem.redocksVideoOnFocus.title) }
                }
            }
            .orbitSettingsGroup()

            OrbitSettingsRow("Ask") {
                Toggle("Group background chats in Working", isOn: $workingShelfEnabled)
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

    /// Draws a small window with `option`'s tabs.
    private func preview(_ option: BrowserTabLayout) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 2) {
                OrbitSettingsPictureLights()
                if !option.showsSidebar {
                    Spacer(minLength: 0)
                    if option.inline { OrbitSettingsPictureBar() }
                    OrbitSettingsPictureBar(isAccent: true, width: 26)
                    if option.inline { OrbitSettingsPictureBar() }
                    Spacer(minLength: 0)
                }
            }
            if option.showsSidebar {
                OrbitSettingsPictureBar(isAccent: true)
                ForEach(0..<3) { _ in OrbitSettingsPictureBar() }
            } else if !option.inline {
                HStack(spacing: 2) {
                    OrbitSettingsPictureBar()
                    OrbitSettingsPictureBar(isAccent: true)
                    OrbitSettingsPictureBar()
                }
            }
        }
        .padding(4)
        .frame(width: option.showsSidebar ? 24 : 70, height: option.showsSidebar ? 48 : nil, alignment: .top)
        .background(.quaternary)
    }
}
