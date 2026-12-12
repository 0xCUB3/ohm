namespace OhmKernel.Contracts;

/// The words of the questions a page, a download or an extension asks the
/// person in a window: script dialogs, sign-ins, a site's permission request,
/// a download to confirm or keep, and removing an extension. Each member's
/// `Text` is the Mac's String Catalog key for the same words where the Mac
/// shows them, so both platforms read one translation; the two members whose
/// words only Windows shows, and the one the Mac shows that its catalog does
/// not hold yet, say so. A label travels as its index in `All`, so
/// `All` is append-only.
public sealed class PromptLabel {
    #region Static Variables

    /// How the words spell an argument.
    private const string TextPlaceholder = "%@";

    /// What a question names when the server that asked has no host, as
    /// `BrowserDialogPresenter.sourceLabel` falls back to the product's name.
    public static readonly PromptLabel Product = new(name: "product", text: "Ohm");

    /// A script dialog's heading, naming the server whose page opened it.
    public static readonly PromptLabel ScriptSource = new(name: "scriptSource", text: "%@ says");

    /// The button that accepts a script dialog.
    public static readonly PromptLabel Okay = new(name: "okay", text: "OK");

    /// The button that declines a question.
    public static readonly PromptLabel Cancel = new(name: "cancel", text: "Cancel");

    /// The heading of the question whether to leave a page that asked to be kept.
    public static readonly PromptLabel LeavePageQuestion = new(name: "leavePageQuestion", text: "Leave this page?");

    /// What leaving such a page may lose, naming its server.
    public static readonly PromptLabel UnsavedChanges = new(name: "unsavedChanges", text: "Changes you made on %@ may not be saved.");

    /// The button that leaves the page.
    public static readonly PromptLabel LeavePage = new(name: "leavePage", text: "Leave Page");

    /// The button that keeps the page.
    public static readonly PromptLabel StayOnPage = new(name: "stayOnPage", text: "Stay on Page");

    /// A sign-in's heading, naming the server that asked.
    public static readonly PromptLabel SignInSource = new(name: "signInSource", text: "Sign in to %@");

    /// The realm a server named for its sign-in.
    public static readonly PromptLabel Realm = new(name: "realm", text: "Realm: %@");

    /// Whose sign-in it is, on a platform that keeps sign-ins, over a
    /// connection that may keep it.
    public static readonly PromptLabel SignInKept = new(name: "signInKept",
        text: "This sign-in belongs only to the %@ Space. Ohm saves it only after the site accepts it.");

    /// Whose sign-in it is, on a platform that keeps sign-ins, over a
    /// connection that may not.
    public static readonly PromptLabel SignInNotKept = new(name: "signInNotKept",
        text: "This sign-in belongs only to the %@ Space and cannot be saved because the connection is not protected by HTTPS.");

    /// Whose sign-in it is, on a platform that keeps no sign-ins. Only Windows
    /// shows these words.
    public static readonly PromptLabel SignInScope = new(name: "signInScope", text: "This sign-in belongs only to the %@ Space.");

    /// That the server refused what the person answered before.
    public static readonly PromptLabel CredentialsRejected =
        new(name: "credentialsRejected", text: "The previous credentials were not accepted.");

    /// That the sign-in travels over a connection anyone between could read.
    public static readonly PromptLabel InsecureSignIn =
        new(name: "insecureSignIn", text: "Warning: this connection is not protected by HTTPS.");

    /// The button that sends a sign-in.
    public static readonly PromptLabel SignIn = new(name: "signIn", text: "Sign In");

    /// The name of a sign-in's user name field.
    public static readonly PromptLabel Username = new(name: "username", text: "Username");

    /// The name of a sign-in's password field.
    public static readonly PromptLabel Password = new(name: "password", text: "Password");

    /// The site that asked for a permission from inside another.
    public static readonly PromptLabel PermissionFrame = new(name: "permissionFrame", text: "%@, inside %@");

    /// The button that refuses a site's permission request.
    public static readonly PromptLabel Deny = new(name: "deny", text: "Deny");

    /// The button that grants it.
    public static readonly PromptLabel Allow = new(name: "allow", text: "Allow");

    /// What assistive technologies call the refusal, naming the site and the permission.
    public static readonly PromptLabel DenyPermission = new(name: "denyPermission", text: "Deny %@ %@");

    /// What assistive technologies call the grant, naming the site and the permission.
    public static readonly PromptLabel AllowPermission = new(name: "allowPermission", text: "Allow %@ %@");

    /// The choice to keep the answer for the site in its Space.
    public static readonly PromptLabel RememberPermission = new(name: "rememberPermission", text: "Remember in %@");

    /// The heading of the question whether to go on with a download the core
    /// judged dangerous, naming its file.
    public static readonly PromptLabel DownloadQuestion = new(name: "downloadQuestion", text: "Download “%@”?");

    /// The heading of the question whether to keep a file its engine warned about.
    public static readonly PromptLabel KeepQuestion = new(name: "keepQuestion", text: "Keep “%@”?");

    /// The button that goes on with the download.
    public static readonly PromptLabel Download = new(name: "download", text: "Download");

