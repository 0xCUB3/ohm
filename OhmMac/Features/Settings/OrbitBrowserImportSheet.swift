import AppKit
import SwiftUI

/// Picks an installed macOS browser and profile, reads it through the core, and imports its Spaces.
struct OrbitBrowserImportSheet: View {
    // MARK: - Types

    private enum Phase: Equatable {
        case loading
        case empty
        case ready
        case importing
        case completed(ImportSummary)
    }

    private struct ImportSummary: Equatable {
        let tabCount: Int
        let savedCount: Int
        let folderCount: Int
        let spaceCount: Int
        let sourceTitle: String
    }

    // MARK: - Static Variables

    private static let agenticSourceNames: Set<String> = ["aside", "dia", "comet"]

    // MARK: - Variables

    let browser: BrowserStore
    var onImported: ((_ tabCount: Int, _ spaceCount: Int, _ sourceTitle: String) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: Phase = .loading
    @State private var sources: [ImportSource] = []
    @State private var selectedSource: ImportSource?
    @State private var profiles: [InstalledImportProfile] = []
    @State private var profilesBySource: [Int: [InstalledImportProfile]] = [:]
    @State private var selectedProfileID: String?
    @State private var isLoadingProfiles = false
    @State private var needsFullDiskAccess = false
    @State private var failure: String?
    /// The Web Store extensions the selected profile offers, each once.
    @State private var foundExtensions: [ImportExtension] = []
    @State private var includesExtensions = true
    @State private var extensionImport: BrowserExtensionImport?

    /// What Import reads as the sheet stands.
    private var selectedImport: ReadInstalledImport? {
        guard let selectedSource, let selectedProfile else { return nil }
        return ReadInstalledImport(source: selectedSource, profileID: selectedProfile.id)
    }

    /// Whether an engine here runs extensions, which WebKit does from macOS 15.4.
    private var runsExtensions: Bool {
        browser.core.engines.macExtensions?.places.isEmpty == false
    }

    private var selectedProfile: InstalledImportProfile? {
        profiles.first { $0.id == selectedProfileID }
    }

    private var canImport: Bool {
        phase == .ready && !isLoadingProfiles && selectedSource != nil && selectedProfile != nil
    }

    /// Whether nothing is left to do here but close the sheet.
    private var isOver: Bool {
        switch phase {
        case .empty, .completed: true
        case .loading, .ready, .importing: false
        }
    }

    // MARK: - Body

    var body: some View {
        OrbitSettingsSheet(height: nil, closesOnReturn: isOver) {
            VStack(alignment: .leading, spacing: 12) {
                switch phase {
                case .completed(let summary):
                    completionView(summary)
                        .transition(OhmMotion.inPlaceTransition)
                default:
                    selectionView
                }
                if needsFullDiskAccess {
                    fullDiskAccessNotice
                } else {
                    OrbitSettingsCaption(failure: failure)
                }
            }
            .animation(OhmMotion.resolved(OhmMotion.micro, reduceMotion: reduceMotion), value: phase)
        } actions: {
            if case .completed = phase {
                EmptyView()
            } else {
                if canImport {
                    Button("Import", action: startImport)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Import", action: startImport)
                        .buttonStyle(.bordered)
                        .disabled(true)
                }
                if phase == .loading || phase == .importing || isLoadingProfiles {
                    ProgressView().controlSize(.small)
                }
            }
        }
        .task { await loadSources() }
        .task(id: selectedImport) { await findExtensions() }
        .onDisappear { extensionImport?.reportsByNotice = true }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            recheckIfNeeded()
        }
    }

    private var fullDiskAccessNotice: some View {
        VStack(alignment: .leading, spacing: 8) {
            OrbitSettingsCaption(
                Text(
                    "macOS requires Full Disk Access to read this browser’s data. Turn on Ohm in System Settings > Privacy & Security > Full Disk Access, then return here."
                ),
                isError: true
            )
            Button("Open Full Disk Access Settings", action: openFullDiskAccessSettings)
                .controlSize(.small)
        }
    }

