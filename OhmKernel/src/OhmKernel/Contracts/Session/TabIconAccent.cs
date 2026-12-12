namespace OhmKernel.Contracts;

/// The color a tab's icon sits on, taken from its page. Components run 0 through 1.
public sealed record TabIconAccent(double Red, double Green, double Blue) {
    #region Static Variables

    /// How far a distinctive color's brightest component stands above its darkest, at least.
    private const double DistinctiveSpread = 0.08;

    /// How bright a distinctive color's brightest component is, at least, and its darkest at most.
    private const double DistinctiveBrightest = 0.18;
    private const double DistinctiveDarkest = 0.90;

    #endregion

    #region Variables

    /// Whether this color, declared by a page as its theme, is distinctive enough to stand for
    /// the tab, as the Mac's `BrowserTabIconAccent.isDistinctive`. Page chrome often declares neutral or
    /// subtly tinted system surfaces, which defer to the favicon. Each component is read within 0
    /// through 1, as the Mac keeps it.
    internal bool IsDistinctive {
        get {
            double red = Math.Clamp(Red, 0, 1), green = Math.Clamp(Green, 0, 1), blue = Math.Clamp(Blue, 0, 1);
            double brightest = Math.Max(Math.Max(red, green), blue);
            double darkest = Math.Min(Math.Min(red, green), blue);
            return brightest - darkest >= DistinctiveSpread && brightest >= DistinctiveBrightest && darkest <= DistinctiveDarkest;
        }
    }

    #endregion

    #region Actions - Choosing

    /// This site theme color when it is distinctive, else the color `extracted` from the favicon.
    internal TabIconAccent? Preferring(TabIconAccent? extracted) => IsDistinctive ? this : extracted;

    #endregion
}
