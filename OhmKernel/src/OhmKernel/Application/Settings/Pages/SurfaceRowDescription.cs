using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// A row the platform draws by hand: the surface that names what it draws.
internal sealed class SurfaceRowDescription : SettingsRowDescription {
    #region Variables

    private readonly SettingsSurface surface;

    #endregion

    #region Constructors

    internal SurfaceRowDescription(SettingsItem item, SettingsSurface surface, Func<SettingsPageContext, bool>? offered = null,
        Func<SettingsPageContext, bool>? enabled = null)
        : base(item, offered, enabled) {
        this.surface = surface;
    }

    #endregion

    #region Actions - Answering

    protected override SettingsControl Control(SettingsPageContext context) => new SettingsSurfaceControl(surface);

    #endregion
}