    private var selectionView: some View {
        VStack(alignment: .leading, spacing: 12) {
            List(selection: Binding(get: { selectedSource?.tag }, set: selectSource(tag:))) {
                ForEach(sources, id: \.tag) { source in
                    sourceRow(source)
                        .tag(source.tag)
                        .padding(.vertical, 3)
                }
            }
            .orbitSettingsList(empty: emptyMessage)
            .frame(height: 240)

            if profiles.count > 1 {
                OrbitSettingsRow("Profile") {
                    Picker("Profile", selection: $selectedProfileID) {
                        ForEach(profiles, id: \.id) { profile in
                            Text(verbatim: profile.name).tag(Optional(profile.id))
                        }
                    }
                    .labelsHidden()
                    .orbitSettingsPopUpWidth(220)
                }
                .disabled(phase == .importing)
            } else if let selectedSource, let profile = selectedProfile, phase == .ready {
                OrbitSettingsCaption(
                    Text("Ready to import \(profile.name) from \(selectedSource.title) in one click.")
                )
            }

            if !foundExtensions.isEmpty {
                Toggle("Extensions (\(foundExtensions.count))", isOn: $includesExtensions)
                    .toggleStyle(.checkbox)
                    .help(Text(verbatim: foundExtensions.map(\.name).formatted(.list(type: .and))))
                    .disabled(phase == .importing)
            }
        }
    }

