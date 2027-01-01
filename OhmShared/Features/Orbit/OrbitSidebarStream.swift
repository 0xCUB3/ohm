import SwiftUI

extension EnvironmentValues {
    /// Room left for chat rows after both headers and one scrollable tab row.
    @Entry var sidebarChatReservation: CGFloat = .infinity
}

/// Tabs take the height of their contents up to the room left by the chat list.
/// Each list keeps its own scroll position and native drag and swipe handling.
struct OrbitSidebarStream<Tabs: View, Closed: View, Agents: View>: View {
    // MARK: - Variables

    let space: SpaceModel
    let offersAgents: Bool
    let newTab: () -> Void
    @ViewBuilder let closedTabs: () -> Closed
    @ViewBuilder let tabs: () -> Tabs
    @ViewBuilder let agents: () -> Agents

    @State private var expanded = true
    @State private var tabHeight: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var count: Int {
        #if os(macOS)
            let hidesAgents = offersAgents
        #else
            let hidesAgents = true
        #endif
        return space.tabs.models.count { $0.placement == .current && !(hidesAgents && $0.nativeView == .ask) }
    }

    // MARK: - Body

    var body: some View {
        GeometryReader { proxy in
            let headers = OrbitSidebarHeadingMetrics.height * (expanded ? 3 : 2)
            let divider = OrbitSidebarHeadingMetrics.gap * 2 + OrbitSidebarHeadingMetrics.dividerHeight
            VStack(spacing: 0) {
                OrbitSidebarHeading(title: String(localized: "Tabs"), count: count, expanded: $expanded) {
                    Menu {
                        closedTabs().labelStyle(.titleAndIcon)
                    } label: {
                        Label(String(localized: "New Tab"), systemImage: "plus")
                    } primaryAction: {
                        expanded = true
                        newTab()
                    }
                    .menuStyle(.button).menuIndicator(.hidden)
                    .contextMenu { closedTabs().labelStyle(.titleAndIcon) }
                    .help(String(localized: "New Tab"))
                    .accessibilityIdentifier("orbit-sidebar-new-tab")
                }
                if expanded {
                    tabs()
                        .onScrollGeometryChange(for: CGFloat.self) {
                            $0.contentSize.height
                        } action: { _, height in
                            tabHeight = max(1, height)
                        }
                        .frame(
                            minHeight: min(tabHeight ?? 0, OrbitSidebarHeadingMetrics.height),
                            maxHeight: tabHeight, alignment: .top
                        )
                        .layoutPriority(1)
                }
                if offersAgents {
                    #if os(macOS)
                        OrbitSidebarSeparator().padding(.horizontal, OrbitSidebarHeadingMetrics.inset)
                            .padding(.vertical, OrbitSidebarHeadingMetrics.gap)
                    #else
                        Divider().padding(.horizontal, 20).padding(.vertical, OrbitSidebarHeadingMetrics.gap)
                    #endif
                    agents().environment(\.sidebarChatReservation, max(0, proxy.size.height - headers - divider))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: expanded)
        }
    }
}

enum OrbitSidebarHeadingMetrics {
    #if os(macOS)
        static let height = OrbitSidebarMetrics.rowHeight
        static let gap: CGFloat = 10
        static let dividerHeight: CGFloat = 0.5
        static let inset: CGFloat = 8
        static let font = OrbitSidebarMetrics.titleFont
    #else
        static let height = OrbitMobileTokens.ipadSidebarRowHeight
        static let gap: CGFloat = 6
        static let dividerHeight: CGFloat = 1
        static let inset: CGFloat = 12
        static let font = Font.subheadline
    #endif
}

struct OrbitSidebarHeading<Actions: View>: View {
    // MARK: - Variables

    let title: String
    var count = 0
    @Binding var expanded: Bool
    @ViewBuilder let actions: () -> Actions

    // MARK: - Body

    var body: some View {
        HStack(spacing: 0) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Text(verbatim: title).fontWeight(.semibold)
                    if count > 5 {
                        Text(count, format: .number).monospacedDigit().font(.caption)
                            .padding(.horizontal, 6).padding(.vertical, 1).background(.quaternary, in: Capsule())
                    }
                    Image(systemName: expanded ? "chevron.down" : "chevron.forward").font(.caption2.bold())
                }
                .padding(.leading, 10)
                .frame(maxWidth: .infinity, minHeight: OrbitSidebarHeadingMetrics.height, alignment: .leading)
                .contentShape(.capsule)
            }
            .buttonStyle(OrbitFlyoutPressStyle())
            .accessibilityValue(expanded ? String(localized: "Expanded") : String(localized: "Collapsed"))
            Group { actions() }
                .labelStyle(.iconOnly)
                #if os(macOS)
                    .buttonStyle(BrowserFieldButtonStyle(symbolSize: 15, size: CGSize(width: 30, height: 30)))
                #else
                    .buttonStyle(OrbitSidebarIconStyle()).imageScale(.large)
                #endif
        }
        .font(OrbitSidebarHeadingMetrics.font)
        #if os(macOS)
            .foregroundStyle(.secondary)
        #else
            .foregroundStyle(Color.primary.opacity(0.68))
        #endif
        .padding(.horizontal, OrbitSidebarHeadingMetrics.inset)
        .frame(height: OrbitSidebarHeadingMetrics.height)
    }
}

#if os(iOS)
    struct OrbitSidebarIconStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            let size = OrbitSidebarHeadingMetrics.height
            configuration.label.frame(width: size, height: size).contentShape(.capsule)
                .opacity(configuration.isPressed ? 0.6 : 1)
        }
    }
#endif
