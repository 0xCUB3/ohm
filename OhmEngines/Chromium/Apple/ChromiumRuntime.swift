#if OHM_CHROMIUM_HOST
    import AppKit
    import OhmKernelABI

    /// Keeps the core's registration stable while Chromium is unloaded. The
    /// first command that needs Chromium starts its runtime, then attaches the real C++ binding to
    /// the same core handle and delivers the commands in their original order.
    @MainActor
    final class ChromiumRuntime: NativeEngineBinding {
        // MARK: - Variables

        let integration = BrowserEngineRegistration.chromium
        let fingerprint = CoreCodec.engineFingerprint
        let store = ChromiumEngineStore()
        private(set) lazy var engine = ChromiumEngine(runtime: self)
        private var binding: ohm_engine_binding_t?
        private var commands = DeferredEngineCommands()
        private var app: UInt64 = 0
        private var engineID: UInt64 = 0
        private var report: ohm_engine_report_t?
        private var ask: ohm_engine_ask_t?
        private(set) var startRequested = false
        /// Whether Chromium runs, or was asked to start.
        var isStarted: Bool { binding != nil || startRequested }

        var table: ohm_engine_binding_t {
            ohm_engine_binding_t(
                context: Unmanaged.passUnretained(self).toOpaque(),
                attach: attachDeferredChromium, run: runDeferredChromium)
        }

        // MARK: - Actions - Registration

        fileprivate func attach(app: UInt64, engine: UInt64, report: ohm_engine_report_t?, ask: ohm_engine_ask_t?) {
            self.app = app
            engineID = engine
            self.report = report
            self.ask = ask
        }

        func bind(
            host: any OhmMacShell, binding: ohm_engine_binding_t, fingerprint: [UInt8], pages: ohm_engine_pages_t
        ) {
            precondition(self.binding == nil, "Chromium starts once per launch.")
            precondition(fingerprint == self.fingerprint, "Rebuild Chromium against this engine contract.")
            self.binding = binding
            engine.attach(host: host, pages: pages)
            binding.attach?(binding.context, app, engineID, report, ask)
            let queued = commands.bytes
            commands = DeferredEngineCommands()
            for command in queued { run(command) }
            engine.pages.replayStartingRequests()
        }

        // MARK: - Actions - Profiles

        /// The engine's user data folder, which a launch names with
        /// `--user-data-dir` or which is Ohm's own in the home folder.
        private static var profiles: String {
            let named = CommandLine.arguments.last { $0.hasPrefix("--user-data-dir=/") }
                .map { String($0.dropFirst("--user-data-dir=".count)) }
            let home = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()
            return named ?? home + "/Library/Application Support/Ohm/Chromium"
        }

        /// Whether Chromium may keep something on disk for the profile
        /// `profileID`: it has a folder, `Ohm-` and its identity, in the
        /// engine's user data folder, or that folder does not read.
        private static func mayKeep(_ profileID: UUID) -> Bool {
            let root = profiles
            guard FileManager.default.fileExists(atPath: root) else { return false }
            guard let profiles = try? FileManager.default.contentsOfDirectory(atPath: root) else { return true }
            return profiles.contains { $0.caseInsensitiveCompare("Ohm-\(profileID.uuidString)") == .orderedSame }
        }

        /// What can be answered of `command` while Chromium isn't on this Mac.
        /// A profile's data goes with its folder; part of it stays until the
        /// person has Chromium again.
        private func answerWithoutChromium(_ command: EngineCommand) -> (any EngineEvent)? {
            switch command {
            case .eraseProfileData(let erase):
                let folder = Self.profiles + "/Ohm-\(erase.profileID.uuidString)"
                try? FileManager.default.removeItem(atPath: folder)
                return DataErased(
                    erasureID: erase.erasureID, erased: !FileManager.default.fileExists(atPath: folder))
            case .eraseSiteData(let erase): return DataErased(erasureID: erase.erasureID, erased: false)
            case .eraseBrowsingData(let erase): return DataErased(erasureID: erase.erasureID, erased: false)
            case .readSiteData(let read): return SiteDataRead(readingID: read.readingID, sites: [], read: false)
            case .readSiteCookies(let read): return SiteCookiesRead(readingID: read.readingID, cookies: [])
            default: return nil
            }
        }

        /// What Chromium would answer `command` without having run: that it
        /// keeps nothing for a private profile, or for one it has no folder
        /// for. Nil when only a running Chromium can answer.
        private func answerWithoutStarting(_ command: EngineCommand) -> (any EngineEvent)? {
            let keepsNothing: (UUID, Bool) -> Bool = { profileID, ephemeral in
                ephemeral || !Self.mayKeep(profileID)
            }
            switch command {
            case .eraseProfileData(let erase) where keepsNothing(erase.profileID, erase.ephemeral):
                return DataErased(erasureID: erase.erasureID, erased: true)
            case .eraseSiteData(let erase) where keepsNothing(erase.profileID, erase.ephemeral):
                return DataErased(erasureID: erase.erasureID, erased: true)
            case .eraseBrowsingData(let erase) where keepsNothing(erase.profileID, erase.ephemeral):
                return DataErased(erasureID: erase.erasureID, erased: true)
            case .readSiteData(let read) where keepsNothing(read.profileID, read.ephemeral):
                return SiteDataRead(readingID: read.readingID, sites: [], read: true)
            case .readSiteCookies(let read) where keepsNothing(read.profileID, false):
                return SiteCookiesRead(readingID: read.readingID, cookies: [])
            default:
                return nil
            }
        }

        // MARK: - Actions - Runtime

        /// Starts Chromium, once it is on this Mac. A page that finds it
        /// missing asks the person whether to download it.
        func requestStart() {
            guard store.state == .ready else {
                store.arrived = { [weak self] in
                    if self?.engine.hasPages == true { self?.start() }
                }
                return store.update()
            }
            start()
        }

        /// Ends the native launch loop. The launcher then enters Chromium's
        /// normal browser loop, keeping Ohm's application and delegate.
        private func start() {
            guard binding == nil, !startRequested else { return }
            startRequested = true
            store.isRunning = true
            DispatchQueue.main.async {
                NSApp.stop(nil)
                if let event = NSEvent.otherEvent(
                    with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)
                {
                    NSApp.postEvent(event, atStart: false)
                }
            }
        }

        fileprivate func run(_ bytes: [UInt8]) {
            guard let binding else {
                if !startRequested, answersFromDisk(bytes) { return }
                // Closing a private window or listing website data never starts
                // Chromium for a profile it keeps nothing for.
                var reader = WireReader(bytes)
                let command = try? EngineCommand(from: &reader)
                if !startRequested, let command,
                    let answer = answerWithoutStarting(command)
                        ?? (store.state == .ready ? nil : answerWithoutChromium(command))
                {
                    // Cookies the erasure covers must not come back once Chromium starts.
                    for write in commands.removeWrites(erasedBy: command) {
                        tell(SiteCookiesWritten(writingID: write.writingID))
                    }
                    tell(answer)
                    return
                }
                commands.append(bytes, saying: command)
                requestStart()
                return
            }
            bytes.withUnsafeBufferPointer { binding.run?(binding.context, $0.baseAddress, $0.count) }
        }

        /// What Chromium keeps can be told without starting it. True once
        /// `bytes`, a command that only asks that, was answered.
        private func answersFromDisk(_ bytes: [UInt8]) -> Bool {
            var reader = WireReader(bytes)
            guard case .listEngineExtensions(let command) = try? EngineCommand(from: &reader) else { return false }
            tell(
                ExtensionsListed(
                    profileID: command.profileID,
                    extensions: ChromiumExtensionFiles(profileID: command.profileID).installed()))
            return true
        }

        /// Reports `event` to the core in Chromium's place.
        private func tell(_ event: any EngineEvent) {
            var writer = WireWriter()
            event.encodeEngineEvent(into: &writer)
            _ = writer.bytes.withUnsafeBufferPointer { report?(app, engineID, $0.baseAddress, $0.count) }
        }

        // MARK: - Actions - Pages

        func host(_ page: CorePage) -> any EngineHostedPage { engine.host(page) }
        func icon(of pageID: UUID) -> Data? { engine.icon(of: pageID) }
        var download: (any EngineInstallation)? { store.package == nil ? nil : store }
    }

    private func attachDeferredChromium(
        _ context: UnsafeMutableRawPointer?, _ app: UInt64, _ engine: UInt64,
        _ report: ohm_engine_report_t?, _ ask: ohm_engine_ask_t?
    ) {
        guard let context else { return }
        let runtime = Unmanaged<ChromiumRuntime>.fromOpaque(context).takeUnretainedValue()
        MainActor.assumeIsolated { runtime.attach(app: app, engine: engine, report: report, ask: ask) }
    }

    private func runDeferredChromium(_ context: UnsafeMutableRawPointer?, _ bytes: UnsafePointer<UInt8>?, _ length: Int)
    {
        guard let context else { return }
        let runtime = Unmanaged<ChromiumRuntime>.fromOpaque(context).takeUnretainedValue()
        let command = bytes.map { Array(UnsafeBufferPointer(start: $0, count: length)) } ?? []
        MainActor.assumeIsolated { runtime.run(command) }
    }

    extension ChromiumRuntime: BrowserExtensionPlaceProviding {
        var extensionPlace: any BrowserExtensionPlace { ChromiumComposition.extensions }
    }
#endif
