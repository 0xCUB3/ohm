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

        private static let size = CGSize(width: 520, height: 590)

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
                    Text("Remember your recent pages, apps, and drafts locally on this Mac.")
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

    /// Which kinds of entries the timeline shows.
    private struct OrbitActivityFilter: Identifiable, Equatable {
        // MARK: - Static Variables

        static let everything = OrbitActivityFilter(id: "all", title: "All", kinds: nil)
        static let all = [
            everything,
            OrbitActivityFilter(id: "pages", title: "Pages", kinds: [.webPage]),
            OrbitActivityFilter(id: "drafts", title: "Drafts", kinds: [.draftInput]),
            OrbitActivityFilter(id: "apps", title: "Apps", kinds: [.nativeApp, .selection]),
            OrbitActivityFilter(id: "clipboard", title: "Clipboard", kinds: [.clipboard]),
            OrbitActivityFilter(id: "notifications", title: "Notifications", kinds: [.notification]),
            OrbitActivityFilter(id: "meetings", title: "Meetings", kinds: [.meetingAudio]),
        ]

        // MARK: - Variables

        let id: String
        let title: LocalizedStringResource
        /// Nil for every kind.
        let kinds: Set<ContextCaptureKind>?

        // MARK: - Actions - Comparing

        static func == (first: Self, second: Self) -> Bool { first.id == second.id }
    }

    private struct OrbitActivityFilterBar: View {
        // MARK: - Static Variables

        private static let height: CGFloat = 24

        // MARK: - Variables

        @Binding var selection: OrbitActivityFilter

        // MARK: - Body

        var body: some View {
            ScrollView(.horizontal) {
                HStack(spacing: 2) {
                    ForEach(OrbitActivityFilter.all) { filter in
                        let isSelected = filter == selection
                        Button {
                            selection = filter
                        } label: {
                            Text(filter.title)
                                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? .primary : .secondary)
                                .padding(.horizontal, 10)
                                .frame(height: Self.height)
                                .background { if isSelected { Capsule().fill(.quaternary) } }
                        }
                        .buttonStyle(OrbitPressButtonStyle(cornerRadius: Self.height / 2, showsHoverFill: !isSelected))
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
    }

    /// Everything recorded, a day at a time, with a search over all of it.
    private struct OrbitActivityTimeline: View {
        // MARK: - Types

        private struct Day: Identifiable {
            let id: Date
            let title: String
            var entries: [ContextEntry]
        }

        private struct Request: Equatable {
            var query = ""
            var filter = OrbitActivityFilter.everything
            var count = OrbitActivityTimeline.page
            var context: MemoryAccessContext
            var revision = 0
        }

        // MARK: - Static Variables

        private nonisolated static let page = 200

        @MainActor private static let dayFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.doesRelativeDateFormatting = true
            return formatter
        }()

        @MainActor private static let timeFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.dateStyle = .none
            formatter.timeStyle = .short
            return formatter
        }()

        // MARK: - Variables

        let watcher: OhmMenuBarWatcher
        @State private var request: Request
        @State private var days: [Day] = []
        @State private var hasEarlier = false
        @State private var stats = ContextHistoryStats()
        @State private var expanded: Set<ContextEntry.ID> = []

        private var emptyMessage: LocalizedStringResource? {
            if watcher.accessContext.isPrivateSpace { return "The history stays closed in a Private Space." }
            guard days.isEmpty else { return nil }
            return request.query.isEmpty && request.filter == .everything ? "Nothing Recorded Yet" : "No Results"
        }

        // MARK: - Initializers

        init(watcher: OhmMenuBarWatcher) {
            self.watcher = watcher
            _request = State(initialValue: Request(context: watcher.accessContext))
        }

        // MARK: - Body

        var body: some View {
            VStack(alignment: .leading, spacing: 10) {
                OrbitSettingsSearchField(text: $request.query, accessibilityLabel: String(localized: "Search Timeline"))
                OrbitActivityFilterBar(selection: $request.filter)
                if watcher.preferences.isEnabled, let event = watcher.lastEvent {
                    TimelineView(.everyMinute) { _ in ActivityEventRow(event: event, now: Date()) }
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                        ForEach(days) { day in
                            Section {
                                ForEach(day.entries) { entry in
                                    OrbitActivityRow(
                                        watcher: watcher, entry: entry,
                                        timeLabel: Self.timeFormatter.string(from: entry.lastSeenAt),
                                        isExpanded: expanded.contains(entry.id),
                                        toggle: { expanded.formSymmetricDifference([entry.id]) }
                                    )
                                    .equatable()
                                    Divider().padding(.leading, 44)
                                }
                            } header: {
                                Text(verbatim: day.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 12).padding(.vertical, 6)
                                    .background(.bar)
                                    .overlay(alignment: .bottom) { Divider() }
                            }
                        }
                        if hasEarlier {
                            Button("Show Earlier") { request.count += Self.page }
                                .buttonStyle(.link)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                        }
                    }
                }
                .orbitSettingsList(empty: emptyMessage)
                HStack {
                    Text(verbatim: stats.entryCount > 0 ? stats.summary : "")
                        .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                    Spacer()
                    ActivityClearMenu(watcher: watcher).disabled(stats.entryCount == 0)
                }
            }
            .task(id: request) { await load() }
            .onChange(of: watcher.accessContext) { request.context = $1 }
            .onChange(of: request.filter) { request.count = Self.page }
            .onReceive(
                NotificationCenter.default.publisher(for: ActivityWatcherPreferences.historyDidChangeNotification)
            ) { _ in request.revision &+= 1 }
        }

        // MARK: - Actions - Data

        private func load() async {
            if !request.query.isEmpty { try? await Task.sleep(for: .milliseconds(150)) }
            guard !Task.isCancelled else { return }
            var entries: [ContextEntry] = []
            var mayHaveEarlier = false
            if request.query.isEmpty {
                repeat {
                    let next = await watcher.entries(
                        kinds: request.filter.kinds, limit: Self.page, before: entries.last?.lastSeenAt)
                    entries += next
                    mayHaveEarlier = next.count == Self.page
                } while mayHaveEarlier && entries.count < request.count && !Task.isCancelled
            } else {
                entries = await watcher.entries(
                    matching: request.query, kinds: request.filter.kinds, limit: Self.page)
            }
            let current = request.context.isPrivateSpace ? ContextHistoryStats() : await watcher.stats()
            guard !Task.isCancelled else { return }
            (days, hasEarlier, stats) = (Self.days(of: entries), mayHaveEarlier, current)
        }

        @MainActor
        private static func days(of entries: [ContextEntry]) -> [Day] {
            entries.reduce(into: []) { days, entry in
                let day = Calendar.current.startOfDay(for: entry.lastSeenAt)
                if days.last?.id == day {
                    days[days.count - 1].entries.append(entry)
                } else {
                    days.append(Day(id: day, title: dayFormatter.string(from: day), entries: [entry]))
                }
            }
        }
    }

    /// One page, draft, app or copy, with every word kept of it once opened.
    private struct OrbitActivityRow: View, Equatable {
        // MARK: - Variables

        let watcher: OhmMenuBarWatcher
        let entry: ContextEntry
        let timeLabel: String
        let isExpanded: Bool
        let toggle: () -> Void

        nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.entry == rhs.entry && lhs.timeLabel == rhs.timeLabel && lhs.isExpanded == rhs.isExpanded
        }

        // MARK: - Body

        var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Button(action: toggle) { heading.contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .accessibilityHint(isExpanded ? "Hides the text" : "Shows the text")
                    Button {
                        presentActionMenu()
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Actions")
                }
                if isExpanded { OrbitActivityText(watcher: watcher, entry: entry).padding(.leading, 32) }
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .contextMenu { actions }
        }

        private var heading: some View {
            HStack(spacing: 8) {
                ActivityAppIcon(app: entry.app, size: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: entry.heading).lineLimit(1)
                    if !entry.place.isEmpty {
                        Text(verbatim: entry.place).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(verbatim: timeLabel)
                    if entry.seenCount > 1 { Text("Seen \(entry.seenCount) times") }
                }
                .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            }
        }

        @MainActor
        private func presentActionMenu() {
            let menu = NSHostingMenu(rootView: actions)
            if let event = NSApp.currentEvent, let view = event.window?.contentView {
                NSMenu.popUpContextMenu(menu, with: event, for: view)
            } else {
                menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            }
        }

        private var actions: some View {
            Group {
                let subject = ActivitySubject(entry)
                Button("Copy", systemImage: "doc.on.doc") { Task { await watcher.copyText(of: entry) } }
                Divider()
                if subject.host != nil { ActivityExcludeButton(watcher: watcher, subject: subject) }
                ActivityExcludeButton(watcher: watcher, subject: ActivitySubject(app: subject.app))
                Divider()
                Button("Forget", systemImage: "trash", role: .destructive) { Task { await watcher.forget(entry) } }
            }
            .labelStyle(.titleAndIcon)
        }
    }

    /// The text of one entry, word for word, a part at a time when it is long.
    private struct OrbitActivityText: View {
        // MARK: - Static Variables

        private static let maximumHeight: CGFloat = 240

        // MARK: - Variables

        let watcher: OhmMenuBarWatcher
        let entry: ContextEntry
        @State private var text = ""
        @State private var nextOffset: Int?
        @State private var isLoaded = false

        // MARK: - Body

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                if let url = entry.url {
                    Text(verbatim: url).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                if text.isEmpty {
                    if isLoaded { Text("No text recorded").foregroundStyle(.secondary) }
                } else {
                    ViewThatFits(in: .vertical) {
                        content
                        ScrollView { content }
                    }
                    .frame(maxHeight: Self.maximumHeight, alignment: .top)
                }
                HStack(spacing: 8) {
                    Button("Copy", systemImage: "doc.on.doc") { Task { await watcher.copyText(of: entry) } }
                        .disabled(text.isEmpty)
                    Button("Forget", systemImage: "trash") { Task { await watcher.forget(entry) } }
                }
                .controlSize(.small)
            }
            .font(.subheadline)
            // A page still open can add to its entry.
            .task(id: entry) { await load(from: 0) }
        }

        private var content: some View {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: text).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let nextOffset {
                    Button("Show More") { Task { await load(from: nextOffset) } }.buttonStyle(.link)
                }
            }
        }

        // MARK: - Actions - Data

        private func load(from offset: Int) async {
            let part = await watcher.text(of: entry, from: offset)
            guard !Task.isCancelled else { return }
            text = (offset == 0 ? "" : text) + (part?.text ?? "")
            (nextOffset, isLoaded) = (part?.nextOffset, true)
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
        @State private var stats = ContextHistoryStats()

        // MARK: - Body

        var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    sources.disabled(!watcher.preferences.isEnabled)
                    Divider()
                    Toggle("Show in menu bar when off", isOn: binding(\.showsMenuBarItem))
                    HStack {
                        Text("Keep history for")
                        Picker("Keep history for", selection: binding(\.retentionPeriod)) {
                            ForEach(ActivityRetentionPeriod.allCases) { Text(verbatim: $0.title).tag($0) }
                        }
                        .labelsHidden().fixedSize()
                        Spacer()
                        Text(verbatim: stats.summary).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Divider()
                    permissions
                    Divider()
                    Text(
                        "The history is kept on this Mac with passwords and keys removed, and agents can look things up in it. Password managers, Private Spaces, Locked Spaces, and password entry are never recorded."
                    )
                    .font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .toggleStyle(.checkbox)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .task { stats = await watcher.stats() }
            .onReceive(
                NotificationCenter.default.publisher(for: ActivityWatcherPreferences.historyDidChangeNotification)
            ) { _ in Task { stats = await watcher.stats() } }
        }

        private var sources: some View {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Web pages and form drafts", isOn: binding(\.webPageCaptureEnabled))
                Toggle("Other apps", isOn: binding(\.nativeAppCaptureEnabled))
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Read visible text", isOn: binding(\.screenTextCaptureEnabled))
                    OrbitSettingsCaption(
                        Text(
                            "Reads the text an app shares, and recognizes it on screen only when an app shares none. No pictures are kept."
                        ),
                        underCheckbox: true)
                }
                .padding(.leading, OrbitSettingsMetrics.checkboxIndent)
                .disabled(!watcher.preferences.nativeAppCaptureEnabled)
                Toggle("Clipboard", isOn: binding(\.clipboardCaptureEnabled))
                Toggle("Notifications", isOn: binding(\.notificationsCaptureEnabled))
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Meeting audio transcripts", isOn: binding(\.meetingAudioCaptureEnabled))
                    OrbitSettingsCaption(
                        Text(
                            "Adds Record Meeting to the menu bar. Your microphone is turned into text on this Mac, and no audio is kept."
                        ),
                        underCheckbox: true)
                }
            }
        }

        private var permissions: some View {
            VStack(alignment: .leading, spacing: 8) {
                permission(.accessibility, isAllowed: watcher.hasAccessibility)
                permission(.screenRecording, isAllowed: watcher.hasScreenRecording)
                if watcher.preferences.meetingAudioCaptureEnabled {
                    permission(
                        String(localized: "Microphone"), isAllowed: watcher.hasMicrophone,
                        canAsk: ContextMeetingAudioCapture.canAskForMicrophone
                    ) { watcher.allowMicrophone() }
                    permission(
                        String(localized: "Speech Recognition"), isAllowed: watcher.hasSpeechRecognition,
                        canAsk: ContextMeetingAudioCapture.canAskForSpeechRecognition
                    ) { watcher.allowSpeechRecognition() }
                }
            }
        }

        private func permission(_ permission: BrowserPermissionGuide.Permission, isAllowed: Bool) -> some View {
            self.permission(permission.title, isAllowed: isAllowed, canAsk: false) {
                watcher.openSystemSettings(for: permission)
            }
        }

        private func permission(
            _ title: String, isAllowed: Bool, canAsk: Bool, allow: @escaping () -> Void
        ) -> some View {
            HStack(spacing: 8) {
                Image(systemName: isAllowed ? "checkmark.circle" : "exclamationmark.triangle")
                    .foregroundStyle(isAllowed ? OhmStatusTone.success.color : OhmStatusTone.warning.color)
                Text(verbatim: title)
                Spacer()
                if isAllowed {
                    Text("Allowed").foregroundStyle(.secondary)
                } else {
                    Button(canAsk ? "Allow" : "Open System Settings", action: allow)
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
