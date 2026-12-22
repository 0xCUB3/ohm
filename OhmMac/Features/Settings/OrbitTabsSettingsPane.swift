import SwiftUI

struct OrbitTabsSettingsPane: View {
    // MARK: - Variables

    let core: OhmKernel

    @AppStorage(BrowserTabLayout.storageKey) private var layout = BrowserTabLayout.standard
    @AppStorage(OrbitGeneralSettingsPane.workingShelfKey) private var workingShelfEnabled = true

    var body: some View {
        OrbitSettingsForm {
            OrbitSettingsRow("Tab layout") {
                HStack(alignment: .top, spacing: 16) {
                    ForEach(BrowserTabLayout.all) { option in
                        Button {
                            layout = option
                        } label: {
                            VStack(spacing: 4) {
                                preview(option)
                                Text(verbatim: option.title)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(layout == option ? .isSelected : [])
                    }
                }
                // The label meets the previews, as in Safari, rather than their titles.
                .alignmentGuide(.firstTextBaseline) { $0[.firstTextBaseline] - 21 }
            }

            OrbitSettingsRow("Navigation") {
                Toggle(isOn: focusesNewTabs) { Text("When a link opens a new tab, make it active") }
            }
            .orbitSettingsGroup()
            OrbitSettingsCaption(
                Text("Hold Shift as you open a link to do the opposite."), underCheckbox: true)

            OrbitSettingsRow("Ask") {
                Toggle("Group background threads in Working", isOn: $workingShelfEnabled)
            }
            .orbitSettingsGroup()
        }
    }

    private var focusesNewTabs: Binding<Bool> {
        Binding(
            get: { core.state.linkPreferences?.focusesNewTabs == true },
            set: { _ = try? core.send(SetLinkBehavior(behavior: .focusesNewTabs, isOn: $0)) })
    }

    // MARK: - Actions - Previews

    /// Draws a small window with `option`'s tabs, at the size of Safari's own.
    private func preview(_ option: BrowserTabLayout) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 2) {
                ForEach(0..<3) { _ in Circle().fill(.secondary).frame(width: 3, height: 3) }
                if !option.showsSidebar {
                    Spacer(minLength: 0)
                    if option.inline { tab(false) }
                    tab(true).frame(width: 26)
                    if option.inline { tab(false) }
                    Spacer(minLength: 0)
                }
            }
            if option.showsSidebar {
                tab(true)
                ForEach(0..<3) { _ in tab(false) }
            } else if !option.inline {
                HStack(spacing: 2) {
                    tab(false)
                    tab(true)
                    tab(false)
                }
            }
        }
        .padding(4)
        .frame(width: option.showsSidebar ? 24 : 70, height: option.showsSidebar ? 48 : nil, alignment: .top)
        .background(.quaternary)
        .frame(width: 70, height: 48, alignment: .topLeading)
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(shape)
        .overlay(shape.strokeBorder(.separator))
        .padding(3)
        .overlay {
            if layout == option {
                RoundedRectangle(cornerRadius: 9).strokeBorder(Color.accentColor, lineWidth: 2)
            }
        }
        .accessibilityHidden(true)
    }

    private func tab(_ selected: Bool) -> some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(selected ? Color.accentColor : Color.secondary.opacity(0.35))
            .frame(height: 5)
    }
}
