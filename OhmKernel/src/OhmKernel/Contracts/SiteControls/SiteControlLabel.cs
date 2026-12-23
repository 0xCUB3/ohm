namespace OhmKernel.Contracts;

/// Labels Site Controls supplies alongside the localized readings and actions.
public sealed class SiteControlLabel {
    #region Static Variables

    /// The name of the panel and its address-field button.
    public static readonly SiteControlLabel Controls = new(name: "controls", text: "Site Controls");

    /// The section listing what a site can use.
    public static readonly SiteControlLabel Permissions = new(name: "permissions", text: "Permissions");

    /// A permission and its selected decision, read together.
    public static readonly SiteControlLabel PermissionSelection = new(name: "permissionSelection", text: "%@: %@");

    /// The blocking row, as the Mac names the feature.
    public static readonly SiteControlLabel Blocking = new(name: "blocking", text: "Ads and trackers");

    /// The switch when the site is currently blocked.
    public static readonly SiteControlLabel TurnOffBlocking = new(name: "turnOffBlocking", text: "Turn Off Blocking on %@");

    /// The switch when the site is currently allowed.
    public static readonly SiteControlLabel TurnOnBlocking = new(name: "turnOnBlocking", text: "Turn On Blocking on %@");

    /// The action that opens the platform certificate viewer.
    public static readonly SiteControlLabel ReviewCertificate = new(name: "reviewCertificate", text: "Review Certificate");

    /// The name of the certificate beside the connection reading.
    public static readonly SiteControlLabel Certificate = new(name: "certificate", text: "Certificate");

    /// The lead address glyph for a secure site.
    public static readonly SiteControlLabel ConnectionSecure = new(name: "connectionSecure", text: "Connection Secure");

    /// The lead address glyph for a site whose connection is not secure.
    public static readonly SiteControlLabel ConnectionNotSecure = new(name: "connectionNotSecure", text: "Connection Not Secure");

    /// The connection reading while verified certificate details are unavailable.
    public static readonly SiteControlLabel ConnectionUnconfirmed = new(name: "connectionUnconfirmed", text: "Connection Details Unavailable");

    /// The native install action for an extension listing.
    public static readonly SiteControlLabel InstallExtension = new(name: "installExtension", text: "Install Extension…");

    /// Allows future pop-ups for the site.
    public static readonly SiteControlLabel Allow = new(name: "allow", text: "Allow");

    /// The specific action as read to assistive technology.
    public static readonly SiteControlLabel AllowPopups = new(name: "allowPopups", text: "Allow automatic pop-ups for %@");

    /// The scope and follow-up for a pop-up allowance.
    public static readonly SiteControlLabel AllowPopupsHint = new(name: "allowPopupsHint",
        text: "Saves this permission in the current Space. Retry the action on the site afterward");

    /// The notice and the button it opens, read together.
    public static readonly SiteControlLabel NoticeAndControls = new(name: "noticeAndControls", text: "%@. Site Controls");

    /// The provision for the page's native extension actions.
    public static readonly SiteControlLabel Extensions = new(name: "extensions", text: "Extensions");

    /// Opens the window's existing Extensions settings.
    public static readonly SiteControlLabel ManageExtensions = new(name: "manageExtensions", text: "Manage Extensions");

    /// The extension slot for a page with no actions.
    public static readonly SiteControlLabel NoExtensionActions = new(name: "noExtensionActions", text: "No extension actions for this page");

    /// Pins an extension from the engine's page actions.
    public static readonly SiteControlLabel PinExtension = new(name: "pinExtension", text: "Pin Extension");

    /// Unpins an extension from the engine's page actions.
    public static readonly SiteControlLabel UnpinExtension = new(name: "unpinExtension", text: "Unpin Extension");

    /// The address-field button while a permission request waits under it,
    /// as the Mac's `BrowserSiteControlTrigger` names it.
    public static readonly SiteControlLabel PermissionWaiting = new(name: "permissionWaiting",
        text: "Site Controls, permission request waiting");

