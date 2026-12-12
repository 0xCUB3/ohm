using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The per-page developer toolbar, as BrowserPage's developer presentation shows it.
public sealed record DeveloperToolbarVisibility(bool AutomaticallyShows, bool? Override, bool HasViewport,
    string? Scheme, string? Host) : Query<DeveloperToolbarReading> {
    #region Actions - Answering

    internal override DeveloperToolbarReading Answer(OhmApp app) => Read(app.Device.Platform);

    internal DeveloperToolbarReading Read(DevicePlatform platform) {
        bool automatic = AutomaticallyShows && new LocalDevelopmentAddress(Scheme, Host).IsLocal;
        return new(IsAutomatic: automatic, IsVisible: Override ?? (HasViewport || automatic),
            InspectorControls: DeveloperToolsMenu.InspectorControls(platform), CaptureControl: DeveloperCaptureMenu.Control(platform));
    }

    #endregion
}

/// The status shown in Site Settings and whether the page presents the toolbar.
public sealed record DeveloperToolbarReading(bool IsAutomatic, bool IsVisible, IReadOnlyList<DeveloperInspectorControl> InspectorControls,
    DeveloperCaptureControl? CaptureControl);

/// A toolbar action and the inspector panel it selects.
public sealed record DeveloperInspectorControl(SiteControlAction Action, InspectorPanel Panel);
