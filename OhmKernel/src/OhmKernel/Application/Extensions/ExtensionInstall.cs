using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// One extension install the core runs, from the download of its package to
/// its last Space: the Space whose profile downloads the package and installs
/// it first, then the copies the person chose, one at a time. The consent the
/// person, or the import that chose the extension, gave to the first question
/// answers each later one for the same package and access. Never saved.
internal sealed class ExtensionInstall {
    #region Variables

    public Guid Id { get; }
    public Engine Engine { get; }

    /// The Space whose profile downloads the package and installs it first.
    public Guid SpaceId { get; }
    public string ExtensionId { get; }

    /// The person chose the extension before the install began, as an
    /// import's review does, so its first question is accepted without
    /// asking, and a Space that already has it is left out, the first too.
    public bool PreApproved { get; }

    /// The site access the profile already has the extension with, when the
    /// install only brings `Engine` level with the profile's list; null for an
    /// install the person began.
    public ExtensionSiteAccess? CarriedAccess { get; init; }

    /// Whether the install only brings `Engine` level with the list.
    public bool IsCarried => CarriedAccess is not null;

    /// The window that reviews the install, its Space, and the store
    /// listing's page when it began on one; null for an install no window
    /// reviews in the core, as one `InstallExtension` begins.
    public PromptOwner? Owner { get; }

    /// The install's place among the reviews and prompts begun.
    public long Arrival { get; } = Prompts.NextArrival();

    public ExtensionInstallStage Stage { get; private set; } = ExtensionInstallStage.Downloading;
    public int InstalledCount { get; private set; }

    /// The engine downloaded the install's package and keeps it.
    public bool HasPackage { get; private set; }
    public ExtensionInstallFailure? Failure { get; private set; }

    /// The Space the engine installs the package in now and the profile it
    /// installs in, or null between installs, and whether it is the install's
    /// first, whose failure ends the install.
    public Guid? InstallingSpaceId { get; private set; }
    public Guid? InstallingProfile { get; private set; }
    public bool InstallingFirst { get; private set; }

    /// The question waiting on the person, by its prompt, and the question.
    public Guid? AskingPromptId { get; private set; }
    private ExtensionInstallQuestion? asked;

    /// The Spaces the question waiting on the person offered to copy the
    /// extension to when it was asked; none while nothing waits.
    public IReadOnlySet<Guid> Offered { get; private set; } = new HashSet<Guid>();

    /// The question the consent was given to, and whether it withholds site
    /// access, once the person or the import gave it.
    public (ExtensionInstallQuestion Question, bool WithholdsSiteAccess)? Consent { get; private set; }

    /// The Spaces still to install in, the first Space first.
    private readonly Queue<Guid> pending;
    private bool firstPending = true;

    /// The profiles this install put the extension in.
    private readonly HashSet<Guid> profiles = [];

    /// The install as the core publishes it.
    public ExtensionInstallState State => new(Id, SpaceId, ExtensionId, Stage, InstalledCount, Failure);

    #endregion

    #region Constructors

    public ExtensionInstall(Guid id, Engine engine, Guid spaceId, string extensionId, IReadOnlyList<Guid> copySpaceIds,
        bool preApproved, PromptOwner? owner = null) {
        Id = id;
        Engine = engine;
        SpaceId = spaceId;
        ExtensionId = extensionId;
        PreApproved = preApproved;
        Owner = owner;
        pending = new([spaceId, .. copySpaceIds]);
    }

    #endregion

    #region Actions - Spaces

    /// The engine downloaded the package.
    public void Downloaded() => HasPackage = true;

    /// Takes the next Space to install in, and whether it is the first.
    /// False once none is left.
    public bool TryNext(out Guid spaceId, out bool first) {
        first = firstPending;
        if (!pending.TryDequeue(out spaceId)) return false;
        firstPending = false;
        return true;
    }

    /// Whether this install already put the extension in `profileId`.
    public bool Holds(Guid profileId) => profiles.Contains(profileId);

    /// The engine installs the package in Space `spaceId`'s profile
    /// `profileId` now.
    public void Begin(Guid spaceId, Guid profileId, bool first) {
        InstallingSpaceId = spaceId;
        InstallingProfile = profileId;
        InstallingFirst = first;
    }