    private func sourceRow(_ source: ImportSource) -> some View {
        let cachedProfiles = profilesBySource[source.tag]
        let singleProfile = cachedProfiles?.count == 1 ? cachedProfiles?.first : nil
        return HStack(spacing: 8) {
            Image(systemName: source.symbol)
                .foregroundStyle(.secondary)
                .frame(width: 18)
            Text(verbatim: source.title)
            if Self.isAgentic(source) {
                OrbitAgenticBrowserBadge()
            }
            Spacer(minLength: 8)
            if source.suppliesPasswords {
                Image(systemName: "key.horizontal")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("Includes passwords")
                    .accessibilityLabel("Includes passwords")
            }
            if let singleProfile, phase == .ready {
                Button("Import") {
                    selectedSource = source
                    profiles = [singleProfile]
                    selectedProfileID = singleProfile.id
                    startImport()
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            } else if let count = cachedProfiles?.count, count > 1 {
                Text("\(count) profiles")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func completionView(_ summary: ImportSummary) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title2)
                .foregroundStyle(OhmStatusTone.success.color)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: Self.completionTitle(for: summary))
                    .font(.headline)
                if let detail = Self.completionDetail(for: summary) {
                    Text(verbatim: detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if let extensionImport {
                    Text(verbatim: extensionImport.status)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
        }
        .padding(.vertical, 24)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
    }

    private var emptyMessage: LocalizedStringResource? {
        switch phase {
        case .loading: "Finding browsers…"
        case .empty: "No other browsers found"
        case .ready, .importing, .completed: nil
        }
    }

    // MARK: - Actions - Loading

    private func loadSources() async {
        phase = .loading
        failure = nil
        needsFullDiskAccess = false
        let core = browser.core
        let outcome = await Task.detached(priority: .userInitiated) {
            Result { try core.query(InstalledImportSources()) }
        }.value
        switch outcome {
        case .success(let found):
            sources = found
            guard let first = found.first else {
                selectedSource = nil
                profiles = []
                profilesBySource = [:]
                selectedProfileID = nil
                phase = .empty
                return
            }
            selectedSource = first
            phase = .ready
            await loadProfiles(for: first)
            await preloadRemainingProfiles(for: found.filter { $0.tag != first.tag })
        case .failure(let error):
            sources = []
            selectedSource = nil
            profiles = []
            profilesBySource = [:]
            selectedProfileID = nil
            phase = .empty
            applyFailure(error, source: nil)
        }
    }

    private func selectSource(tag: Int?) {
        guard phase != .importing else { return }
        let next = tag.flatMap { id in sources.first { $0.tag == id } }
        guard next != selectedSource else { return }
        selectedSource = next
        failure = nil
        needsFullDiskAccess = false
        guard let next else {
            isLoadingProfiles = false
            profiles = []
            selectedProfileID = nil
            return
        }
        if let cached = profilesBySource[next.tag] {
            isLoadingProfiles = false
            profiles = cached
            selectedProfileID = cached.first?.id
            if cached.isEmpty {
                applyEmptyProfiles(for: next)
            }
            return
        }
        profiles = []
        selectedProfileID = nil
        Task { await loadProfiles(for: next) }
    }

    private func loadProfiles(for source: ImportSource) async {
        isLoadingProfiles = true
        failure = nil
        needsFullDiskAccess = false
        let core = browser.core
        let outcome = await Task.detached(priority: .userInitiated) {
            Result { try core.query(InstalledImportProfiles(source: source)) }
        }.value
        guard selectedSource == source else { return }
        isLoadingProfiles = false
        switch outcome {
        case .success(let found):
            profilesBySource[source.tag] = found
            profiles = found
            selectedProfileID = found.first?.id
            if found.isEmpty {
                applyEmptyProfiles(for: source)
            }
        case .failure(let error):
            profiles = []
            selectedProfileID = nil
            applyFailure(error, source: source)
        }
    }

    private func recheckIfNeeded() {
        guard needsFullDiskAccess, phase != .importing else { return }
        if case .completed = phase { return }
        if let source = selectedSource {
            Task { await loadProfiles(for: source) }
        } else {
            Task { await loadSources() }
        }
    }

    private func openFullDiskAccessSettings() {
        guard let url = BrowserSystemSettingsPage.fullDiskAccess else { return }
        NSWorkspace.shared.open(url)
    }

    private func applyEmptyProfiles(for source: ImportSource) {
        if source == .safari {
            needsFullDiskAccess = true
            failure = nil
        } else {
            failure = String(localized: "No readable profiles found for \(source.title).")
        }
    }

    private func applyFailure(_ error: any Error, source: ImportSource?) {
        if Self.needsFullDiskAccess(for: source, error: error) {
            needsFullDiskAccess = true
            failure = nil
        } else {
            needsFullDiskAccess = false
            failure = Self.errorMessage(error)
        }
    }

    private func preloadRemainingProfiles(for remaining: [ImportSource]) async {
        guard !remaining.isEmpty else { return }
        let core = browser.core
        let loaded = await Task.detached(priority: .utility) {
            var map: [Int: [InstalledImportProfile]] = [:]
            for source in remaining {
                if let found = try? core.query(InstalledImportProfiles(source: source)) {
                    map[source.tag] = found
                }
            }
            return map
        }.value
        guard !Task.isCancelled else { return }
        for (tag, found) in loaded where profilesBySource[tag] == nil {
            profilesBySource[tag] = found
        }
    }

    /// Finds the extensions the selected profile offers. A profile that can't
    /// be read offers none here, and Import says why.
    private func findExtensions() async {
        foundExtensions = []
        guard runsExtensions, let query = selectedImport else { return }
        let core = browser.core
        let found = await Task.detached(priority: .utility) {
            (try? core.query(query))?.extensionInstalls.map(\.offer) ?? []
        }.value
        guard !Task.isCancelled else { return }
        foundExtensions = found
    }

    // MARK: - Actions - Importing

    private func startImport() {
        guard canImport, let source = selectedSource, let profile = selectedProfile else { return }
        phase = .importing
        failure = nil
        let core = browser.core
        let workspaceID = browser.family.workspaceID
        let windowID = browser.windowID
        let addsExtensions = runsExtensions && includesExtensions
        Task {
            let read = await Task.detached(priority: .userInitiated) {
                Result { try core.query(ReadInstalledImport(source: source, profileID: profile.id)) }
            }.value
            switch read {
            case .failure(let error):
                applyFailure(error, source: source)
                phase = .ready
            case .success(let imported):
                do {
                    let changes = try core.send(
                        ImportSpaces(
                            workspaceID: workspaceID,
                            windowID: windowID,
                            spaces: imported.spaces.map(\.seed)
                        )
                    )
                    let reportedTabs = changes.compactMap(\.tabsImported).reduce(0) { $0 + $1.tabs.count }
                    let tabCount =
                        reportedTabs > 0 ? reportedTabs : imported.spaces.reduce(0) { $0 + $1.tabs.count }
                    let savedCount = imported.spaces.reduce(0) { sum, space in
                        sum + space.tabs.count { $0.placement.isDurable || $0.savedURL != nil }
                    }
                    let folderCount = imported.spaces.reduce(0) { $0 + $1.folders.count }
                    let summary = ImportSummary(
                        tabCount: tabCount,
                        savedCount: savedCount,
                        folderCount: folderCount,
                        spaceCount: imported.spaces.count,
                        sourceTitle: source.title
                    )
                    if addsExtensions, !imported.extensions.isEmpty {
                        let extensions = BrowserExtensionImport(imported.extensionInstalls, core: core)
                        extensionImport = extensions
                        Task { await extensions.run() }
                    }
                    phase = .completed(summary)
                    onImported?(summary.tabCount, summary.spaceCount, summary.sourceTitle)
                } catch {
                    failure = Self.errorMessage(error)
                    phase = .ready
                }
            }
        }
    }

    private static func isAgentic(_ source: ImportSource) -> Bool {
        agenticSourceNames.contains(source.name)
    }

    private static func completionTitle(for summary: ImportSummary) -> String {
        if summary.spaceCount > 1 {
            return summary.tabCount == 1
                ? String(localized: "Imported 1 tab in \(summary.spaceCount) Spaces from \(summary.sourceTitle)")
                : String(
                    localized:
                        "Imported \(summary.tabCount) tabs in \(summary.spaceCount) Spaces from \(summary.sourceTitle)"
                )
        }
        return summary.tabCount == 1
            ? String(localized: "Imported 1 tab from \(summary.sourceTitle)")
            : String(localized: "Imported \(summary.tabCount) tabs from \(summary.sourceTitle)")
    }

    private static func completionDetail(for summary: ImportSummary) -> String? {
        var parts: [String] = []
        if summary.savedCount > 0 {
            parts.append(
                summary.savedCount == 1
                    ? String(localized: "1 saved bookmark or pinned tab")
                    : String(localized: "\(summary.savedCount) saved bookmarks and pinned tabs")
            )
        }
        if summary.folderCount > 0 {
            parts.append(
                summary.folderCount == 1
                    ? String(localized: "1 folder")
                    : String(localized: "\(summary.folderCount) folders")
            )
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func needsFullDiskAccess(for source: ImportSource?, error: any Error) -> Bool {
        if isPermissionDenied(error) { return true }
        if source == .safari, case .fileUnreadable? = error as? Rejection { return true }
        return false
    }

    private static func isPermissionDenied(_ error: any Error) -> Bool {
        var current: NSError? = error as NSError
        var depth = 0
        while let nsError = current, depth < 8 {
            if nsError.domain == NSCocoaErrorDomain && nsError.code == CocoaError.fileReadNoPermission.rawValue {
                return true
            }
            if nsError.domain == NSPOSIXErrorDomain && (nsError.code == Int(EPERM) || nsError.code == Int(EACCES)) {
                return true
            }
            current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return false
    }

    private static func errorMessage(_ error: any Error) -> String {
        (error as? Rejection)?.explanation ?? error.localizedDescription
    }
}

/// Adds the extensions an import brought to its new Spaces, one at a time, after
/// the Spaces are in. It goes on once the sheet closes, and one the Web Store no
/// longer serves leaves the others to go.
@Observable
@MainActor
private final class BrowserExtensionImport {
    // MARK: - Types

    /// One extension and the Spaces it goes to.
    struct Install {
        let offer: ImportExtension
        var spaceIDs: [UUID]
    }

    // MARK: - Static Variables

    private static let checkInterval = Duration.milliseconds(250)
    /// The most extensions the outcome names before it only counts them.
    private static let maximumNamedFailures = 3

    // MARK: - Variables

    /// Whether the sheet is gone, so a notice says how the import ended.
    @ObservationIgnored var reportsByNotice = false
    @ObservationIgnored private let installs: [Install]
    @ObservationIgnored private let core: OhmKernel
    private var addedCount = 0
    private var failedNames: [String] = []

    private var endedCount: Int { addedCount + failedNames.count }

    /// How the import stands: how far it is, then what it added and what it couldn't.
    var status: String {
        guard endedCount == installs.count else {
            return String(localized: "Adding extension \(endedCount + 1) of \(installs.count)…")
        }
        var parts: [String] = []
        if addedCount > 0 {
            parts.append(
                addedCount == 1
                    ? String(localized: "Added 1 extension")
                    : String(localized: "Added \(addedCount) extensions")
            )
        }
        if !failedNames.isEmpty {
            parts.append(
                failedNames.count > Self.maximumNamedFailures
                    ? String(localized: "Couldn’t add \(failedNames.count) extensions")
                    : String(localized: "Couldn’t add \(failedNames.formatted(.list(type: .and)))")
            )
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Initializers

    init(_ installs: [Install], core: OhmKernel) {
        self.installs = installs
        self.core = core
    }

    // MARK: - Actions - Installing

    func run() async {
        for install in installs {
            if await adds(install) {
                addedCount += 1
            } else {
                failedNames.append(install.offer.name)
            }
        }
        guard reportsByNotice else { return }
        BrowserNoticeCenter.shared.post(BrowserNotice(message: status, systemImage: "puzzlepiece.extension"))
    }

    /// Installs one extension in each of its Spaces and answers whether it went in.
    /// Choosing it for the import was the person's consent, so the core doesn't ask again.
    private func adds(_ install: Install) async -> Bool {
        guard let first = install.spaceIDs.first else { return false }
        let installID = UUID()
        let intent = InstallExtension(
            installID: installID, spaceID: first, extensionID: install.offer.extensionID,
            copySpaceIDs: Array(install.spaceIDs.dropFirst()), preApproved: true)
        guard (try? core.send(intent)) != nil else { return false }
        while let state = core.state.extensionInstalls[installID] {
            if state.stage.hasEnded { return state.stage.hasInstalled }
            try? await Task.sleep(for: Self.checkInterval)
        }
        return false
    }
}

extension ImportedSpaces {
    /// Each extension the Spaces offer, once, in the order they first offer it,
    /// with every Space it goes to.
    fileprivate var extensionInstalls: [BrowserExtensionImport.Install] {
        var installs: [BrowserExtensionImport.Install] = []
        var places: [String: Int] = [:]
        for space in extensions {
            for offer in space.extensions {
                if let place = places[offer.extensionID] {
                    installs[place].spaceIDs.append(space.spaceID)
                } else {
                    places[offer.extensionID] = installs.count
                    installs.append(BrowserExtensionImport.Install(offer: offer, spaceIDs: [space.spaceID]))
                }
            }
        }
        return installs
    }
}

private struct OrbitAgenticBrowserBadge: View {
    // MARK: - Static Variables

    private static let sky = color(for: Tincture.ohmSky.color)
    private static let dusk = color(for: Tincture.ohmDusk.color)

    // MARK: - Variables

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.backgroundProminence) private var backgroundProminence

    var body: some View {
        let isProminent = backgroundProminence == .increased
        let isDark = colorScheme == .dark
        let ink: Color = isProminent ? .primary : (isDark ? Self.sky : Self.dusk)
        let fill: Color = isProminent ? .white.opacity(0.18) : Self.sky.opacity(isDark ? 0.16 : 0.14)
        let border: Color = isProminent ? .white.opacity(0.32) : ink.opacity(isDark ? 0.36 : 0.24)
        Text("AI Browser")
            .font(.caption2.weight(.medium))
            .foregroundStyle(ink)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(fill, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(border, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
    }

    // MARK: - Actions - Color

    private static func color(for brand: BrandColor) -> Color {
        Color(.sRGB, red: brand.red, green: brand.green, blue: brand.blue, opacity: brand.alpha)
    }
}
