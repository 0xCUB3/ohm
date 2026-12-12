import { DesignElevation, SurfaceMaterial } from "@ohm/contracts";

/** CSS approximations of OhmSurfaceMaterial and OhmGlassSurface. */
export class DesktopMaterial {
    // #region Static Variables

    public static readonly ultraThin = new DesktopMaterial(SurfaceMaterial.ultraThin.name, 12, 0.5, 0.32);
    public static readonly thin = new DesktopMaterial(SurfaceMaterial.thin.name, 18, 0.62, 0.54);
    public static readonly regular = new DesktopMaterial(SurfaceMaterial.regular.name, 24, 0.76, 0.78);
    public static readonly thick = new DesktopMaterial(SurfaceMaterial.thick.name, 30, 0.86, 0.88);
    public static readonly ultraThick = new DesktopMaterial(SurfaceMaterial.ultraThick.name, 36, 0.96, 0.96);
    public static readonly glass = new DesktopMaterial("glass", 40, 0.9, 0.9, DesignElevation.panel);

    public static readonly all: readonly DesktopMaterial[] = [
        DesktopMaterial.ultraThin,
        DesktopMaterial.thin,
        DesktopMaterial.regular,
        DesktopMaterial.thick,
        DesktopMaterial.ultraThick,
        DesktopMaterial.glass,
    ];

    // #endregion

    // #region Variables

    public readonly name: string;
    public readonly blur: number;
    public readonly lightOpacity: number;
    public readonly darkOpacity: number;
    public readonly elevation: DesignElevation;

    // #endregion

    // #region Constructors

    private constructor(
        name: string,
        blur: number,
        lightOpacity: number,
        darkOpacity: number,
        elevation = DesignElevation.card,
    ) {
        this.name = name;
        this.blur = blur;
        this.lightOpacity = lightOpacity;
        this.darkOpacity = darkOpacity;
        this.elevation = elevation;
    }

    // #endregion
}
