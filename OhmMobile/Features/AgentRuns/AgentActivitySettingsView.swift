import ActivityKit
import SwiftUI
import UIKit

/// Settings page for how the Live Activity works and what it shows, with a live preview drawn from the real
/// Lock Screen card and Dynamic Island views.
struct AgentActivitySettingsView: View {
    // MARK: - Types

    private enum PreviewSurface: String, CaseIterable, Identifiable {
        case lockScreen
        case island

        var id: String { rawValue }

        var title: String {
            switch self {
            case .lockScreen: String(localized: "Lock Screen")
            case .island: String(localized: "Dynamic Island")
            }
        }
    }

    // MARK: - Static Variables

    private static let previewMacA = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    private static let previewMacB = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    private static let previewChatA = UUID(uuidString: "00000000-0000-0000-0000-000000000011")!
    private static let previewChatB = UUID(uuidString: "00000000-0000-0000-0000-000000000012")!
    private static let previewChatC = UUID(uuidString: "00000000-0000-0000-0000-000000000013")!
    private static let previewTurnA = UUID(uuidString: "00000000-0000-0000-0000-000000000021")!
    private static let previewTurnB = UUID(uuidString: "00000000-0000-0000-0000-000000000022")!
    private static let previewTurnC = UUID(uuidString: "00000000-0000-0000-0000-000000000023")!
    private static let previewQuestion = UUID(uuidString: "00000000-0000-0000-0000-000000000031")!

    // MARK: - Variables

    @Bindable private var preferences = AgentActivityPreferences.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var previewSurface: PreviewSurface = .lockScreen
    @State private var systemActivitiesEnabled = ActivityAuthorizationInfo().areActivitiesEnabled
    @State private var previewNow = Date.now

    private var previewState: AgentActivity.ContentState? {
        AgentActivity.ContentState(of: previewRuns, at: previewNow, settings: preferences.settings)
    }

    private var previewRuns: [AgentRun] {
        let primaryState: AgentRun.State = preferences.settings.trigger == .needsAttention ? .needsYou : .running
        var primary = AgentRun(
            id: Self.previewChatA,
            turnID: Self.previewTurnA,
            macID: Self.previewMacA,
            macName: "MacBook Pro",
            state: primaryState,
            title: String(localized: "Fix checkout totals"),
            words: primaryState == .needsYou
                ? String(localized: "Run npm test in checkout?")
                : String(localized: "Updating tax calculation tests"),
            workspaceName: "ohm-browser",
            providerTitle: "Claude",
            stepCount: 4,
            startedAt: previewNow.addingTimeInterval(-134),
            changedAt: previewNow,
            question: primaryState == .needsYou
                ? .init(id: Self.previewQuestion, summary: "", takesYesOrNo: true)
                : nil)
        if primaryState == .needsYou { primary.stepCount = 6 }

        let secondary = AgentRun(
            id: Self.previewChatB,
            turnID: Self.previewTurnB,
            macID: Self.previewMacB,
            macName: "Mac Studio",
            state: .running,
            title: String(localized: "Review sidebar PR"),
            words: String(localized: "Checking layout changes"),
            workspaceName: "web-app",
            providerTitle: "Codex",
            stepCount: 2,
            startedAt: previewNow.addingTimeInterval(-62),
            changedAt: previewNow.addingTimeInterval(-10))

        let tertiary = AgentRun(
            id: Self.previewChatC,
            turnID: Self.previewTurnC,
            macID: Self.previewMacA,
            macName: "MacBook Pro",
            state: .finished,
            title: String(localized: "Summarize release notes"),
            words: String(localized: "Added three entries for iOS."),
            workspaceName: "docs",
            providerTitle: "Claude",
            stepCount: 3,
            startedAt: previewNow.addingTimeInterval(-210),
            changedAt: previewNow.addingTimeInterval(-20))

        return [primary, secondary, tertiary]
    }

    // MARK: - Body

