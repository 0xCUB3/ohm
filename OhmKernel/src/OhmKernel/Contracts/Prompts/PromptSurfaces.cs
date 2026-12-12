namespace OhmKernel.Contracts;

#region Questions

/// What a waiting question says and offers, as its platform draws it: its
/// heading, the paragraphs under it in reading order, its buttons in the order
/// the Mac lays them out, and whether it is drawn as a warning. It carries
/// only words the core chose and what the page, the engine or an extension
/// supplied, never what the person types.
public sealed record PromptDisplay(PromptText Title, IReadOnlyList<PromptText> Paragraphs, IReadOnlyList<PromptAction> Actions,
    bool Warns);

/// One button of a question: its title, the fuller name assistive
/// technologies read where it has one, whether it is drawn as destructive,
/// whether Return presses it, whether Escape presses it, and what pressing it
/// does. At most one button of a question is the default and at most one
/// answers Escape. `IsProminent` accents a button independently of its keys.
public sealed record PromptAction(PromptText Title, PromptText? AccessibilityTitle, bool IsDestructive, bool IsDefault,
    bool AnswersEscape, PromptMove Move, bool IsProminent = false);

#endregion

#region Moves

/// What pressing a question's button does. A move that answers names the
/// window and the prompt, and the platform sends the answer inside
/// `AnswerWindowPrompt` for that window, so a window answers only what it
/// shows. Each platform performs every case through its performer, so a case
/// added here fails to compile until each platform performs it.
[ContractUnion(HasPerformer = true)]
public abstract record PromptMove;

/// Sends `Intent` as it came.
public sealed record PromptCommitMove(Intent Intent) : PromptMove;

/// Closes the question and sends nothing, as a question the platform asked
/// itself closes.
public sealed record PromptDismissMove() : PromptMove;

/// Accepts the script dialog `PromptId` names with the text in its field:
/// the platform sends `AnswerWindowPrompt(WindowId, AnswerScriptDialog(PromptId,
/// true, text))` from the field at the moment of pressing, an empty field as
/// an empty answer.
public sealed record PromptSubmitTextMove(Guid WindowId, Guid PromptId) : PromptMove;

/// Signs in to the server `PromptId` names with the user name and password
/// in the sign-in's fields: the platform sends `AnswerWindowPrompt(WindowId,
/// AnswerAuthentication(PromptId, credential))` from the fields at the moment
/// of pressing.
public sealed record PromptSubmitSignInMove(Guid WindowId, Guid PromptId) : PromptMove;

/// Answers the site's permission request `PromptId` names, granting it when
/// `Grants`: the platform asks the system first where it consents to the
/// capability itself, then sends `AnswerWindowPrompt(WindowId,
/// AnswerPermission(PromptId, grants, remembers))` with what the system
/// allowed and whether the person chose to remember it.
public sealed record PromptSubmitPermissionMove(Guid WindowId, Guid PromptId, bool Grants) : PromptMove;

/// Installs the extension whose consent `PromptId` asks for: the platform
/// sends `AnswerWindowPrompt(WindowId, AnswerExtensionInstall(PromptId, true,
/// withholds, copySpaceIds))` with the access and the copies the person chose
/// on the review.
public sealed record PromptSubmitConsentMove(Guid WindowId, Guid PromptId) : PromptMove;

#endregion

#region Surfaces

/// Where and how a waiting question is shown. A question with buttons, a
/// script's text field and a sign-in show in the window's one question
/// sheet; a site's permission request waits in Site Controls, attached to its
/// page; a download's destination is the platform's own file chooser; an
/// extension's consent is its install review. Each platform performs every
/// case through its performer, so a case added here fails to compile until
/// each platform shows it.
[ContractUnion(HasPerformer = true)]
public abstract record PromptSurface;

/// A question answered by its buttons alone, in the window's question sheet:
/// a script's alert or confirmation, leaving a page, a download to confirm or
/// keep, or removing an extension.
public sealed record ButtonPrompt(PromptDisplay Display) : PromptSurface;

/// A script's question that takes text, in the window's question sheet:
/// `DefaultText` is what the page put in its field, cleaned and bounded as
/// `PromptLiteral.FieldText` says.
public sealed record ScriptTextPrompt(PromptDisplay Display, string DefaultText) : PromptSurface;