    /// The engine installed the package in the profile it installed in.
    public void Installed() {
        if (InstallingProfile is { } profile) profiles.Add(profile);
        InstalledCount++;
        Between();
    }

    /// The profile the engine installed in refused its copy, which leaves the
    /// others to go.
    public void Skipped() => Between();

    /// No Space is being installed in until the next one begins.
    private void Between() {
        InstallingSpaceId = null;
        InstallingProfile = null;
    }

    #endregion

    #region Actions - Consent

    /// The engine's question waits on the person, whose consent may copy the
    /// extension only to `offered`, the Spaces it offered when it asked.
    public void Ask(Guid promptId, ExtensionInstallQuestion question, IReadOnlyList<Guid> offered) {
        AskingPromptId = promptId;
        asked = question;
        Offered = offered.ToHashSet();
        Stage = ExtensionInstallStage.Asking;
    }

    /// The engine withdrew the question waiting on the person, so nothing
    /// waits on them and the package is being prepared again.
    public void Withdrawn() {
        AskingPromptId = null;
        asked = null;
        Offered = new HashSet<Guid>();
        Stage = ExtensionInstallStage.Downloading;
    }

    /// The person answered the question waiting on them: when they accepted,
    /// with whether it withholds site access and the Spaces the copies go to
    /// in place of those the install began with.
    public void Answer(bool accepted, bool withholdsSiteAccess, IReadOnlyList<Guid> copySpaceIds) {
        var question = asked;
        AskingPromptId = null;
        asked = null;
        if (!accepted || question is null) return;
        Approve(question, withholdsSiteAccess);
        pending.Clear();
        foreach (var spaceId in copySpaceIds) pending.Enqueue(spaceId);
    }

    /// The consent `question` was given, so the install goes on.
    public void Approve(ExtensionInstallQuestion question, bool withholdsSiteAccess) {
        Consent = (question, withholdsSiteAccess);
        Stage = ExtensionInstallStage.Installing;
    }

    #endregion

    #region Actions - Review

    /// How the consent `question` asks for, under `context`'s prompt, shows on
    /// the install's review, as the Mac's `BrowserChromeWebStoreInstallView`
    /// shows it (lines 18-113): the review as `Consenting` describes it; the
    /// Space it installs in and its version; the caution to install only
    /// what the person trusts; the access it asks for under its heading, as
    /// the engine words each permission, or that it asks for none; the choice
    /// to withhold its site access where the package allows it; and the
    /// copies `copies` offers.
    public PromptSurface ConsentSurface(ExtensionInstallQuestion question, PromptContext context,
        ExtensionCopyDestinationList copies, IReadOnlyList<ExtensionConsentDestination> destinations) =>
        new ExtensionConsentPrompt(Id, Consenting(question, context), question.Icon, ExtensionReviewLabel.InstallIn.Plain(),
            ExtensionReviewLabel.NamedSpace.Naming(context.Space), ExtensionReviewLabel.Version.Plain(),
            PromptLiteral.ExtensionVersion.Text(question.Version), ExtensionReviewLabel.Caution.Plain(),
            ExtensionReviewLabel.ReviewAccess.Plain(), ExtensionReviewLabel.AccessHeading.Plain(),
            question.Permissions.Count > 0
                ? [.. question.Permissions.Select(PromptLiteral.Permission.Text)]
                : [ExtensionReviewLabel.NoAccess.Plain()],
            question.CanWithholdSiteAccess ? ExtensionReviewLabel.Withhold.Plain() : null, question.WithholdsSiteAccess,
            ExtensionReviewLabel.ChooseCopies.Plain(), copies, destinations, ExtensionReviewLabel.VerifiedPackage.Plain());

    /// What the review shows while the package is on its way, as the Mac
    /// shows it while it prepares (lines 22, 31-39): headed Install
    /// Extension, saying it downloads the package until the engine has it
    /// and prepares it after, with Cancel, which stops the install from the
    /// review's window and answers Escape. How far the download got is the engine's to show.
    public PromptDisplay Preparing(PromptContext context) =>
        new(ExtensionReviewLabel.InstallExtension.Plain(),
            [(HasPackage ? ExtensionReviewLabel.Preparing : ExtensionReviewLabel.Downloading).Plain()], [Canceling(context)], Warns: false);

