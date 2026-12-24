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
                Toggle("Keep a local activity timeline", isOn: enabledBinding)
            }
            .orbitSettingsGroup()

            Toggle("Show in menu bar", isOn: menuBarBinding)
                .padding(.leading, OrbitSettingsMetrics.checkboxIndent)

            Toggle("Read visible text on screen", isOn: screenTextBinding)
                .disabled(!preferences.isEnabled)
                .padding(.leading, OrbitSettingsMetrics.checkboxIndent)

            OrbitSettingsCaption(
                Text(
                    "Stored locally with secrets scrubbed. Password managers, Private Spaces, Locked Spaces, and secure input are never captured."
                ),
                underCheckbox: true
            )

            OrbitSettingsPopUp("Keep activity for", selection: retentionBinding, width: 180) {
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
                    excludedApps: Binding(
                        get: { preferences.excludedApps },
                        set: { update { $0.excludedApps = $1 }($0) }
                    ),
                    excludedDomains: Binding(
                        get: { preferences.excludedDomains },
                        set: { update { $0.excludedDomains = $1 }($0) }
                    )
                )
            }
            .confirmationDialog(
                "Clear Activity History?",
                isPresented: $showsClearConfirmation,
                titleVisibility: .visible
            ) {
                Button("Clear History", role: .destructive) {
                    Task {
                        _ = try? await ActivityMemoryStore.shared.clear()
                        NotificationCenter.default.post(
                            name: ActivityWatcherPreferences.historyDidChangeNotification, object: nil)
                        await refreshStats()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This permanently deletes all locally recorded activity observations from this Mac.")
            }
        }

        private var historySummary: String {
            stats.rowCount == 1
                ? String(localized: "1 observation")
                : String(localized: "\(stats.rowCount) observations")
        }

        // MARK: - Actions - Bindings

        private var enabledBinding: Binding<Bool> {
            Binding(
                get: { preferences.isEnabled },
                set: { isOn in
                    preferences.isEnabled = isOn
                    if isOn { preferences.showsMenuBarItem = true }
                    preferences.save()
                }
            )
        }

        private var menuBarBinding: Binding<Bool> {
            Binding(
                get: { preferences.showsMenuBarItem },
                set: { isOn in
                    preferences.showsMenuBarItem = isOn
                    preferences.save()
                }
            )
        }

        private var screenTextBinding: Binding<Bool> {
            Binding(
                get: { preferences.screenTextCaptureEnabled },
                set: { isOn in
                    preferences.screenTextCaptureEnabled = isOn
                    preferences.save()
                }
            )
        }

        private var retentionBinding: Binding<ActivityRetentionPeriod> {
            Binding(
                get: { preferences.retentionPeriod },
                set: { period in
                    preferences.retentionPeriod = period
                    preferences.save()
                }
            )
        }

        private func update<Value>(
            _ apply: @escaping (inout ActivityWatcherPreferences, Value) -> Void
        ) -> (Value) -> Void {
            { value in
                apply(&preferences, value)
                preferences.save()
            }
        }

        // MARK: - Actions - Data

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
                    if !excludedApps.isEmpty {
                        Section("Excluded Apps") {
                            ForEach(excludedApps, id: \.self) { app in
                                HStack {
                                    Text(verbatim: app)
                                    Spacer()
                                    Button("Remove") { removeApp(app) }
                                        .buttonStyle(.link)
                                }
                            }
                        }
                    }
                    if !excludedDomains.isEmpty {
                        Section("Excluded Domains") {
                            ForEach(excludedDomains, id: \.self) { domain in
                                HStack {
                                    Text(verbatim: domain)
                                    Spacer()
                                    Button("Remove") { removeDomain(domain) }
                                        .buttonStyle(.link)
                                }
                            }
                        }
                    }
                }
                .orbitSettingsList(empty: nil)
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
            if !excludedApps.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) {
                excludedApps = (excludedApps + [value]).sorted()
            }
            newEntry = ""
        }

        private func addDomain() {
            guard let domain = ActivityWatcherExclusion.normalizedDomain(trimmedEntry) else { return }
            if !excludedDomains.contains(domain) {
                excludedDomains = (excludedDomains + [domain]).sorted()
            }
            newEntry = ""
        }

        private func removeApp(_ value: String) {
            excludedApps.removeAll { $0 == value }
        }

        private func removeDomain(_ value: String) {
            excludedDomains.removeAll { $0 == value }
        }
    }
#endif
