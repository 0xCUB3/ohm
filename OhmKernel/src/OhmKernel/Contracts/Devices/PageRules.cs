namespace OhmKernel.Contracts;

/// Which page settings and behaviors the platform supports.
internal sealed class PageRules {
    #region Variables

    /// Whether the platform translates whole pages through the system's own
    /// translation, with rules for each language. The core's own rule, which
    /// no platform reads.
    internal bool SupportsTranslation { get; }

    /// Whether Ohm checks spelling as a person types in pages, by their
    /// choice. The core's own rule, which no platform reads.
    internal bool SupportsSpellChecking { get; }

    /// Whether leaving a tab can automatically float its video.
    internal bool SupportsAutomaticPictureInPicture { get; }

    /// Whether the picture-in-picture window has Ohm's appearance and can
    /// float when the person leaves the app or switches desktops.
    internal bool UsesCustomPictureInPictureWindow { get; }

    /// Whether Feature Flags offers the WebKit performance settings (background
    /// tab activity and Allow 120 FPS) above the engine's flag list, as the Mac
    /// does when WebKit is the default engine. The core's own rule, which no
    /// platform reads.
    internal bool SupportsPerformanceSettings { get; }

    /// Whether every page starts at the zoom the person chose for this device,
    /// as on the Mac and iPhone and iPad
    /// (BrowserDefaultPageZoomSettingsSection.swift:24-43). Windows opens
    /// pages at the engine's own zoom: neither its shell nor its interface
    /// reads the default when a page opens. The core's own rule, which no
    /// platform reads.
    internal bool StartsAtDefaultZoom { get; }

    /// Whether Reader commands require affirmative document facts from the host.
    internal bool RequiresReaderFacts { get; }

    /// Whether the native frame takes responsibility for an adopted popup after
    /// the opener's interface hands it over.
    internal bool TracksOfferedWindowHandoffs { get; }

    /// Whether an element picker opened from a context menu can reach only the main frame.
    internal bool RequiresMainFrameForElementPicker { get; }

    /// Whether the inspector can open directly on its Network panel.
    internal bool OpensInspectorNetworkPanel { get; }

    /// Whether the developer toolbar offers full-page image capture.
    internal bool SupportsFullPageCapture { get; }

    /// Whether the platform can capture the navigation failure view it draws over the page.
    internal bool SupportsFailureCapture { get; }

    #endregion

    #region Constructors

    /// Sets the rules for one platform.
    internal PageRules(
        bool supportsTranslation,
        bool supportsSpellChecking,
        bool supportsAutomaticPictureInPicture,
        bool usesCustomPictureInPictureWindow,
        bool supportsPerformanceSettings,
        bool startsAtDefaultZoom,
        bool requiresReaderFacts,
        bool tracksOfferedWindowHandoffs,
        bool requiresMainFrameForElementPicker,
        bool opensInspectorNetworkPanel,
        bool supportsFullPageCapture,
        bool supportsFailureCapture) {
        SupportsTranslation = supportsTranslation;
        SupportsSpellChecking = supportsSpellChecking;
        SupportsAutomaticPictureInPicture = supportsAutomaticPictureInPicture;
        UsesCustomPictureInPictureWindow = usesCustomPictureInPictureWindow;
        SupportsPerformanceSettings = supportsPerformanceSettings;
        StartsAtDefaultZoom = startsAtDefaultZoom;
        RequiresReaderFacts = requiresReaderFacts;
        TracksOfferedWindowHandoffs = tracksOfferedWindowHandoffs;
        RequiresMainFrameForElementPicker = requiresMainFrameForElementPicker;
        OpensInspectorNetworkPanel = opensInspectorNetworkPanel;
        SupportsFullPageCapture = supportsFullPageCapture;
        SupportsFailureCapture = supportsFailureCapture;
    }

    #endregion
}