    /// What the review shows while its consent waits on the person: the
    /// consent's own display.
    public PromptDisplay Asking(PromptContext context) =>
        asked is { } question ? Consenting(question, context) : Preparing(context);

    /// What the review shows once the person consented, while the package
    /// goes into its Spaces, as the Mac shows it then (lines 79-111): the
    /// package's name and summary, with nothing to press while it installs.
    public PromptDisplay Adding(PromptContext context) =>
        Consent is { Question: var question } ? new(Named(question), Summary(question), [], Warns: false) : Preparing(context);

    /// The completed review, as the Mac states where the extension is ready
    /// and how many copies went in (lines 22, 40–48, 97–99).
    public PromptDisplay Completed(PromptContext context) {
        List<PromptText> paragraphs = [];
        if (context.SpaceName.Length > 0)
            paragraphs.Add(new PromptWordsWithPairText(ExtensionReviewLabel.ReadyIn,
                Consent is { Question: var question } && question.Name.Length > 0
                    ? PromptLiteral.ExtensionName.Text(question.Name) : ExtensionReviewLabel.Extension.Plain(),
                context.Space));
        if (InstalledCount > 1)
            paragraphs.Add(new PromptWordsWithCountText(ExtensionReviewLabel.AdditionalSpaces, InstalledCount - 1));
        return new(ExtensionReviewLabel.Installed.Plain(), paragraphs, [Acknowledging(context)], Warns: false);
    }

    /// The failed review, with the reason as the Mac presents it (lines
    /// 87–92) and an acknowledgement for the reviewing window.
    public PromptDisplay Failed(PromptContext context) {
        List<PromptText> paragraphs = Failure is { } failure ? [PromptLiteral.Message.Text(failure.Message)] : [];
        if (InstalledCount > 0)
            paragraphs.Add(new PromptWordsWithCountText(ExtensionReviewLabel.SpacesBeforeError, InstalledCount));
        var title = context.SpaceName.Length > 0 && Consent is { Question: var question }
            ? Named(question) : ExtensionReviewLabel.InstallExtension.Plain();
        return new(title, paragraphs, [Acknowledging(context)], Warns: true);
    }

    /// Done puts the ended result away from either Return or Escape.
    private PromptAction Acknowledging(PromptContext context) => new(ExtensionReviewLabel.Done.Plain(), AccessibilityTitle: null,
        IsDestructive: false, IsDefault: true, AnswersEscape: true, new PromptCommitMove(new CancelExtensionReview(context.Owner.WindowId, Id)));

    /// The review while `question` waits: headed by the package's name, or
    /// Install Extension for one that has none, with its summary where it has
    /// one; Cancel, which stops the install and answers Escape, then Add
    /// Extension, the default, which sends the access and the copies the
    /// person chose.
    private PromptDisplay Consenting(ExtensionInstallQuestion question, PromptContext context) =>
        new(Named(question), Summary(question), [
            Canceling(context),
            new(ExtensionReviewLabel.AddExtension.Plain(), AccessibilityTitle: null, IsDestructive: false, IsDefault: true,
                AnswersEscape: false, new PromptSubmitConsentMove(context.Owner.WindowId, context.PromptId))
        ], Warns: false);

    /// The button that stops the install from the review's window and
    /// answers Escape.
    private PromptAction Canceling(PromptContext context) => new(PromptLabel.Cancel.Plain(), AccessibilityTitle: null,
        IsDestructive: false, IsDefault: false, AnswersEscape: true, new PromptCommitMove(new CancelExtensionReview(context.Owner.WindowId, Id)));

    /// The package's name, or Install Extension for one that has none.
    private static PromptText Named(ExtensionInstallQuestion question) =>
        question.Name.Length > 0 ? PromptLiteral.ExtensionName.Text(question.Name) : ExtensionReviewLabel.InstallExtension.Plain();

    /// The package's summary, where it has one.
    private static IReadOnlyList<PromptText> Summary(ExtensionInstallQuestion question) =>
        question.Summary.Length > 0 ? [PromptLiteral.ExtensionSummary.Text(question.Summary)] : [];

    #endregion

    #region Actions - Ending

    /// The install ended: done, or failed for `failure`.
    public void End(ExtensionInstallFailure? failure) {
        Failure = failure;
        Stage = failure is null ? ExtensionInstallStage.Installed : ExtensionInstallStage.Failed;
        Between();
    }

    #endregion
}
