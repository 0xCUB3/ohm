#if os(macOS)
    import OhmMemory
    import SwiftUI

    /// Context Awareness in Settings › Agents: whether it works, what the person did, and what it leaves out.
    struct OrbitActivityWatcherSettingsRows: View {
        // MARK: - Types

        /// What the sheet goes to and comes back from.
        private enum Page {
            case exclusions, sources, voice

            var title: LocalizedStringKey {
                switch self {
                case .exclusions: "Exclusions"
                case .sources: "Sources & Permissions"
                case .voice: "Voice & Meetings"
                }
            }
        }

        // MARK: - Static Variables

        /// Makes the sheet 560 by 640 points with its margins and Done.
        private static let size = CGSize(width: 520, height: 564)
        /// Room for the focus rings at the edges.
        private static let ringRoom: CGFloat = 6

        // MARK: - Variables

        private let watcher = OhmMenuBarWatcher.shared
        @State private var page: Page?
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private var excludedCount: Int {
            watcher.preferences.excludedApps.count + watcher.preferences.excludedDomains.count
        }

        // MARK: - Body

        var body: some View {
            ZStack(alignment: .topLeading) {
                // It stays while another page covers it, so the history is where the person left it.
                VStack(alignment: .leading, spacing: 12) {
                    controls
                    OrbitActivityHistory(watcher: watcher)
                }
                .offset(x: page == nil ? 0 : -Self.size.width - 2 * Self.ringRoom)
                .disabled(page != nil).accessibilityHidden(page != nil)
                if let page {
                    VStack(alignment: .leading, spacing: 12) {
                        header(of: page)
                        switch page {
                        case .exclusions: OrbitActivityExclusions(watcher: watcher)
                        case .sources: OrbitActivityOptions(watcher: watcher)
                        case .voice: OhmVoiceSettings(watcher: watcher)
                        }
                    }
                    .frame(maxHeight: .infinity, alignment: .top)
                    .transition(.move(edge: .trailing))
                }
            }
            .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
            .clipShape(Rectangle().inset(by: -Self.ringRoom))
            .onAppear { watcher.refresh() }
            .onReceive(
                NotificationCenter.default.publisher(for: OrbitSettingsPlatform.applicationDidBecomeActiveNotification)
            ) { _ in watcher.refresh() }
            .onChange(of: watcher.episodeToShow) { if $1 != nil { show(nil) } }
        }

        private var controls: some View {
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Context Awareness").font(.headline)
                            Text("Remember your recent pages, apps, and drafts locally on this Mac.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        ContextAwarenessSwitch(watcher: watcher)
                    }
                    HStack {
                        ContextAwarenessStatusPill(watcher: watcher)
                        Spacer()
                        ContextAwarenessPauseMenu(watcher: watcher).controlSize(.small)
                    }
                    if watcher.preferences.isEnabled, watcher.needsScreenRecording {
                        ContextAwarenessPermissionBanner(watcher: watcher)
                    }
                    VStack(spacing: 0) {
                        Divider()
                        row(to: .exclusions) {
                            Text(excludedCount == 0 ? "None" : "\(excludedCount) excluded")
                        }
                        Divider()
                        row(to: .sources) {
                            Text(watcher.hasNeededPermissions ? "All allowed" : "Needs setup")
                        }
                        Divider()
                        row(to: .voice) {
                            let dictation = watcher.dictation.preferences
                            if !watcher.hasNeededVoicePermissions {
                                Text("Needs setup")
                            } else if dictation.isDictationEnabled {
                                Text(verbatim: dictation.shortcut.title)
                            } else {
                                Text(watcher.preferences.meetingAudioCaptureEnabled ? "Meetings" : "Off")
                            }
                        }
                    }
                    .padding(.bottom, -4)
                }
                .padding(6)
            }
        }

        private func row(to page: Page, @ViewBuilder detail: () -> some View) -> some View {
            Button {
                show(page)
            } label: {
                HStack(spacing: 6) {
                    Text(page.title)
                    Spacer()
                    detail().foregroundStyle(.secondary).monospacedDigit()
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 6)
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(OrbitPressButtonStyle(pressedScale: 1, cornerRadius: 6, showsHoverFill: true))
            .padding(.horizontal, -6)
        }

        private func header(of page: Page) -> some View {
            ZStack {
                Text(page.title).font(.headline)
                Button {
                    show(nil)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left").fontWeight(.semibold)
                        Text("Back")
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                }
                .buttonStyle(OrbitPressButtonStyle(cornerRadius: 6, showsHoverFill: true))
                .keyboardShortcut("[", modifiers: .command)
                .padding(.leading, -8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }

        // MARK: - Actions - Pages

        private func show(_ next: Page?) {
            withAnimation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion)) { page = next }
        }
    }

    // MARK: - History

    /// Which kinds of entries the history shows, or the day's sessions put together from all of them.
    private struct OrbitActivityFilter: Identifiable, Equatable {
        // MARK: - Static Variables

        static let sessions = OrbitActivityFilter(id: "sessions", title: "Sessions", kinds: nil, pageSize: 1_000)
        static let everything = OrbitActivityFilter(id: "all", title: "All", kinds: nil)
        static let all = [
            sessions,
            everything,
            OrbitActivityFilter(id: "pages", title: "Pages", kinds: [.webPage]),
            OrbitActivityFilter(id: "drafts", title: "Drafts", kinds: [.draftInput]),
            OrbitActivityFilter(id: "apps", title: "Apps", kinds: [.nativeApp, .selection]),
            OrbitActivityFilter(id: "clipboard", title: "Clipboard", kinds: [.clipboard]),
            OrbitActivityFilter(id: "notifications", title: "Notifications", kinds: [.notification]),
            OrbitActivityFilter(id: "meetings", title: "Voice", kinds: [.meetingAudio]),
        ]

        // MARK: - Variables

        let id: String
        let title: LocalizedStringResource
        /// Nil for every kind.
        let kinds: Set<ContextCaptureKind>?
        /// How many entries are read at first, and again for Show Earlier.
        var pageSize = 200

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
                HStack(spacing: 1) {
                    ForEach(OrbitActivityFilter.all) { filter in
                        let isSelected = filter == selection
                        Button {
                            selection = filter
                        } label: {
                            Text(filter.title)
                                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? .primary : .secondary)
                                .padding(.horizontal, 7)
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

    /// Picks a day from as far back as the history goes.
    private struct OrbitActivityDayPicker: View {
        // MARK: - Static Variables

        private static let relativeFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.doesRelativeDateFormatting = true
            return formatter
        }()

        // MARK: - Variables

        @Binding var selection: Date
        let retention: ActivityRetentionPeriod

        private var recentDays: [Date] {
            let today = Calendar.current.startOfDay(for: Date())
            let directLimit = min(retention.days, 30)
            return (0...directLimit).compactMap { Calendar.current.date(byAdding: .day, value: -$0, to: today) }
        }

        private var olderMonths: [(title: String, days: [Date])] {
            guard retention.days > 30 else { return [] }
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: Date())
            var groups: [(key: DateComponents, title: String, days: [Date])] = []
            for offset in 31...retention.days {
                guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { continue }
                let key = calendar.dateComponents([.year, .month], from: day)
                if let last = groups.last, last.key == key {
                    groups[groups.count - 1].days.append(day)
                } else {
                    groups.append((key, day.formatted(.dateTime.month(.wide).year()), [day]))
                }
            }
            return groups.map { ($0.title, $0.days) }
        }

        // MARK: - Body

        var body: some View {
            Menu(Self.title(of: selection)) {
                Picker("Day", selection: $selection) {
                    ForEach(recentDays, id: \.self) { Label(Self.title(of: $0), systemImage: "calendar").tag($0) }
                }
                .pickerStyle(.inline).labelsHidden().labelStyle(.titleAndIcon)
                let months = olderMonths
                if !months.isEmpty {
                    Divider()
                    ForEach(months, id: \.title) { month in
                        Menu(month.title) {
                            Picker(month.title, selection: $selection) {
                                ForEach(month.days, id: \.self) {
                                    Label(Self.title(of: $0), systemImage: "calendar").tag($0)
                                }
                            }
                            .pickerStyle(.inline).labelsHidden().labelStyle(.titleAndIcon)
                        }
                    }
                }
            }
            .controlSize(.small)
            .fixedSize()
            .accessibilityLabel("Day")
            .accessibilityValue(Self.title(of: selection))
        }

        // MARK: - Actions - Wording

        /// Today and Yesterday by name, and any other day by its date.
        static func title(of day: Date) -> String {
            Calendar.current.isDateInToday(day) || Calendar.current.isDateInYesterday(day)
                ? relativeFormatter.string(from: day)
                : day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        }
    }

    /// The sessions or entries of a day, with a search over all of them.
    private struct OrbitActivityHistory: View {
        // MARK: - Types

        private struct Day: Identifiable {
            let id: Date
            var entries: [ContextEntry]
        }

        private enum Content {
            case sessions([ContextEpisode])
            case entries([Day])

            var isEmpty: Bool {
                switch self {
                case .sessions(let episodes): episodes.isEmpty
                case .entries(let days): days.isEmpty
                }
            }
        }

        /// What to scroll to once it is there.
        private enum Destination: Equatable {
            /// An episode picked in the menu bar, which goes to the top.
            case episode(ContextEpisode.ID)
            /// An entry of the episode opened here, which only has to be in sight.
            case entry(ContextEntry.ID)
        }

        private struct Request: Equatable {
            var query = "" { didSet { pages = 1 } }
            var filter = OrbitActivityFilter.sessions { didSet { pages = 1 } }
            var day = Calendar.current.startOfDay(for: Date()) { didSet { pages = 1 } }
            var pages = 1
            var context: MemoryAccessContext
            var revision = 0
        }

        private struct StatsRequest: Equatable {
            let isPrivate: Bool
            let revision: Int
        }

        // MARK: - Static Variables

        /// How many entries are read at once.
        private static let batch = 200

        private static let timeFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.dateStyle = .none
            formatter.timeStyle = .short
            return formatter
        }()

        // MARK: - Variables

        let watcher: OhmMenuBarWatcher
        @State private var request: Request
        /// Nil until the history was read once.
        @State private var content: Content?
        @State private var readRevision = 0
        @State private var hasEarlier = false
        @State private var stats = ContextHistoryStats()
        @State private var openEpisode: ContextEpisode.ID?
        @State private var openEntries: Set<ContextEntry.ID> = []
        @State private var destination: Destination?
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.dismiss) private var dismiss

        /// A search finds entries, so it goes over everything in place of the sessions.
        private var shownFilter: Binding<OrbitActivityFilter> {
            Binding {
                request.filter == .sessions && !request.query.isEmpty ? .everything : request.filter
            } set: {
                request.filter = $0
            }
        }

        private var motion: Animation? { OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion) }

        private var emptyMessage: LocalizedStringResource? {
            if watcher.accessContext.isPrivateSpace { return "The history stays closed in a Private Space." }
            guard content?.isEmpty == true else { return nil }
            if !request.query.isEmpty { return "No Results" }
            return stats.entryCount == 0 ? "Nothing Recorded Yet" : "Nothing Recorded"
        }

        // MARK: - Initializers

        init(watcher: OhmMenuBarWatcher) {
            self.watcher = watcher
            _request = State(initialValue: Request(context: watcher.accessContext))
        }

        // MARK: - Body

        var body: some View {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("History").font(.headline)
                    Spacer()
                    ActivityClearMenu(watcher: watcher).disabled(stats.entryCount == 0)
                    if watcher.canAskHistory {
                        Button("Ask About Your History", systemImage: "sparkles") { ask() }
                    }
                }
                .controlSize(.small)
                OrbitSettingsSearchField(
                    text: $request.query, accessibilityLabel: String(localized: "Search your history"))
                HStack(spacing: 8) {
                    OrbitActivityDayPicker(selection: $request.day, retention: watcher.preferences.retentionPeriod)
                        // A search goes over every day.
                        .disabled(!request.query.isEmpty)
                    OrbitActivityFilterBar(selection: shownFilter)
                }
                list
                Text(verbatim: stats.entryCount > 0 ? stats.summary : " ")
                    .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            }
            .task(id: request) { await load() }
            .task(id: StatsRequest(isPrivate: request.context.isPrivateSpace, revision: request.revision)) {
                await loadStats()
            }
            .onChange(of: watcher.accessContext) { request.context = $1 }
            .onChange(of: watcher.episodeToShow, initial: true) { if let episode = $1 { go(to: episode) } }
            .onReceive(
                NotificationCenter.default.publisher(for: ActivityWatcherPreferences.historyDidChangeNotification)
            ) { _ in request.revision &+= 1 }
        }

        private var list: some View {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                        switch content {
                        case .sessions(let episodes): sessions(episodes)
                        case .entries(let days): entries(days)
                        case nil: EmptyView()
                        }
                        if hasEarlier {
                            Button("Show Earlier") { request.pages += 1 }
                                .buttonStyle(.link)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                        }
                    }
                }
                .task(id: destination) {
                    // The rows an episode opens are there to scroll to only after this update.
                    guard let destination, (try? await Task.sleep(for: .milliseconds(50))) != nil else { return }
                    switch destination {
                    case .episode(let id): proxy.scrollTo(id, anchor: .top)
                    case .entry(let id): withAnimation(motion) { proxy.scrollTo(id) }
                    }
                    self.destination = nil
                }
            }
            .orbitSettingsList(empty: emptyMessage)
        }

        private func sessions(_ episodes: [ContextEpisode]) -> some View {
            ForEach(episodes) { episode in
                let isOpen = episode.id == openEpisode
                let isLast = episode.id == episodes.last?.id
                ContextEpisodeRow(
                    watcher: watcher, episode: episode, isFirst: episode.id == episodes.first?.id,
                    isLast: isLast, isExpanded: isOpen, ask: { ask(about: episode) }
                ) {
                    withAnimation(motion) { openEpisode = isOpen ? nil : episode.id }
                    if !isOpen { destination = episode.entries.prefix(2).last.map { .entry($0.id) } }
                }
                .equatable()
                .id(episode.id)
                if isOpen {
                    ForEach(episode.entries) { entry in
                        row(for: entry, at: episode.date(of: entry))
                            .id(entry.id)
                            .padding(.leading, ContextEpisodeRow.textInset - 12)
                            .background(alignment: .leading) { if !isLast { ContextEpisodeRow.line } }
                    }
                    .transition(.opacity)
                }
            }
        }

        private func entries(_ days: [Day]) -> some View {
            ForEach(days) { day in
                Section {
                    ForEach(day.entries) { entry in
                        row(for: entry, at: entry.lastSeenAt)
                        Divider().padding(.leading, 44)
                    }
                } header: {
                    // The picker names the day of every list but a search's.
                    if !request.query.isEmpty {
                        Text(verbatim: OrbitActivityDayPicker.title(of: day.id))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(.bar)
                            .overlay(alignment: .bottom) { Divider() }
                    }
                }
            }
        }

        private func row(for entry: ContextEntry, at date: Date) -> some View {
            OrbitActivityRow(
                watcher: watcher, entry: entry, timeLabel: Self.timeFormatter.string(from: date),
                isExpanded: openEntries.contains(entry.id),
                toggle: { openEntries.formSymmetricDifference([entry.id]) }
            )
            .equatable()
        }

        // MARK: - Actions - Navigation

        private func go(to episode: ContextEpisode) {
            request.query = ""
            request.filter = .sessions
            request.day = Calendar.current.startOfDay(for: episode.start)
            request.revision &+= 1
        }

        private func ask(about episode: ContextEpisode? = nil) {
            dismiss()
            watcher.askHistory(about: episode)
        }

        // MARK: - Actions - Data

        private func load() async {
            let request = request
            if content != nil, request.revision != readRevision {
                try? await Task.sleep(for: ContextAwarenessPopoverView.changeDelay)
            } else if !request.query.isEmpty {
                try? await Task.sleep(for: .milliseconds(150))
            }
            guard !Task.isCancelled, let day = Calendar.current.dateInterval(of: .day, for: request.day) else { return }
            let isSearch = !request.query.isEmpty
            let limit = request.pages * request.filter.pageSize
            var entries: [ContextEntry] = []
            var isCut = false
            if isSearch {
                entries = await watcher.entries(matching: request.query, kinds: request.filter.kinds, limit: limit)
            } else {
                repeat {
                    let found = await watcher.entries(
                        kinds: request.filter.kinds, limit: Self.batch, since: day.start,
                        before: entries.last?.lastSeenAt ?? day.end)
                    entries += found
                    isCut = found.count == Self.batch
                } while isCut && entries.count < limit && !Task.isCancelled
            }
            var next = Content.entries(Self.days(of: entries))
            if !isSearch, request.filter == .sessions {
                var episodes = await ContextEpisode.makeInBackground(from: entries, day: day)
                // The earliest may have begun before the entries read here.
                if isCut, episodes.count > 1 { episodes.removeLast() }
                next = .sessions(episodes)
            }
            guard !Task.isCancelled else { return }
            (content, hasEarlier, readRevision) = (next, isCut, request.revision)
            arrive()
        }

        /// Opens the episode picked in the menu bar, or the one it is a part of here, where the whole day is read.
        private func arrive() {
            guard let wanted = watcher.episodeToShow, case .sessions(let episodes) = content else { return }
            watcher.episodeToShow = nil
            let match =
                episodes.first { $0.id == wanted.id }
                ?? episodes.first { $0.start <= wanted.end && wanted.end <= $0.end }
            openEpisode = match?.id
            destination = match.map { .episode($0.id) }
        }

        private func loadStats() async {
            if stats.entryCount > 0 { try? await Task.sleep(for: ContextAwarenessPopoverView.changeDelay) }
            guard !Task.isCancelled else { return }
            let current = request.context.isPrivateSpace ? ContextHistoryStats() : await watcher.stats()
            if !Task.isCancelled { stats = current }
        }

        private static func days(of entries: [ContextEntry]) -> [Day] {
            entries.reduce(into: []) { days, entry in
                let day = Calendar.current.startOfDay(for: entry.lastSeenAt)
                if days.last?.id == day {
                    days[days.count - 1].entries.append(entry)
                } else {
                    days.append(Day(id: day, entries: [entry]))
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
                OrbitActivityOpenButton(entry: entry)
                if entry.isDictation || entry.kind == .meetingAudio {
                    OhmVoiceEntryActions(watcher: watcher, entry: entry)
                }
                Divider()
                if subject.host != nil { ActivityExcludeButton(watcher: watcher, subject: subject) }
                ActivityExcludeButton(watcher: watcher, subject: ActivitySubject(app: subject.app))
                Divider()
                Button("Forget", systemImage: "trash", role: .destructive) { Task { await watcher.forget(entry) } }
            }
            .labelStyle(.titleAndIcon)
        }
    }

    /// Opens the page an entry is of in Ohm, when it is of one.
    private struct OrbitActivityOpenButton: View {
        let entry: ContextEntry

        var body: some View {
            if let address = entry.webAddress {
                Button("Open", systemImage: "arrow.up.right.square") { OrbitSettingsPlatform.openInOhm(address) }
            }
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
                    OrbitActivityOpenButton(entry: entry)
                    ActivityExcludeButton(watcher: watcher, subject: ActivitySubject(entry))
                    Button("Forget", systemImage: "trash") { Task { await watcher.forget(entry) } }
                }
                .controlSize(.small).lineLimit(1)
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
    struct OrbitActivityAppPicker: View {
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

    // MARK: - Sources & Permissions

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
            }
        }

        private var permissions: some View {
            VStack(alignment: .leading, spacing: 8) {
                OrbitActivityPermissionRow(.accessibility, isAllowed: watcher.hasAccessibility, watcher: watcher)
                OrbitActivityPermissionRow(.screenRecording, isAllowed: watcher.hasScreenRecording, watcher: watcher)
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

    /// One thing macOS has to allow, and the way to allow it.
    struct OrbitActivityPermissionRow: View {
        // MARK: - Variables

        let title: String
        let isAllowed: Bool
        let canAsk: Bool
        let allow: () -> Void

        // MARK: - Initializers

        init(_ title: String, isAllowed: Bool, canAsk: Bool, allow: @escaping () -> Void) {
            (self.title, self.isAllowed, self.canAsk, self.allow) = (title, isAllowed, canAsk, allow)
        }

        init(_ permission: BrowserPermissionGuide.Permission, isAllowed: Bool, watcher: OhmMenuBarWatcher) {
            self.init(permission.title, isAllowed: isAllowed, canAsk: false) {
                watcher.openSystemSettings(for: permission)
            }
        }

        // MARK: - Body

        var body: some View {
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
    }
#endif
