#if OHM_CHROMIUM_HOST
    import AppKit

    /// What Ohm's Mac shell asks of Chromium, through Chromium's Mac shell.
    @MainActor
    final class ChromiumShellHost: BrowserMacEngineHost {
        // MARK: - Variables

        private let host: any OhmMacShell

        var aboutCredits: String? { "Chromium \(host.engineVersion())" }

        // MARK: - Initializers

        init(host: any OhmMacShell) {
            self.host = host
        }

        // MARK: - Actions - Windows

        func windowClosed(_ windowID: UUID, releasingProfiles profileIDs: [UUID]) {
            host.disposePages([], windows: [windowID], releaseProfiles: profileIDs)
        }
    }
#endif
