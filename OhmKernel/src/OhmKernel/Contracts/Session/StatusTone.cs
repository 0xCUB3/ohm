namespace OhmKernel.Contracts;

/// How a status reads at a glance: settled, under way, needing the person, or
/// in trouble. A status that is none of these has no tone and stays in its
/// view's quiet style. Sets that report a status carry its tone, and each
/// platform draws a tone in one color, so the same status reads the same
/// everywhere. A tone travels as its index in `All`, so `All` is append-only.
public sealed class StatusTone {
    #region Static Variables

    /// Something is settled and fine: allowed, secure, ready.
    public static readonly StatusTone Success = new(
        name: "success",
        light: new(Red: 47, Green: 112, Blue: 66),
        dark: new(Red: 134, Green: 196, Blue: 142));

    /// Something needs the person: a decision, a fix, or a caution to read.
    public static readonly StatusTone Warning = new(
        name: "warning",
        light: new(Red: 138, Green: 90, Blue: 8),
        dark: new(Red: 236, Green: 190, Blue: 92));

    /// Something failed, was refused, is unsafe or was deleted.
    public static readonly StatusTone Danger = new(
        name: "danger",
        light: new(Red: 178, Green: 50, Blue: 37),
        dark: new(Red: 238, Green: 106, Blue: 92));

    /// Something is under way, or happened without the person, and needs
    /// nothing from them.
    public static readonly StatusTone Info = new(
        name: "info",
        light: DesignBrandTheme.Accent.Light,
        dark: DesignBrandTheme.Accent.Dark);

    public static IReadOnlyList<StatusTone> All { get; } = [Success, Warning, Danger, Info];

    #endregion

    #region Variables

    /// The tone's stable name.
    public string Name { get; }

    /// The tone's color in light appearance, clearing 4.5:1 as text on Ohm's surfaces.
    public DesignRgb Light { get; }

    /// The tone's color in dark appearance, clearing 4.5:1 as text on Ohm's surfaces.
    public DesignRgb Dark { get; }

    #endregion

    #region Constructors

    private StatusTone(string name, DesignRgb light, DesignRgb dark) {
        Name = name;
        Light = light;
        Dark = dark;
    }

    #endregion

    #region Actions - Lookup

    public static StatusTone? Named(string? name) => All.FirstOrDefault(tone => tone.Name == name);

    #endregion
}