    var body: some View {
        Form {
            previewSection
            if !systemActivitiesEnabled { systemDisabledSection }
            behaviorSection
            if preferences.settings.isEnabled { contentSection }
            if preferences.settings != .standard {
                Section {
                    Button("Reset to Defaults") {
                        withAnimation(.snappy) { preferences.reset() }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Live Activity")
        .navigationBarTitleDisplayMode(.inline)
        .animation(.snappy, value: preferences.settings)
        .onAppear {
            previewNow = .now
            systemActivitiesEnabled = ActivityAuthorizationInfo().areActivitiesEnabled
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                systemActivitiesEnabled = ActivityAuthorizationInfo().areActivitiesEnabled
            }
        }
    }

    // MARK: - Actions - Sections

    private var previewSection: some View {
        Section {
            VStack(spacing: 14) {
                if let state = previewState, preferences.settings.isEnabled {
                    AgentActivityIslandCompactPreview(state: state, isStale: false)
                        .allowsHitTesting(false)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(Text("Compact Dynamic Island preview"))

                    Group {
                        switch previewSurface {
                        case .lockScreen:
                            AgentActivityCard(state: state, isStale: false)
                                .background(
                                    Color(uiColor: .secondarySystemGroupedBackground),
                                    in: .rect(cornerRadius: 22, style: .continuous))
                        case .island:
                            AgentActivityIslandExpandedPreview(state: state, isStale: false)
                        }
                    }
                    .frame(maxWidth: 380)
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(
                        Text(
                            previewSurface == .lockScreen
                                ? "Lock Screen preview"
                                : "Expanded Dynamic Island preview"))

                    Picker("Preview", selection: $previewSurface) {
                        ForEach(PreviewSurface.allCases) { surface in
                            Text(verbatim: surface.title).tag(surface)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 260)
                } else {
                    Text("Live Activity is off")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 88)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
            .listRowBackground(Color.clear)
        }
    }

    private var systemDisabledSection: some View {
        Section {
            HStack(spacing: 12) {
                Label("Live Activities are off in iOS Settings.", systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        openURL(url)
                    }
                }
                .font(.subheadline.weight(.medium))
            }
        }
    }

    private var behaviorSection: some View {
        Section {
            Toggle("Live Activity", isOn: $preferences.settings.isEnabled)
            if preferences.settings.isEnabled {
                Picker("Show When", selection: $preferences.settings.trigger) {
                    ForEach(AgentActivitySettings.Trigger.allCases) { trigger in
                        Text(verbatim: trigger.title).tag(trigger)
                    }
                }
                Picker("Layout", selection: $preferences.settings.layout) {
                    ForEach(AgentActivitySettings.Layout.allCases) { layout in
                        Text(verbatim: layout.title).tag(layout)
                    }
                }
                Picker("After Finishing", selection: $preferences.settings.doneDuration) {
                    ForEach(AgentActivitySettings.DoneDuration.allCases) { duration in
                        Text(verbatim: duration.title).tag(duration)
                    }
                }
            }
        }
    }

    private var contentSection: some View {
        Section {
            Toggle("Hide Content on Lock Screen", isOn: $preferences.settings.hideContent)
            if !preferences.settings.hideContent {
                Toggle("Current Action", isOn: $preferences.settings.showsStatusText)
                Toggle("Chat Title", isOn: $preferences.settings.showsTitle)
                Toggle("Project Folder", isOn: $preferences.settings.showsProject)
                Toggle("Mac Name", isOn: $preferences.settings.showsMac)
                Toggle("Model", isOn: $preferences.settings.showsModel)
                Toggle("Time Running", isOn: $preferences.settings.showsElapsed)
                Toggle("Step Count", isOn: $preferences.settings.showsSteps)
            }
        } header: {
            Text("Content & Privacy")
        } footer: {
            if preferences.settings.hideContent {
                Text("Titles, messages, and details are also hidden in pushed notifications.")
            }
        }
    }
}
