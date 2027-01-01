import Dispatch
import Foundation
import OhmCore

/// The app's one memory pressure source. Each squeeze first releases what
/// each page host keeps, and on critical pressure the decoded favicons,
/// then tells the core once to unload eligible background tabs. Ohm's memory,
/// when the person has used it, closes its index and drops its caches too.
@MainActor
final class BrowserMemoryPressureMonitor {
    // MARK: - Static Variables

    private static let pressureRecoveryInterval: TimeInterval = 30

    // MARK: - Variables

    /// Ohm's intelligence when it exists; reading it never makes it.
    var ohmIntelligence: (@MainActor () -> OhmIntelligence?)?
    /// Extra host-side cleanup that runs even when Ask was never activated (for example, CLI kept tabs).
    var onRelieve: (@MainActor (MemoryPressureLevel) -> Void)?

    private weak var core: OhmKernel?
    /// Every page owner alive now, in every window and browsing mode.
    private let owners: @MainActor () -> [any BrowserPageOwner]
    private var source: (any DispatchSourceMemoryPressure)?
    private var coalescer = BrowserMemoryPressureCoalescer()
    private var lastPressure: DeviceMemoryPressure = .normal
    private var lastPressureAt: Date?

    // MARK: - Initializers

    init(core: OhmKernel, owners: @escaping @MainActor () -> [any BrowserPageOwner]) {
        self.core = core
        self.owners = owners
    }

    // MARK: - Actions - Monitoring

    /// Returns the host's recent memory pressure level, recovering to `.normal` after `pressureRecoveryInterval`.
    func currentMemoryPressure(at time: Date = .now) -> DeviceMemoryPressure {
        guard let lastPressureAt, time.timeIntervalSince(lastPressureAt) < Self.pressureRecoveryInterval else {
            return .normal
        }
        return lastPressure
    }

    /// Starts following the system's memory pressure.
    func start() {
        guard source == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.normal, .warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            // `dispatch_source_get_data` is only defined while this handler is
            // running: read after a hop it answers zero, and critical pressure
            // would forever look like a warning. The source runs on the main
            // queue, so the event is captured and handled without one.
            MainActor.assumeIsolated {
                guard let self, let source = self.source else { return }
                self.handle(source.data)
            }
        }
        self.source = source
        source.resume()
    }

    /// Handles one kernel pressure event, captured inside the source's own
    /// handler.
    func handle(_ event: DispatchSource.MemoryPressureEvent, at time: Date = .now) {
        if event.contains(.critical) {
            relieve(.critical, at: time)
        } else if event.contains(.warning) {
            relieve(.warning, at: time)
        } else if event.contains(.normal) {
            lastPressure = .normal
            lastPressureAt = nil
        }
    }

    /// Relieves one squeeze at `level`, once however many signals it sends:
    /// the kernel's source and, on iOS, the memory warning every scene hears.
    func relieve(_ level: MemoryPressureLevel, at time: Date = .now) {
        let reported: DeviceMemoryPressure = level == .critical ? .critical : .warning
        if lastPressure != .critical || reported == .critical
            || time.timeIntervalSince(lastPressureAt ?? .distantPast) >= Self.pressureRecoveryInterval
        {
            lastPressure = reported
        }
        lastPressureAt = time
        guard coalescer.shouldHandle(level, at: time) else { return }
        // Normal Mac windows share a host. Each owner already accounts for
        // every window presenting that host's pages.
        var relieved = Set<ObjectIdentifier>()
        for owner in owners() where relieved.insert(ObjectIdentifier(owner.host)).inserted {
            owner.relieveMemoryPressure(level)
        }
        OrbitAskVisualPool.relieveMemoryPressureIfLoaded(level)
        if level == .critical {
            OrbitFaviconCache.relieveMemoryPressureIfLoaded()
            Task {
                await BrowserFaviconFallbackLoader.relieveMemoryPressureIfLoaded()
                await BrowserSiteIconStore.relieveMemoryPressureIfLoaded()
            }
        }
        onRelieve?(level)
        if let intelligence = ohmIntelligence?() { Task { await intelligence.relieveMemoryPressure() } }
        let changes = (try? core?.send(ReportMemoryPressure(level: level))) ?? []
        let unloaded = changes.compactMap(\.pageUnloaded).map(\.tabID)
        DiagnosticLog.pages.notice(
            "Memory pressure \(level.name) unloads the pages of tabs \(unloaded.map(\.uuidString))")
    }

    deinit {
        source?.cancel()
    }
}
