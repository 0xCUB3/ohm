namespace OhmKernel.Contracts;

/// The horizontal reading direction of the window that issued a command or
/// asked for a menu, used to resolve physical screen directions such as moving
/// a split card left or right (matching the Mac's
/// `BrowserSplitCardMoveDirection.memberOffset(layoutDirection:)`). `All` is
/// append-only, since a direction travels as its index.
public sealed class InterfaceLayoutDirection {
    #region Static Variables

    /// Left-to-right layout: moving left steps toward the head (`-1`), and
    /// moving right steps toward the tail (`+1`).
    public static readonly InterfaceLayoutDirection LeftToRight = new(name: "leftToRight", leftOffset: -1, rightOffset: 1);

    /// Right-to-left layout: the head card draws on the right, so moving left
    /// steps toward the tail (`+1`) and moving right steps toward the head (`-1`).
    public static readonly InterfaceLayoutDirection RightToLeft = new(name: "rightToLeft", leftOffset: 1, rightOffset: -1);

    public static IReadOnlyList<InterfaceLayoutDirection> All { get; } = [LeftToRight, RightToLeft];

    #endregion

    #region Variables

    public string Name { get; }

    /// The member-order offset that moves a split card to the person's left.
    public int LeftOffset { get; }

    /// The member-order offset that moves a split card to the person's right.
    public int RightOffset { get; }

    #endregion

    #region Constructors

    private InterfaceLayoutDirection(string name, int leftOffset, int rightOffset) {
        Name = name;
        LeftOffset = leftOffset;
        RightOffset = rightOffset;
    }

    #endregion

    #region Actions - Lookup

    public static InterfaceLayoutDirection? Named(string? name) => All.FirstOrDefault(direction => direction.Name == name);

    #endregion

    #region Actions - Stepping

    /// Whether a card at `index` among `count` members has a slot to its left.
    public bool CanStepLeft(int index, int count) => CanStep(index, count, LeftOffset);

    /// Whether a card at `index` among `count` members has a slot to its right.
    public bool CanStepRight(int index, int count) => CanStep(index, count, RightOffset);

    /// Whether a card at `index` among `count` members can move by `offset`.
    public static bool CanStep(int index, int count, int offset) {
        int destination = index + offset;
        return index >= 0 && index < count && destination >= 0 && destination < count;
    }

    #endregion
}
