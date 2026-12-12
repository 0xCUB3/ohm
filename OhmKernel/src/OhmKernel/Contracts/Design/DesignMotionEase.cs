namespace OhmKernel.Contracts;

/// Named easing curves used by timed `DesignMotion` tokens. `All` is
/// append-only.
[HasVisitor]
public sealed class DesignMotionEase {
    #region Static Variables

    /// Starts slowly and accelerates to the end.
    public static readonly DesignMotionEase EaseIn = new(name: "easeIn");

    /// Starts quickly and decelerates to rest.
    public static readonly DesignMotionEase EaseOut = new(name: "easeOut");

    /// Starts and ends smoothly, accelerating through the middle.
    public static readonly DesignMotionEase EaseInOut = new(name: "easeInOut");

    /// Every named easing curve, in wire tag order.
    public static IReadOnlyList<DesignMotionEase> All { get; } = [EaseIn, EaseOut, EaseInOut];

    #endregion

    #region Variables

    /// The curve's stable name.
    public string Name { get; }

    #endregion

    #region Constructors

    private DesignMotionEase(string name) {
        Name = name;
    }

    #endregion

    #region Actions - Lookup

    /// The easing curve named `name`, or null if none matches.
    public static DesignMotionEase? Named(string? name) => All.FirstOrDefault(ease => ease.Name == name);

    #endregion
}
