namespace OhmKernel.Contracts;

/// Shadow roles from OhmElevation. CSS scales the blur to match the spread
/// of the corresponding native shadow.
public sealed class DesignElevation {
    #region Static Variables

    private static readonly DesignRgb Black = new(0, 0, 0);

    public static readonly DesignElevation Control = new("control", 0.18, 2, 1, color: DesignBrandPalette.Ink.Color);
    public static readonly DesignElevation Lifted = new("lifted", 0.25, 4, 2);
    public static readonly DesignElevation Handle = new("handle", 0.3, 3, 1);
    public static readonly DesignElevation HeldHandle = new("heldHandle", 0.4, 6, 3);
    public static readonly DesignElevation Card = new("card", 0.16, 8, 3);
    public static readonly DesignElevation Panel = new("panel", 0.16, 14, 6, staysUnderReducedTransparency: false);
    public static readonly DesignElevation Dragged = new("dragged", 0.22, 10, 5);
    public static readonly DesignElevation Page = new("page", 0.11, 7, 2, staysUnderReducedTransparency: false);
    public static readonly DesignElevation FloatingPage = new("floatingPage", 0.32, 24, 12,
        staysUnderReducedTransparency: false);
    public static readonly DesignElevation FloatingSidebar = new("floatingSidebar", 0.3, 28, 8, x: 8,
        staysUnderReducedTransparency: false);
    public static readonly DesignElevation Window = new("window", 0.42, 30, 18, color: DesignBrandPalette.Ink.Color);

    public static IReadOnlyList<DesignElevation> All { get; } = [
        Control, Lifted, Handle, HeldHandle, Card, Panel, Dragged, Page, FloatingPage, FloatingSidebar, Window
    ];

    #endregion

    #region Variables

    public string Name { get; }
    public DesignRgb Color { get; }
    public double Opacity { get; }
    public double Radius { get; }
    public double X { get; }
    public double Y { get; }
    public bool StaysUnderReducedTransparency { get; }

    #endregion

    #region Constructors

    private DesignElevation(string name, double opacity, double radius, double y, double x = 0, DesignRgb? color = null,
        bool staysUnderReducedTransparency = true) {
        Name = name;
        Color = color ?? Black;
        Opacity = opacity;
        Radius = radius;
        X = x;
        Y = y;
        StaysUnderReducedTransparency = staysUnderReducedTransparency;
    }

    #endregion
}
