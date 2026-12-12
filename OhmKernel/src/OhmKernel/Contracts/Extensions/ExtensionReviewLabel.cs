namespace OhmKernel.Contracts;

/// The words of an extension's install review, as the Mac's
/// `BrowserChromeWebStoreInstallView` shows them. Each member's `Text` is the
/// Mac's English; where the Mac's String Catalog has it as a key both
/// platforms read one translation, and the members that say otherwise are
/// words the Mac shows that its catalog does not hold yet. A label travels as its index in `All`, so `All` is
/// append-only.
public sealed class ExtensionReviewLabel {
    #region Static Variables

    /// How the words spell an argument.
    private const string TextPlaceholder = "%@";

    /// The button that installs the extension the person reviewed.
    public static readonly ExtensionReviewLabel AddExtension = new(name: "addExtension", text: "Add Extension");

    /// The name of the row that says which Space the extension installs in.
    public static readonly ExtensionReviewLabel InstallIn = new(name: "installIn", text: "Install In");

    /// That row's value, naming the Space.
    public static readonly ExtensionReviewLabel NamedSpace = new(name: "namedSpace", text: "%@ Space");

    /// The name of the row that gives the package's version.
    public static readonly ExtensionReviewLabel Version = new(name: "version", text: "Version");

    /// The heading that opens the access the package asks for.
    public static readonly ExtensionReviewLabel ReviewAccess = new(name: "reviewAccess", text: "Review Access and Compatibility");

    /// The button that chooses other Spaces to install a copy in.
    public static readonly ExtensionReviewLabel ChooseCopies = new(name: "chooseCopies", text: "Install in other Spaces…");

    /// The review's heading before the package's name is known
    /// (`BrowserChromeWebStoreInstallView.swift:22`). Not a String Catalog key.
    public static readonly ExtensionReviewLabel InstallExtension = new(name: "installExtension", text: "Install Extension");

    /// What the review calls a package with no name where it names it, as in
    /// the sentence that says it is ready (line 42). Not a String Catalog key.
    public static readonly ExtensionReviewLabel Extension = new(name: "extension", text: "Extension");

    /// The caution above the access the package asks for (line 57). Not a
    /// String Catalog key.
    public static readonly ExtensionReviewLabel Caution = new(name: "caution",
        text: "Only install extensions you trust. Review the access below before installing.");

    /// The heading of the access the package asks for (line 63). Not a String
    /// Catalog key.
    public static readonly ExtensionReviewLabel AccessHeading = new(name: "accessHeading", text: "Permissions and Website Access");

    /// That the package asks for no access (line 65). Not a String Catalog key.
    public static readonly ExtensionReviewLabel NoAccess = new(name: "noAccess", text: "No additional browser permissions requested.");

    /// The choice to keep the package's site access back (line 67). Not a
    /// String Catalog key.
    public static readonly ExtensionReviewLabel Withhold = new(name: "withhold", text: "Withhold website access until I grant it");

    /// That the package is downloading (line 33). Not a String Catalog key.
    public static readonly ExtensionReviewLabel Downloading = new(name: "downloading", text: "Downloading extension…");

    /// That the engine is preparing the package it downloaded (line 37). Not a
    /// String Catalog key.
    public static readonly ExtensionReviewLabel Preparing = new(name: "preparing", text: "Preparing extension…");

    /// The completed review's heading (line 22).
    public static readonly ExtensionReviewLabel Installed = new(name: "installed", text: "Extension Installed");

    /// That the named extension is ready in the named Space (line 42).
    public static readonly ExtensionReviewLabel ReadyIn = new(name: "readyIn", text: "%@ is ready in %@.");

    /// How many additional Spaces received the extension (line 47).
    public static readonly ExtensionReviewLabel AdditionalSpaces =
        new(name: "additionalSpaces", text: "Installed in %lld additional Spaces.");

    /// How many Spaces received the extension before a failure (line 91).
    public static readonly ExtensionReviewLabel SpacesBeforeError =
        new(name: "spacesBeforeError", text: "Installed in %lld Spaces before this error.");

    /// The button that acknowledges the result (line 98).
    public static readonly ExtensionReviewLabel Done = new(name: "done", text: "Done");

    /// Identifies the verified package in the consent's heading.
    public static readonly ExtensionReviewLabel VerifiedPackage =
        new(name: "verifiedPackage", text: "Verified Chrome Web Store package");

    /// Every label, in wire order.
    public static IReadOnlyList<ExtensionReviewLabel> All { get; } = [AddExtension, InstallIn, NamedSpace, Version, ReviewAccess, ChooseCopies,
        InstallExtension, Extension, Caution, AccessHeading, NoAccess, Withhold, Downloading, Preparing, Installed, ReadyIn, AdditionalSpaces, SpacesBeforeError, Done, VerifiedPackage];

    #endregion

    #region Variables

    /// The label's stable name.
    public string Name { get; }

    /// The English words, plain or with a `%@` placeholder, which are also
    /// their catalog key.
    [Localized(AllowsFormat = true)]
    public string Text { get; }

    #endregion

    #region Constructors

    private ExtensionReviewLabel(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion

    #region Actions - Lookup

    /// The label with `name`, or null when no label carries it.
    public static ExtensionReviewLabel? Named(string? name) => All.FirstOrDefault(label => label.Name == name);

    #endregion

    #region Actions - Text

    /// The label's words, which take no argument.
    public PromptText Plain() {
        Require(placeholders: 0);
        return new ExtensionReviewLabelText(this);
    }

    /// The label's words with `argument` in their one placeholder.
    public PromptText Naming(PromptText argument) {
        ArgumentNullException.ThrowIfNull(argument);
        Require(placeholders: 1);
        return new ExtensionReviewNamedText(this, argument);
    }

    /// Refuses words that do not spell `placeholders` arguments.
    private void Require(int placeholders) {
        if (Text.Split(TextPlaceholder).Length - 1 != placeholders)
            throw new InvalidOperationException($"{Name} does not take {placeholders} arguments.");
    }

    #endregion
}