    public static readonly SiteControlLabel Connection = new(name: "connection", text: "Connection");
    public static readonly SiteControlLabel SiteData = new(name: "siteData", text: "Site Data");
    public static readonly SiteControlLabel Downloads = new(name: "downloads", text: "Downloads");
    public static readonly SiteControlLabel MoreActions = new(name: "moreActions", text: "More Actions");
    public static readonly SiteControlLabel EditActions = new(name: "editActions", text: "Edit Actions");
    public static readonly SiteControlLabel ResetActions = new(name: "resetActions", text: "Reset to Default");
    public static readonly SiteControlLabel SavedOnDevice = new(name: "savedOnDevice", text: "Saved on this device.");
    public static readonly SiteControlLabel ShowAllDownloads = new(name: "showAllDownloads", text: "Show All Downloads");
    public static readonly SiteControlLabel DownloadsInProgress = new(name: "downloadsInProgress", text: "%@ in progress");
    public static readonly SiteControlLabel NewDownloads = new(name: "newDownloads", text: "%@ new downloads");
    public static readonly SiteControlLabel InSpace = new(name: "inSpace", text: "In %@");
    public static readonly SiteControlLabel OpenThisPageIn = new(name: "openThisPageIn", text: "Open This Page in");
    public static readonly SiteControlLabel OpenInAnotherSpace = new(name: "openInAnotherSpace", text: "Open This Page in Another Space");
    public static readonly SiteControlLabel Zoom = new(name: "zoom", text: "Zoom");
    public static readonly SiteControlLabel PageZoom = new(name: "pageZoom", text: "Page Zoom");
    public static readonly SiteControlLabel Back = new(name: "back", text: "Back");
    public static readonly SiteControlLabel SelectSlot = new(name: "selectSlot", text: "Select slot %@");
    public static readonly SiteControlLabel InSlot = new(name: "inSlot", text: "In slot %@");
    public static readonly SiteControlLabel PutInSlot = new(name: "putInSlot", text: "Put %@ in slot %@");
    public static readonly SiteControlLabel RemoveAction = new(name: "removeAction", text: "Remove %@ from the top actions");
    public static readonly SiteControlLabel BlockingLevel = new(name: "blockingLevel", text: "Blocking Level");
    public static readonly SiteControlLabel BlockingInSpace = new(name: "blockingInSpace", text: "Saved in %@. Other Spaces decide for themselves.");
    public static readonly SiteControlLabel ClearsSignIn = new(name: "clearsSignIn", text: "Signs you out of this site");

    public static readonly SiteControlLabel Actions = new(name: "actions", text: "Actions");
    public static readonly SiteControlLabel Edit = new(name: "edit", text: "Edit");
    public static readonly SiteControlLabel EditTopActions = new(name: "editTopActions", text: "Edit Top Actions");
    public static readonly SiteControlLabel EditActionsHint = new(name: "editActionsHint",
        text: "Drag actions in, out and along the row, or choose a slot and then an action.");
    public static readonly SiteControlLabel SpaceChip = new(name: "spaceChip", text: "%@ Space");
    public static readonly SiteControlLabel MoveLeft = new(name: "moveLeft", text: "Move Left");
    public static readonly SiteControlLabel MoveRight = new(name: "moveRight", text: "Move Right");
    public static readonly SiteControlLabel RemoveFromActions = new(name: "removeFromActions", text: "Remove from Actions");
    public static readonly SiteControlLabel ReplaceWith = new(name: "replaceWith", text: "Replace With");

    public static readonly SiteControlLabel Custom = new(name: "custom", text: "Custom");
    /// The filter lists as Ohm starts with them.
    public static readonly SiteControlLabel Recommended = new(name: "recommended", text: "Recommended");
    public static readonly SiteControlLabel HiddenByYou = new(name: "hiddenByYou", text: "Hidden by you");
    public static readonly SiteControlLabel BlockedOn = new(name: "blockedOn", text: "Blocked on %@");
    public static readonly SiteControlLabel AllowedOn = new(name: "allowedOn", text: "Allowed on %@");
    public static readonly SiteControlLabel Allowed = new(name: "allowed", text: "%@ allowed");
    public static readonly SiteControlLabel Blocked = new(name: "blocked", text: "%@ blocked");

    public static readonly SiteControlLabel Done = new(name: "done", text: "Done");

    /// Every label in its stable wire order.
    public static IReadOnlyList<SiteControlLabel> All { get; } = [
        Controls, Permissions, PermissionSelection, Blocking, TurnOffBlocking, TurnOnBlocking, ReviewCertificate, Certificate,
        ConnectionSecure, ConnectionNotSecure, ConnectionUnconfirmed, InstallExtension, Allow, AllowPopups, AllowPopupsHint, NoticeAndControls,
        Extensions, ManageExtensions, NoExtensionActions, PinExtension, UnpinExtension, PermissionWaiting, Connection, SiteData, Downloads, MoreActions,
        EditActions, ResetActions, SavedOnDevice, ShowAllDownloads, DownloadsInProgress, NewDownloads, InSpace, OpenThisPageIn,
        OpenInAnotherSpace, Zoom, PageZoom, Back, SelectSlot, InSlot, PutInSlot, RemoveAction, BlockingLevel, BlockingInSpace, ClearsSignIn,
        Actions, Edit, EditTopActions, EditActionsHint, SpaceChip, MoveLeft, MoveRight, RemoveFromActions, ReplaceWith,
        Custom, Recommended, HiddenByYou, BlockedOn, AllowedOn, Allowed, Blocked, Done
    ];

    #endregion

    #region Variables

    /// The label's stable spelling.
    public string Name { get; }

    /// The localized text or format for this label.
    [Localized(AllowsFormat = true)]
    public string Text { get; }

    #endregion

    #region Constructors

    private SiteControlLabel(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion

    #region Actions - Lookup

    /// Reads a label by its stable spelling.
    public static SiteControlLabel? Named(string? name) => All.FirstOrDefault(label => label.Name == name);

    #endregion
}
