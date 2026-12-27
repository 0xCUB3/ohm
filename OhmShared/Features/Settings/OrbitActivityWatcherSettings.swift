#if os(macOS)
    import OhmMemory
    import SwiftUI

    /// Context Awareness in Settings › Agents: whether it works, everything it recorded, and what it leaves out.
    struct OrbitActivityWatcherSettingsRows: View {
        // MARK: - Types

        private enum Pane: CaseIterable {
            case timeline, exclusions, options

            var title: LocalizedStringKey {
                switch self {
                case .timeline: "Timeline"
                case .exclusions: "Exclusions"
                case .options: "Options"
                }
            }
        }

        // MARK: - Static Variables

        private static let size = CGSize(width: 520, height: 540)

        // MARK: - Variables

        private let watcher = OhmMenuBarWatcher.shared
        @State private var pane = Pane.timeline

        // MARK: - Body

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                header
                HStack {
                    ContextAwarenessStatusPill(watcher: watcher)
                    Spacer()
                    ContextAwarenessPauseControls(watcher: watcher)
                }
                if watcher.preferences.isEnabled, watcher.needsScreenRecording {
                    ContextAwarenessPermissionBanner(watcher: watcher)
                }
                Picker("View", selection: $pane) {
                    ForEach(Pane.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
                switch pane {
                case .timeline: OrbitActivityTimeline(watcher: watcher)
                case .exclusions: OrbitActivityExclusions(watcher: watcher)
                case .options: OrbitActivityOptions(watcher: watcher)
                }
            }
            .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
            .onAppear { watcher.refresh() }
            .onReceive(
                NotificationCenter.default.publisher(for: OrbitSettingsPlatform.applicationDidBecomeActiveNotification)
            ) { _ in watcher.refresh() }
        }

        private var header: some View {
            HStack(spacing: 10) {
                Image(systemName: "square.3.layers.3d").font(.title2).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Context Awareness").font(.headline)
                    Text("Remember your recent apps, windows, and pages locally on this Mac.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle(
                    "Context Awareness",
                    isOn: Binding {
                        watcher.preferences.isEnabled
                    } set: {
                        watcher.setEnabled($0)
                    }
                )
                .toggleStyle(.switch).labelsHidden()
            }
        }
    }

    // MARK: - Timeline

    /// Everything recorded, a day at a time, with a search over all of it.
    private struct OrbitActivityTimeline: View {
        // MARK: - Types

        private struct Day: Identifiable {
            let id: Date
            var records: [ActivityRecord]

            var title: String {
                let formatter = DateFormatter()
                (formatter.dateStyle, formatter.doesRelativeDateFormatting) = (.medium, true)
                return formatter.string(from: id)
            }
        }

        private struct Request: Equatable {
            var query = ""
            var count = OrbitActivityTimeline.page
            var isPrivate = false
            var revision = 0
        }

        // MARK: - Static Variables

        private nonisolated static let page = 200

        // MARK: - Variables

        let watcher: OhmMenuBarWatcher
        @State private var request = Request()
        @State private var days: [Day] = []
        @State private var hasEarlier = false
        @State private var stats = ActivityStoreStats.empty
        @State private var expanded: Set<ActivityRecord.ID> = []

        private var emptyMessage: LocalizedStringResource? {
            if watcher.accessContext.isPrivateSpace { return "The history stays closed in a Private Space." }
            guard days.isEmpty else { return nil }
            return request.query.isEmpty ? "Nothing Recorded Yet" : "No Results"
        }

        // MARK: - Body

        var body: some View {
            VStack(alignment: .leading, spacing: 10) {
                OrbitSettingsSearchField(text: $request.query, accessibilityLabel: String(localized: "Search Timeline"))
                if watcher.preferences.isEnabled, let event = watcher.lastEvent {
                    TimelineView(.everyMinute) { _ in ActivityEventRow(event: event, now: Date()) }
                }
                List {
                    ForEach(days) { day in
                        Section(day.title) {
                            ForEach(day.records) { record in
                                OrbitActivityRow(
                                    watcher: watcher, record: record, isExpanded: expanded.contains(record.id)
                                ) { expanded.formSymmetricDifference([record.id]) }
                            }
                        }
                    }
                    if hasEarlier {
                        Button("Show Earlier") { request.count += Self.page }.buttonStyle(.link)
                    }
                }
                .orbitSettingsList(empty: emptyMessage)
                HStack {
                    Text(verbatim: summary).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                    Spacer()
                    ActivityClearMenu(watcher: watcher).disabled(stats.rowCount == 0)
                }
            }
            .task(id: request) { await load() }
            .onChange(of: watcher.accessContext.isPrivateSpace, initial: true) { request.isPrivate = $1 }
            .onReceive(
                NotificationCenter.default.publisher(for: ActivityWatcherPreferences.historyDidChangeNotification)
            ) { _ in request.revision &+= 1 }
        }

        /// How much is kept, how much room it takes, and since when.
        private var summary: String {
            guard stats.rowCount > 0, let oldest = stats.oldestTimestamp, let newest = stats.newestTimestamp else {
                return ""
            }
            let entries =
                stats.rowCount == 1 ? String(localized: "1 entry") : String(localized: "\(stats.rowCount) entries")
            let size = ByteCountFormatter.string(fromByteCount: stats.databaseBytes, countStyle: .file)
            let days = DateIntervalFormatter()
            (days.dateStyle, days.timeStyle) = (.medium, .none)
            return [entries, size, days.string(from: oldest, to: newest)].joined(separator: " · ")
        }

        // MARK: - Actions - Data

        private func load() async {
            let context = watcher.accessContext
            if !request.query.isEmpty { try? await Task.sleep(for: .milliseconds(150)) }
            guard !Task.isCancelled else { return }
            var records: [ActivityRecord] = []
            var mayHaveEarlier = false
            if request.query.isEmpty {
                repeat {
                    let next =
                        (try? await watcher.store.recent(
                            limit: Self.page, before: records.last?.lastSeenAt, context: context)) ?? []
                    records += next
                    mayHaveEarlier = next.count == Self.page
                } while mayHaveEarlier && records.count < request.count
            } else {
                records =
                    (try? await watcher.store.search(query: request.query, limit: Self.page, context: context)) ?? []
                records.sort { $0.lastSeenAt > $1.lastSeenAt }
            }
            let current = context.isPrivateSpace ? .empty : (try? await watcher.store.stats()) ?? .empty
            guard !Task.isCancelled else { return }
            (days, hasEarlier, stats) = (Self.days(of: records), mayHaveEarlier, current)
        }

        private static func days(of records: [ActivityRecord]) -> [Day] {
            records.reduce(into: []) { days, record in
                let day = Calendar.current.startOfDay(for: record.lastSeenAt)
                if days.last?.id == day {
                    days[days.count - 1].records.append(record)
                } else {
                    days.append(Day(id: day, records: [record]))
                }
            }
        }
    }

    /// One window or page, with the text kept of it once opened.
    private struct OrbitActivityRow: View {
        // MARK: - Variables

        let watcher: OhmMenuBarWatcher
        let record: ActivityRecord
        let isExpanded: Bool
        let toggle: () -> Void

        // MARK: - Body

        var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Button(action: toggle) { heading.contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .accessibilityHint(isExpanded ? "Hides the text" : "Shows the text")
                    Menu {
                        actions
                    } label: {
                        Label("Actions", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
                if isExpanded { details.padding(.leading, 32) }
            }
            .padding(.vertical, 3)
            .contextMenu { actions }
        }

        private var heading: some View {
            HStack(spacing: 8) {
                ActivityAppIcon(app: ActivityApp(record), size: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: record.heading).lineLimit(1)
                    if !record.place.isEmpty {
                        Text(verbatim: record.place).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(record.lastSeenAt, format: .dateTime.hour().minute())
                    if record.seenCount > 1 { Text("Seen \(record.seenCount) times") }
                }
                .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            }
        }

        private var details: some View {
            VStack(alignment: .leading, spacing: 4) {
                if let url = record.url {
                    Text(verbatim: url).lineLimit(1).truncationMode(.middle)
                }
                if record.summaryText.isEmpty {
                    Text("No text recorded")
                } else {
                    Text(verbatim: record.summaryText).foregroundStyle(.primary)
                }
            }
            .font(.subheadline).foregroundStyle(.secondary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        }

        private var actions: some View {
            Group {
                let subject = ActivitySubject(record)
                if subject.host != nil { ActivityExcludeButton(watcher: watcher, subject: subject) }
                ActivityExcludeButton(watcher: watcher, subject: ActivitySubject(app: subject.app))
                Divider()
                Button("Delete Entry", systemImage: "trash", role: .destructive) {
                    Task { await watcher.delete(record) }
                }
            }
            .labelStyle(.titleAndIcon)
        }
    }

    // MARK: - Exclusions

    /// The apps and websites that are never recorded.
    private struct OrbitActivityExclusions: View {
        // MARK: - Variables

        let watcher: OhmMenuBarWatcher
        @State private var website = ""
        @State private var picksApp = false

        // MARK: - Body

        var body: some View {
            VStack(alignment: .leading, spacing: 10) {
                Text("These apps and websites are never recorded.").foregroundStyle(.secondary)
                List {
                    section("Apps", of: watcher.preferences.excludedApps, from: \.excludedApps) { entry in
                        let app = ActivityApp(excluded: entry)
                        ActivityAppIcon(app: app)
                        Text(verbatim: app.name)
                    }
                    section("Websites", of: watcher.preferences.excludedDomains, from: \.excludedDomains) { host in
                        Image(systemName: "globe").frame(width: 20).foregroundStyle(.secondary)
                        Text(verbatim: host)
                    }
                    Section("Always Protected") {
                        ForEach(ActivityWatcherExclusion.builtInProtectedLabels, id: \.self) { label in
                            HStack(spacing: 8) {
                                Image(systemName: "lock.fill").frame(width: 20)
                                Text(verbatim: label)
                            }
                            .foregroundStyle(.secondary)
                        }
                    }
                }
                .orbitSettingsList(empty: nil)
                HStack(spacing: 8) {
                    Button("Add App…") { picksApp = true }
                        .ohmPopover(isPresented: $picksApp, arrowEdge: .top) {
                            OrbitActivityAppPicker { app in
                                watcher.setExcluded(true, ActivitySubject(app: app))
                                picksApp = false
                            }
                        }
                    Spacer()
                    TextField("Website", text: $website, prompt: Text(verbatim: "example.com"))
                        .textFieldStyle(.roundedBorder).labelsHidden().frame(width: 200)
                        .onSubmit(addWebsite)
                    Button("Add Website", action: addWebsite)
                        .disabled(ActivityWatcherExclusion.normalizedDomain(website) == nil)
                }
            }
        }

        @ViewBuilder
        private func section<Entry: View>(
            _ title: LocalizedStringKey, of entries: [String],
            from list: WritableKeyPath<ActivityWatcherPreferences, [String]>,
            @ViewBuilder entry: @escaping (String) -> Entry
        ) -> some View {
            if !entries.isEmpty {
                Section(title) {
                    ForEach(entries, id: \.self) { name in
                        HStack(spacing: 8) {
                            entry(name)
                            Spacer()
                            Button("Remove") { watcher.update { $0[keyPath: list].removeAll { $0 == name } } }
                                .buttonStyle(.link)
                        }
                    }
                }
            }
        }

        // MARK: - Actions - Editing

        private func addWebsite() {
            guard let host = ActivityWatcherExclusion.normalizedDomain(website) else { return }
            watcher.update {
                if !$0.excludedDomains.contains(host) { $0.excludedDomains = ($0.excludedDomains + [host]).sorted() }
            }
            website = ""
        }
    }

    /// The apps on this Mac, to pick one from by its icon and name.
    private struct OrbitActivityAppPicker: View {
        // MARK: - Variables

        let pick: (ActivityApp) -> Void
        @State private var apps: [ActivityApp] = []
        @State private var query = ""

        private var shown: [ActivityApp] {
            query.isEmpty ? apps : apps.filter { $0.name.localizedStandardContains(query) || $0.bundleID == query }
        }

        // MARK: - Body

        var body: some View {
            VStack(spacing: 8) {
                OrbitSettingsSearchField(text: $query, accessibilityLabel: String(localized: "Search Apps"))
                List(shown) { app in
                    Button {
                        pick(app)
                    } label: {
                        HStack(spacing: 8) {
                            ActivityAppIcon(app: app)
                            Text(verbatim: app.name).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .orbitSettingsList(empty: apps.isEmpty || !shown.isEmpty ? nil : "No Results")
            }
            .padding(12)
            .frame(width: 280, height: 340)
            .task { apps = await ActivityApp.installed() }
        }
    }

    // MARK: - Options

    private struct OrbitActivityOptions: View {
        // MARK: - Variables

        let watcher: OhmMenuBarWatcher

        // MARK: - Body

        var body: some View {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Read visible text", isOn: binding(\.screenTextCaptureEnabled))
                        .disabled(!watcher.preferences.isEnabled)
                    OrbitSettingsCaption(
                        Text(
                            "Reads the text an app shares, and recognizes it on screen only when an app shares none. No pictures are kept."
                        ),
                        underCheckbox: true)
                }
                Toggle("Show in menu bar when off", isOn: binding(\.showsMenuBarItem))
                HStack {
                    Text("Keep history for")
                    Picker("Keep history for", selection: binding(\.retentionPeriod)) {
                        ForEach(ActivityRetentionPeriod.allCases) { Text(verbatim: $0.title).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
                Divider()
                permission(.screenRecording, isAllowed: watcher.hasScreenRecording)
                permission(.accessibility, isAllowed: watcher.hasAccessibility)
                Divider()
                Text(
                    "The history is kept on this Mac with passwords and keys removed, and agents can look things up in it. Password managers, Private Spaces, Locked Spaces, and password entry are never recorded."
                )
                .font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.checkbox)
        }

        private func permission(_ permission: BrowserPermissionGuide.Permission, isAllowed: Bool) -> some View {
            HStack(spacing: 8) {
                Image(systemName: isAllowed ? "checkmark.circle" : "exclamationmark.triangle")
                    .foregroundStyle(isAllowed ? OhmStatusTone.success.color : OhmStatusTone.warning.color)
                Text(verbatim: permission.title)
                Spacer()
                if isAllowed {
                    Text("Allowed").foregroundStyle(.secondary)
                } else {
                    Button("Open System Settings") { watcher.openSystemSettings(for: permission) }
                }
            }
        }

        // MARK: - Actions - Bindings

        private func binding<Value>(_ keyPath: WritableKeyPath<ActivityWatcherPreferences, Value>) -> Binding<Value> {
            Binding {
                watcher.preferences[keyPath: keyPath]
            } set: { value in
                watcher.update { $0[keyPath: keyPath] = value }
            }
        }
    }
#endif
