#if OHM_CHROMIUM_HOST
    import AppKit

    /// The native shell never starts Chromium to answer a window hook. Once its
    /// runtime is ready it forwards only the engine's own work.
    @MainActor
    final class ChromiumRuntimeShell: BrowserMacEngineHost {
        // MARK: - Variables

        var aboutCredits: String? { ChromiumComposition.engineHost.map { "Chromium \($0.engineVersion())" } }

        // MARK: - Actions - Windows

        func windowClosed(_ windowID: UUID, releasingProfiles profileIDs: [UUID]) {
            ChromiumComposition.engineHost?.disposePages([], windows: [windowID], releaseProfiles: profileIDs)
        }
    }
#endif
