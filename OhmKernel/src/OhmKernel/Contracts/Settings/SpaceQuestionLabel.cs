namespace OhmKernel.Contracts;

/// Localized text sources for confirmation dialogs and lock prompts on Spaces,
/// each matching the Mac's String Catalog key verbatim. `All` is append-only,
/// since a label travels as its index.
public sealed class SpaceQuestionLabel {
    #region Static Variables

    private const string CountPlaceholder = "%lld";
    private const string TextPlaceholder = "%@";

    // Separating a Sub-Space (BrowserSpaceGroupChange.separating).
    public static readonly SpaceQuestionLabel SeparateTitle = new(
        name: "separateTitle",
        text: "Separate “%@” from “%@”?");
    public static readonly SpaceQuestionLabel SeparateMessage = new(
        name: "separateMessage",
        text: "%@ will use sign-ins and extensions of its own. It keeps its tabs.");
    public static readonly SpaceQuestionLabel SeparateConfirm = new(
        name: "separateConfirm",
        text: "Separate");

    // Joining a Space to another group (BrowserSpaceGroupChange.joining, BrowserSpaceGroupUpdateNotice).
    public static readonly SpaceQuestionLabel JoinTitle = new(
        name: "joinTitle",
        text: "Make “%@” a Sub-Space of “%@”?");
    public static readonly SpaceQuestionLabel JoinMessage = new(
        name: "joinMessage",
        text: "%@ will use %@’s sign-ins, history and extensions. Its own sign-ins and website data stay on this device and come back if you separate it.");
    public static readonly SpaceQuestionLabel JoinConfirm = new(
        name: "joinConfirm",
        text: "Make Sub-Space");
    public static readonly SpaceQuestionLabel GroupUpdateNotice = new(
        name: "groupUpdateNotice",
        text: "Update Ohm on your other devices to share sign-ins there.");

    // Deleting a Space (BrowserSpaceDeletionPlan).
    public static readonly SpaceQuestionLabel DeleteSpaceTitle = new(
        name: "deleteSpaceTitle",
        text: "Delete “%@”?");
    public static readonly SpaceQuestionLabel DeleteSubSpaceMessage = new(
        name: "deleteSubSpaceMessage",
        text: "Deletes its tabs. %@’s sign-ins, history, passwords and extensions stay.");
    public static readonly SpaceQuestionLabel DeleteSubSpaceConfirm = new(
        name: "deleteSubSpaceConfirm",
        text: "Delete Sub-Space");
    public static readonly SpaceQuestionLabel DeleteStandaloneMessage = new(
        name: "deleteStandaloneMessage",
        text: "This permanently removes this Space’s browser data from Ohm. Downloaded files you already saved are kept.");
    public static readonly SpaceQuestionLabel DeleteStandaloneConfirm = new(
        name: "deleteStandaloneConfirm",
        text: "Delete Space and Data");
    public static readonly SpaceQuestionLabel DeleteGroupTitle = new(
        name: "deleteGroupTitle",
        text: "Delete “%@” and its %lld Sub-Spaces?");
    public static readonly SpaceQuestionLabel DeleteGroupMessage = new(
        name: "deleteGroupMessage",
        text: "This permanently removes their tabs and browser data from Ohm. Downloaded files you already saved are kept.");
    public static readonly SpaceQuestionLabel DeleteGroupConfirm = new(
        name: "deleteGroupConfirm",
        text: "Delete Spaces and Data");
    public static readonly SpaceQuestionLabel DeletePrimaryMessage = new(
        name: "deletePrimaryMessage",
        text: "Choose the Space that keeps %@’s sign-ins, history, passwords and pinned tabs.");
    public static readonly SpaceQuestionLabel DeletePrimaryConfirm = new(
        name: "deletePrimaryConfirm",
        text: "Delete %@");

    // Removing a Space's lock (BrowserSpaceAccessController).
    public static readonly SpaceQuestionLabel UnlockReason = new(
        name: "unlockReason",
        text: "Authenticate to unlock the %@ Space in Ohm.");
    public static readonly SpaceQuestionLabel LockChangeFailed = new(
        name: "lockChangeFailed",
        text: "Couldn’t change the lock on “%@”");
    public static readonly SpaceQuestionLabel SpaceRelocked = new(
        name: "spaceRelocked",
        text: "“%@” locked again. Try again.");

    public static readonly SpaceQuestionLabel ProtectReason = new(
        name: "protectReason",
        text: "Authenticate to protect the %@ Space in Ohm.");

    public static IReadOnlyList<SpaceQuestionLabel> All { get; } = [
        SeparateTitle, SeparateMessage, SeparateConfirm,
        JoinTitle, JoinMessage, JoinConfirm, GroupUpdateNotice,
        DeleteSpaceTitle, DeleteSubSpaceMessage, DeleteSubSpaceConfirm,
        DeleteStandaloneMessage, DeleteStandaloneConfirm,
        DeleteGroupTitle, DeleteGroupMessage, DeleteGroupConfirm,
        DeletePrimaryMessage, DeletePrimaryConfirm,
        UnlockReason, LockChangeFailed, SpaceRelocked, ProtectReason
    ];

    #endregion

    #region Variables

    /// The label's stable name.
    public string Name { get; }

    /// The English source text, plain or with `%@` and `%lld` placeholders.
    [Localized(AllowsFormat = true)]
    public string Text { get; }

    #endregion

    #region Constructors

    private SpaceQuestionLabel(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion

    #region Actions - Lookup

    /// The label with `name`, or null when no label carries it.
    public static SpaceQuestionLabel? Named(string? name) => All.FirstOrDefault(label => label.Name == name);

    #endregion

    #region Actions - Text

    /// Plain text using this label.
    public SettingsText Plain() {
        if (Placeholders(TextPlaceholder) != 0 || Placeholders(CountPlaceholder) != 0)
            throw new InvalidOperationException($"{Name}: a formatted Space question label requires its arguments.");
        return new SettingsSpaceQuestionText(this);
    }

    /// Formatted text filling one `%@` placeholder with `argument`.
    public SettingsText WithName(string argument) {
        ArgumentNullException.ThrowIfNull(argument);
        if (Placeholders(TextPlaceholder) != 1 || Placeholders(CountPlaceholder) != 0)
            throw new InvalidOperationException($"{Name}: this Space question label does not take one text argument.");
        return new SettingsSpaceQuestionNamedText(this, argument);
    }

    /// Formatted text filling two `%@` placeholders with `first` and `second`.
    public SettingsText WithPair(string first, string second) {
        ArgumentNullException.ThrowIfNull(first);
        ArgumentNullException.ThrowIfNull(second);
        if (Placeholders(TextPlaceholder) != 2 || Placeholders(CountPlaceholder) != 0)
            throw new InvalidOperationException($"{Name}: this Space question label does not take two text arguments.");
        return new SettingsSpaceQuestionPairText(this, first, second);
    }

    /// Formatted text filling `%@` with `argument` and `%lld` with `count`.
    public SettingsText WithCount(string argument, int count) {
        ArgumentNullException.ThrowIfNull(argument);
        if (Placeholders(TextPlaceholder) != 1 || Placeholders(CountPlaceholder) != 1)
            throw new InvalidOperationException($"{Name}: this Space question label does not take text and a count.");
        return new SettingsSpaceQuestionCountText(this, argument, count);
    }

    private int Placeholders(string placeholder) => Text.Split(placeholder).Length - 1;

    #endregion
}
