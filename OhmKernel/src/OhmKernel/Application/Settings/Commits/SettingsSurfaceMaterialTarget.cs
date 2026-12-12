using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The sidebar's material, which a slider sets as a position from the
/// thinnest to the thickest, as the Mac's Material slider does.
public sealed record SettingsSurfaceMaterialTarget : SettingsNumberTarget {
    #region Actions - Setting

    internal override Intent Setting(double value) => new ChooseSurfaceMaterial(SurfaceMaterial.AtPosition(value));

    #endregion
}
