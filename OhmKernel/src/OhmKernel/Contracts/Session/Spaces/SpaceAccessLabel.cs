namespace OhmKernel.Contracts;

/// The Space unlock failures BrowserSpaceAccessFailure shows on the Mac.
/// A label travels as its index in `All`, so `All` is append-only.
public sealed class SpaceAccessLabel {
    #region Static Variables

    /// Verifying the device's owner failed.
    public static readonly SpaceAccessLabel AuthenticationDenied = new(name: "authenticationDenied",
        text: "Authentication failed. Try again.");

    /// Verification could not complete.
    public static readonly SpaceAccessLabel AuthenticationUnavailable = new(name: "authenticationUnavailable",
        text: "Authentication didn’t complete. Try again.");

    /// How to make verification available on Windows.
    public static readonly SpaceAccessLabel SetUpWindowsHello = new(name: "setUpWindowsHello",
        text: "Set up Windows Hello or a PIN in Windows Settings under Accounts → Sign-in options.");

    public static readonly SpaceAccessLabel Locked = new(name: "locked", text: "Space Locked");
    public static readonly SpaceAccessLabel UnlockToViewTabs = new(name: "unlockToViewTabs", text: "Unlock to view your tabs.");
    public static readonly SpaceAccessLabel SwitchSpace = new(name: "switchSpace", text: "Switch Space");

    /// Every label, in the order their wire tags count.
    public static IReadOnlyList<SpaceAccessLabel> All { get; } = [
        AuthenticationDenied, AuthenticationUnavailable, SetUpWindowsHello, Locked, UnlockToViewTabs, SwitchSpace
    ];

    #endregion

    #region Variables

    /// The label's stored spelling, which names it at the wire boundary.
    public string Name { get; }

    /// The English words, which are also their catalog key.
    [Localized(AllowsFormat = true)]
    public string Text { get; }

    #endregion

    #region Constructors

    private SpaceAccessLabel(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion

    #region Actions - Lookup

    /// The label `name` spells, or null for one this build does not know.
    public static SpaceAccessLabel? Named(string? name) => All.FirstOrDefault(label => label.Name == name);

    #endregion
}
