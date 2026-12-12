namespace OhmKernel.Contracts;

/// How the sidebar appears and what it can show.
internal sealed class SidebarRules {
    #region Variables

    /// Whether a narrow window may float its sidebar over the page instead of
    /// showing the full-screen tab viewer. The core's own rule, which no
    /// platform reads.
    internal bool SupportsCompactFloating { get; }

    /// Whether the sidebar shows widgets, such as Now Playing, that a person
    /// turns on or off. The core's own rule, which no platform reads.
    internal bool SupportsWidgets { get; }

    /// Whether Settings uses the core-owned widget preferences.
    internal bool UsesCoreWidgetPreferences { get; }

    /// Whether a shortcut that moves the window to another Space shows a
    /// hidden sidebar for a moment, as the Mac's does by choice
    /// (OhmMac's BrowserPlatformAppearanceSettingsSection.swift:116-124).
    /// iPhone and iPad have no hidden sidebar to show, and nothing on Windows
    /// reads the choice. The core's own rule, which no platform reads.
    internal bool RevealsOnSpaceShortcut { get; }

    /// Whether the sidebar is drawn on a material whose thickness and color
    /// the person chooses, as the Mac and iPhone and iPad draw it
    /// (BrowserWindowAppearanceGroup.swift:47-65). Windows layers these
    /// treatments over the Space, using a native window backdrop where available.
    internal bool DrawsSurfaceMaterial { get; }

    /// Whether the person chooses how round tabs, pins and the sidebar's
    /// other rows are, as on the Mac and iPhone and iPad
    /// (BrowserTabAppearanceGroup.swift:27-34). Windows draws its rows at one
    /// radius and never reads the choice. The core's own rule, which no
    /// platform reads.
    internal bool ShapesCorners { get; }

    /// Whether a finger holding a sidebar row previews it as the pointer
    /// resting on it does, so Appearance names the group Previews rather than
    /// Preview hover: iPhone and iPad host previews on hover and hold
    /// (MobileBrowserSettingsView.swift:41), the Mac on hover alone
    /// (BrowserSettingsView.swift:67), and Windows on hover alone
    /// (TabPreview.svelte:56-65). The core's own rule, which no platform reads.
    internal bool HoldsToPreviewTabs { get; }

    #endregion

    #region Constructors

    /// Sets the rules for one platform.
    internal SidebarRules(
        bool supportsCompactFloating,
        bool supportsWidgets,
        bool usesCoreWidgetPreferences,
        bool revealsOnSpaceShortcut,
        bool drawsSurfaceMaterial,
        bool shapesCorners,
        bool holdsToPreviewTabs) {
        SupportsCompactFloating = supportsCompactFloating;
        SupportsWidgets = supportsWidgets;
        UsesCoreWidgetPreferences = usesCoreWidgetPreferences;
        RevealsOnSpaceShortcut = revealsOnSpaceShortcut;
        DrawsSurfaceMaterial = drawsSurfaceMaterial;
        ShapesCorners = shapesCorners;
        HoldsToPreviewTabs = holdsToPreviewTabs;
    }

    #endregion
}
