#if os(macOS)
    import OhmMemory
    import SwiftUI

    /// Opt-in Persistent Activity Watcher controls in Settings › Ask.
    struct OrbitActivityWatcherSettingsRows: View {
        // MARK: - Variables

        @State private var preferences = ActivityWatcherPreferences.load()
        @State private var stats = ActivityStoreStats.empty
        @State private var showsExcludedSheet = false
        @State private var showsClearConfirmation = false

        // MARK: - Body

        var body: some View {
            OrbitSettingsRow("Activity Watcher") {
                Toggle(
                    "Keep a local activity timeline",
                    isOn: binding(\.isEnabled) { if $1 { $0.showsMenuBarItem = true } }
                )
            }
            .orbitSettingsGroup()

            Toggle("Show in menu bar", isOn: binding(\.showsMenuBarItem))
                .padding(.leading, OrbitSettingsMetrics.checkboxIndent)

            Toggle("Read visible text on screen", isOn: binding(\.screenTextCaptureEnabled))
                .disabled(!preferences.isEnabled)
                .padding(.leading, OrbitSettingsMetrics.checkboxIndent)

            OrbitSettingsCaption(
                Text(
                    "Stored locally with secrets scrubbed. Password managers, Private Spaces, Locked Spaces, and secure input are never captured."
                ),
                underCheckbox: true
            )

            OrbitSettingsPopUp("Keep activity for", selection: binding(\.retentionPeriod), width: 180) {
                ForEach(ActivityRetentionPeriod.allCases) { period in
                    Text(verbatim: period.title).tag(period)
                }
            }

            OrbitSettingsRow("Excluded apps") {
                Button("Manage Excluded Apps…") { showsExcludedSheet = true }
            }

            OrbitSettingsRow("Activity history") {
                HStack(spacing: 10) {
                    Button("Clear Activity History…") { showsClearConfirmation = true }
                        .disabled(stats.rowCount == 0)
                    if stats.rowCount > 0 {
                        Text(historySummary)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .task { await refreshStats() }
            .onReceive(NotificationCenter.default.publisher(for: ActivityWatcherPreferences.didChangeNotification)) {
                _ in
                preferences = ActivityWatcherPreferences.load()
            }
            .onReceive(
                NotificationCenter.default.publisher(for: ActivityWatcherPreferences.historyDidChangeNotification)
            ) { _ in
                Task { await refreshStats() }
            }
            .sheet(isPresented: $showsExcludedSheet) {
                OrbitActivityExclusionsSheet(
                    excludedApps: binding(\.excludedApps),
                    excludedDomains: binding(\.excludedDomains)
                )
            }
            .confirmationDialog(
                "Clear Activity History?",
                isPresented: $showsClearConfirmation,
                titleVisibility: .visible
            ) {
                Button("Last 10 Minutes") { clearHistory(since: Date().addingTimeInterval(-10 * 60)) }
                Button("Last Hour") { clearHistory(since: Date().addingTimeInterval(-60 * 60)) }
                Button("Today") { clearHistory(since: Calendar.current.startOfDay(for: Date())) }
                Button("All History", role: .destructive) { clearHistory(since: nil) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This permanently deletes locally recorded activity observations from this Mac.")
            }
        }

        private var historySummary: String {
            stats.rowCount == 1
                ? String(localized: "1 observation")
                : String(localized: "\(stats.rowCount) observations")
        }

        // MARK: - Actions - Bindings

        private func binding<Value>(
            _ keyPath: WritableKeyPath<ActivityWatcherPreferences, Value>,
            onSet: ((inout ActivityWatcherPreferences, Value) -> Void)? = nil
        ) -> Binding<Value> {
            Binding(
                get: { preferences[keyPath: keyPath] },
                set: { value in
                    preferences[keyPath: keyPath] = value
                    onSet?(&preferences, value)
                    preferences.save()
                }
            )
        }

        // MARK: - Actions - Data

        private func clearHistory(since cutoff: Date?) {
            Task {
                if let cutoff {
                    _ = try? await ActivityMemoryStore.shared.clear(since: cutoff)
                } else {
                    _ = try? await ActivityMemoryStore.shared.clear()
                }
                NotificationCenter.default.post(
                    name: ActivityWatcherPreferences.historyDidChangeNotification, object: nil)
                await refreshStats()
            }
        }

        private func refreshStats() async {
            stats = (try? await ActivityMemoryStore.shared.stats()) ?? .empty
        }
    }

    /// Sheet listing always-protected password managers alongside user-excluded apps and domains.
    private struct OrbitActivityExclusionsSheet: View {
        // MARK: - Variables

        @Binding var excludedApps: [String]
        @Binding var excludedDomains: [String]
        @State private var newEntry = ""

        // MARK: - Body

        var body: some View {
            OrbitSettingsSheet {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Excluded Apps & Domains").font(.headline)
                    Text("Activity Watcher never captures these apps or websites.").foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    TextField("App name, bundle ID, or domain", text: $newEntry)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(addEntry)
                    Button("Add App", action: addApp)
                        .disabled(trimmedEntry.isEmpty)
                    Button("Add Domain", action: addDomain)
                        .disabled(ActivityWatcherExclusion.normalizedDomain(trimmedEntry) == nil)
                }
                List {
                    Section("Always Protected") {
                        ForEach(ActivityWatcherExclusion.builtInProtectedLabels, id: \.self) { label in
                            Label(label, systemImage: "lock.fill")
                                .foregroundStyle(.secondary)
                        }
                    }
                    excludedSection("Excluded Apps", items: $excludedApps)
                    excludedSection("Excluded Domains", items: $excludedDomains)
                }
                .orbitSettingsList(empty: nil)
            }
        }

        @ViewBuilder
        private func excludedSection(_ title: LocalizedStringKey, items: Binding<[String]>) -> some View {
            if !items.wrappedValue.isEmpty {
                Section(title) {
                    ForEach(items.wrappedValue, id: \.self) { entry in
                        HStack {
                            Text(verbatim: entry)
                            Spacer()
                            Button("Remove") { items.wrappedValue.removeAll { $0 == entry } }
                                .buttonStyle(.link)
                        }
                    }
                }
            }
        }

        private var trimmedEntry: String {
            newEntry.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // MARK: - Actions - Editing

        private func addEntry() {
            if trimmedEntry.contains("."), !trimmedEntry.contains(" "),
                !trimmedEntry.hasPrefix("com."), !trimmedEntry.hasPrefix("org."), !trimmedEntry.hasPrefix("app.")
            {
                addDomain()
            } else {
                addApp()
            }
        }

        private func addApp() {
            let value = trimmedEntry
            guard !value.isEmpty else { return }
            insertSorted(value, into: &excludedApps, caseInsensitive: true)
            newEntry = ""
        }

        private func addDomain() {
            guard let domain = ActivityWatcherExclusion.normalizedDomain(trimmedEntry) else { return }
            insertSorted(domain, into: &excludedDomains, caseInsensitive: false)
            newEntry = ""
        }

        private func insertSorted(_ value: String, into items: inout [String], caseInsensitive: Bool) {
            let exists = items.contains {
                caseInsensitive ? $0.caseInsensitiveCompare(value) == .orderedSame : $0 == value
            }
            if !exists {
                items = (items + [value]).sorted()
            }
        }
    }
#endif