/// A server's request for a user name and password, in the window's question
/// sheet, whose fields are named `UsernameLabel` and `PasswordLabel`. Its
/// fields start empty: the core holds no user name to suggest.
public sealed record SignInPrompt(PromptDisplay Display, PromptText UsernameLabel, PromptText PasswordLabel) : PromptSurface;

/// A site's permission request, waiting in the Site Controls of the page
/// `PageId` names, drawn with the SF Symbol `Symbol`. Its choice to remember
/// the answer for the site in its Space is named `RememberLabel`, and starts
/// chosen when `Remembers`, which the core answers true on purpose: the Mac
/// starts the choice on and turns it on again after each answer
/// (`OhmShared/Features/SiteControls/Models/SiteControlsModel.swift:86,334`),
/// and the Mac is the specification here. Neither button is the default and
/// neither answers Escape, so no key pressed in the page grants a permission.
/// `Dismissal` is the move taken when the person puts Site Controls away.
public sealed record AnchoredPermissionPrompt(Guid PageId, PromptDisplay Display, string Symbol, PromptText RememberLabel,
    bool Remembers, PromptMove? Dismissal = null) : PromptSurface;

/// Where the file of the download `DownloadId` goes, which the platform's
/// own chooser asks when `AsksWhereToSave`, because the engine or the Space
/// asks every time, and otherwise resolves to the Space's download folder.
/// `SuggestedFilename` is the checked name the chooser offers.
public sealed record FileDestinationPrompt(Guid DownloadId, string SuggestedFilename, bool AsksWhereToSave) : PromptSurface;

/// The consent of the extension install `InstallId`, on its install review:
/// the package the engine verified, drawn with its `Icon` as PNG bytes where
/// it has one, which the person installs in the Space `Destination` names
/// and, where they choose, copies to the Spaces of `Copies`: those its
/// consent offered when it was asked that may still take a copy, and no
/// other, since an answer that names another makes no copy there.
/// `InstallInLabel`, `VersionLabel` and `CopiesLabel` name the review's
/// rows, and `Version` is the package's own; `Caution` warns above the
/// access, which opens under `AccessDisclosure` and lists, under
/// `AccessHeading`, `Access`: each permission as the engine words it, or
/// that it asks for none. `WithholdLabel` names the choice to keep its site
/// access back where the package allows it, which starts chosen when
/// `Withholds`. Every word a package or its engine supplied is cleaned and
/// bounded as `PromptLiteral` says. `VerifiedPackage` identifies the package the engine verified.
public sealed record ExtensionConsentPrompt(Guid InstallId, PromptDisplay Display, byte[]? Icon, PromptText InstallInLabel,
    PromptText Destination, PromptText VersionLabel, PromptText Version, PromptText Caution, PromptText AccessDisclosure,
    PromptText AccessHeading, IReadOnlyList<PromptText> Access, PromptText? WithholdLabel, bool Withholds, PromptText CopiesLabel,
    ExtensionCopyDestinationList Copies, IReadOnlyList<ExtensionConsentDestination>? Destinations = null,
    PromptText? VerifiedPackage = null) : PromptSurface;

/// A Space the consent offers, with the cleaned label the person sees.
public sealed record ExtensionConsentDestination(Guid SpaceId, PromptText Label);

#endregion

#region Routing

/// A question waiting on the person in the window `WindowId`, for the Space
/// `SpaceId`, from the page `PageId` where a page asked it, shown as
/// `Surface`. `PromptId` names it until it settles.
public sealed record RoutedPrompt(Guid PromptId, Guid WindowId, Guid SpaceId, Guid? PageId, PromptSurface Surface);

/// An extension install the window `WindowId` reviews, for the Space
/// `SpaceId`, from the store listing on the page `PageId` where it started
/// on one, as it stands now, and what its review shows in its stage, as
/// `ExtensionInstallStage` describes it: while the package is on its way,
/// that it downloads or prepares it, with Cancel; while it asks, the same
/// display as its consent; once the person consented, the package's name and
/// summary with nothing to press while it installs.
public sealed record RoutedExtensionReview(Guid WindowId, Guid SpaceId, Guid? PageId, ExtensionInstallState Install,
    PromptDisplay Display);

/// The questions waiting on the person in one window, oldest first, and the
/// extension installs it reviews, in the order they began.
public sealed record WindowPromptAnswer(IReadOnlyList<RoutedPrompt> Waiting, IReadOnlyList<RoutedExtensionReview> Reviews);

#endregion