    /// The button that keeps the file.
    public static readonly PromptLabel KeepDownload = new(name: "keepDownload", text: "Keep Download");

    /// Where a download came from and the Space it belongs to.
    public static readonly PromptLabel DownloadSourceAndSpace =
        new(name: "downloadSourceAndSpace", text: "Source: %@ · Space: %@");

    /// The Space a download belongs to, when its source is not known.
    public static readonly PromptLabel DownloadSpace = new(name: "downloadSpace", text: "Space: %@");

    /// What macOS does with a downloaded file.
    public static readonly PromptLabel MacQuarantine = new(name: "macQuarantine",
        text: "macOS will quarantine the completed file. Open it only if you trust its source.");

    /// What Windows does with a downloaded file. Only Windows shows these words.
    public static readonly PromptLabel WindowsMarking = new(name: "windowsMarking",
        text: "Windows marks the finished file as downloaded from the internet. Open it only if you trust its source.");

    /// The heading of the question whether to remove an extension.
    public static readonly PromptLabel RemoveExtensionQuestion = new(name: "removeExtensionQuestion", text: "Remove Extension?");

    /// The button that removes it, naming the Space.
    public static readonly PromptLabel RemoveFromSpace = new(name: "removeFromSpace", text: "Remove from %@");

    /// That removing it reaches every Space of the group, naming the extension.
    public static readonly PromptLabel RemovedFromGroup =
        new(name: "removedFromGroup", text: "%@ and its data are removed from every Space in this group.");

    /// That removing it leaves only this Space, naming the extension, as
    /// `BrowserExtensionSettingsPane.swift:82` says it. Not a String Catalog key.
    public static readonly PromptLabel RemovedFromSpace =
        new(name: "removedFromSpace", text: "%@ and its data are removed from this Space only.");

    /// The external scheme the site asks the system to open.
    public static readonly PromptLabel ExternalApplicationQuestion =
        new(name: "externalApplicationQuestion", text: "Open this “%@” link in another app?");

    /// The source and destination of the hand-off.
    public static readonly PromptLabel ExternalApplicationDestination =
        new(name: "externalApplicationDestination", text: "%@ wants to leave Ohm and open %@.");

    /// Where the person can inspect the choice.
    public static readonly PromptLabel ExternalApplicationScope = new(name: "externalApplicationScope",
        text: "%@ The choice belongs only to the %@ Space and can be changed in Settings > Site Permissions.");

    public static readonly PromptLabel OpenExternalApplication = new(name: "openExternalApplication", text: "Open");

    public static readonly PromptLabel RememberExternalApplication =
        new(name: "rememberExternalApplication", text: "Always Allow in %@");

    /// Every label, in wire order.
    public static IReadOnlyList<PromptLabel> All { get; } = [
        Product, ScriptSource, Okay, Cancel, LeavePageQuestion, UnsavedChanges, LeavePage, StayOnPage,
        SignInSource, Realm, SignInKept, SignInNotKept, SignInScope, CredentialsRejected, InsecureSignIn, SignIn, Username, Password,
        PermissionFrame, Deny, Allow, DenyPermission, AllowPermission, RememberPermission,
        DownloadQuestion, KeepQuestion, Download, KeepDownload, DownloadSourceAndSpace, DownloadSpace, MacQuarantine, WindowsMarking,
        RemoveExtensionQuestion, RemoveFromSpace, RemovedFromGroup, RemovedFromSpace,
        ExternalApplicationQuestion, ExternalApplicationDestination, ExternalApplicationScope, OpenExternalApplication,
        RememberExternalApplication
    ];

    #endregion

    #region Variables

    /// The label's stable name.
    public string Name { get; }

    /// The English words, plain or with `%@` placeholders, which are also
    /// their catalog key.
    [Localized(AllowsFormat = true)]
    public string Text { get; }

    #endregion

    #region Constructors

    private PromptLabel(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion

    #region Actions - Lookup

    /// The label with `name`, or null when no label carries it.
    public static PromptLabel? Named(string? name) => All.FirstOrDefault(label => label.Name == name);

    #endregion

    #region Actions - Text

    /// The label's words, which take no argument.
    public PromptText Plain() {
        Require(placeholders: 0);
        return new PromptLabelText(this);
    }

    /// The label's words with `argument` in their one placeholder.
    public PromptText Naming(PromptText argument) {
        ArgumentNullException.ThrowIfNull(argument);
        Require(placeholders: 1);
        return new PromptNamedText(this, argument);
    }

    /// The label's words with `first` and `second` in their two placeholders.
    public PromptText Pairing(PromptText first, PromptText second) {
        ArgumentNullException.ThrowIfNull(first);
        ArgumentNullException.ThrowIfNull(second);
        Require(placeholders: 2);
        return new PromptPairText(this, first, second);
    }

    /// Refuses words that do not spell `placeholders` arguments.
    private void Require(int placeholders) {
        if (Text.Split(TextPlaceholder).Length - 1 != placeholders)
            throw new InvalidOperationException($"{Name} does not take {placeholders} arguments.");
    }

    #endregion
}
