using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

/// The extensions of the person's Spaces: the one list each profile has, which
/// the device keeps, and the installs under way. Every change and install is
/// checked against its Space here before any engine hears of it: only a Space
/// of the person's own workspace, not locked, not being deleted and not a
/// private window's, where some engine runs extensions. The core owns the
/// list, which Spaces may change, where a copy may go and which consent
/// answers a later question; the engines own verification and execution.
///
/// An engine is a place the list runs in. The first that runs extensions
/// without having to start is the lead: a person's install goes there, and
/// what it says of an extension describes it. Every other engine follows: it
/// is told of changes only while it runs the profile, and catches up when it
/// next does. Nothing here ever starts an engine that can wait. Never synced.
internal sealed class Extensions(Device device, Engines engines, Prompts prompts, Pages pages, IIdSource ids, IClock clock) {
    #region Static Variables

    /// How long after an engine installed its copy an extension may still be
    /// opening its first-run page. Some wait a second or two before they do.
    private static readonly TimeSpan FirstRunLifetime = TimeSpan.FromSeconds(10);

    #endregion

    #region Variables

    /// The person's own workspace, whose Spaces keep extensions; empty while
    /// none is attached, which `Reachable` refuses first.
    internal Guid PersonalWorkspaceId => device.Persistent() is (var workspaceId, _) ? workspaceId : Guid.Empty;

    /// The installs under way, by install.
    private readonly Dictionary<Guid, ExtensionInstall> installs = [];

    /// Ended installs still showing their result for the reviewing window.
    private readonly Dictionary<Guid, ExtensionInstall> endedReviews = [];

    /// The profiles each engine has a page of, whose extensions it runs.
    private readonly HashSet<(EngineKind Engine, Guid ProfileId)> followed = [];

    /// The profiles each engine reported since it began running them.
    private readonly HashSet<(EngineKind Engine, Guid ProfileId)> heard = [];

    /// What each engine was asked since then and has not answered.
    private readonly Dictionary<(EngineKind Engine, Guid ProfileId, string ExtensionId), ExtensionRequests> requests = [];

    /// Where the package of each extension downloaded in this launch is.
    private readonly Dictionary<string, string> packages = new(StringComparer.Ordinal);

    /// The copies engines installed of extensions the person already had, by
    /// when each may last open its first-run page.
    private readonly Dictionary<(EngineKind Engine, Guid ProfileId, string ExtensionId), DateTimeOffset> firstRuns = [];

    /// The extensions the person added while another engine ran the profile
    /// too, until its copy opens a first-run page.
    private readonly HashSet<(Guid ProfileId, string ExtensionId)> unseen = [];

    /// The registered engines that run extensions, the lead first.
    private IReadOnlyList<Engine> Runners => [.. engines.All.Where(engine => engine.Supports(EngineCapability.Extensions))
        .OrderByDescending(engine => engine.Kind.RunsInApp).ThenByDescending(engine => engine.IsDefault)];

    /// The engine a person's install goes to first, or null where none runs
    /// extensions.
    internal Engine? Lead {
        get {
            Engine? best = null;
            foreach (var engine in engines.All) {
                if (!engine.Supports(EngineCapability.Extensions)) continue;
                if (best is null
                    || engine.Kind.RunsInApp && !best.Kind.RunsInApp
                    || engine.Kind.RunsInApp == best.Kind.RunsInApp && engine.IsDefault && !best.IsDefault)
                    best = engine;
            }
            return best;
        }
    }

    #endregion

    #region Actions - Intents

    /// Runs one extension intent, publishing what it changed to `changes` and
    /// handing the engine commands it causes to `issue`.
    public void Handle(ExtensionIntent intent, ChangeFeed changes, Action<Engine, EngineCommand> issue) =>
        intent.Apply(this, changes, issue);

    #endregion

    #region Actions - Reports

    /// Applies what an engine reported about extensions.
    public void Report(ExtensionEvent report, Engine engine, ChangeFeed changes, Action<Engine, EngineCommand> issue) =>
        report.Apply(this, engine, changes, issue);

    #endregion

    #region Actions - Access

    /// The Space `spaceId` names, with the lead engine, when the Space's
    /// extensions may change. Refused with `UnknownSpace` for a Space the
    /// person's own workspace does not hold, `SpaceIsPrivate` for a private
    /// window's, `SpaceBeingDeleted`, `SpaceLocked` while it or a Space it
    /// shares its profile with is locked, and `NoExtensionEngine` where no
    /// registered engine runs extensions.
    internal (SpaceState Space, Engine Engine) Reachable(Guid spaceId) =>
        Reach(spaceId, out var refusal) ?? throw new Rejected(refusal!);

    /// The refusal `Reachable` would throw for `spaceId`, or null when the
    /// Space's extensions may change.
    internal Rejection? Refusal(Guid spaceId) => Reach(spaceId, out var refusal) is null ? refusal : null;

    /// The Space and engine `Reachable` answers, or null with the rule that
    /// refuses them.
    private (SpaceState Space, Engine Engine)? Reach(Guid spaceId, out Rejection? refusal) {
        var workspace = device.Persistent()?.Authority;
        var space = workspace?.Current.Space(spaceId);
        var engine = Lead;
        refusal = workspace is null || space is null
            ? device.IsPrivate(spaceId) ? new SpaceIsPrivate(spaceId) : new UnknownSpace(spaceId)
            : workspace.IsDeleting(spaceId) ? new SpaceBeingDeleted(spaceId)
            : workspace.IsLocked(space) ? new SpaceLocked(spaceId)
            : engine is null ? new NoExtensionEngine()
            : null;
        return refusal is null ? (space!, engine!) : null;
    }

    /// Whether one of the person's own Spaces browses with `profileId`.
    private bool IsPersonal(Guid profileId) =>
        device.Persistent()?.Authority.Current.Spaces.Any(space => space.ProfileId == profileId) == true;

    /// Whether `engine` runs `profileId`'s extensions now, or could without
    /// starting: it runs in the app itself, it is the app's only engine, or
    /// it has a page of the profile open.
    private bool Runs(Engine engine, Guid profileId) =>
        engine.Kind.RunsInApp || !device.Platform.SupportsMultipleEngines || followed.Contains((engine.Kind, profileId));

    #endregion

    #region Actions - Listing

    /// The extension `extensionId` of `profileId`, or null.
    internal InstalledExtension? Extension(Guid profileId, string extensionId) => device.Extensions(profileId).Extension(extensionId);

    /// Whether `profileId` has `extensionId`.
    private bool Has(Guid profileId, string extensionId) => Extension(profileId, extensionId) is not null;

    /// Publishes `profileId`'s list, and asks what each engine keeps that runs
    /// the profile, or that has never said, so what it kept from before the
    /// list is taken in. An engine that waits to start answers from its disk.
    internal void List(Guid profileId, ChangeFeed changes, Action<Engine, EngineCommand> issue) {
        var library = device.Extensions(profileId);
        if (library.IsKnown) Publish(profileId, changes);
        foreach (var engine in Runners)
            if (Runs(engine, profileId) || !library.Met.Contains(engine.Kind)) issue(engine, new ListEngineExtensions(profileId));
    }

    /// Asks each engine that began running one of the person's profiles what
    /// it keeps there, so it catches up, and forgets what was asked of one
    /// that let go of its last page of a profile. The caller holds the lock.
    internal void Follow(Action<Engine, EngineCommand> issue) {
        // A page its engine has not made yet may wait for the engine to start,
        // and until then the engine answers only from what it left on disk.
        var hosting = new HashSet<(Engine Engine, Guid ProfileId)>();
        var running = new HashSet<(EngineKind Engine, Guid ProfileId)>();
        foreach (var page in pages.All)
            if (page.Phase == PagePhase.Live && page.Engine.Supports(EngineCapability.Extensions) && IsPersonal(page.ProfileId)) {
                hosting.Add((page.Engine, page.ProfileId));
                running.Add((page.Engine.Kind, page.ProfileId));
            }
        List<(EngineKind Engine, Guid ProfileId)>? dropped = null;
        foreach (var place in followed)
            if (!running.Contains(place)) (dropped ??= []).Add(place);
        if (dropped is not null) {
            foreach (var place in dropped) {
                followed.Remove(place);
                if (place.Engine.RunsInApp || !device.Platform.SupportsMultipleEngines) continue;
                heard.Remove(place);
                List<(EngineKind Engine, Guid ProfileId, string ExtensionId)>? stale = null;
                foreach (var key in requests.Keys)
                    if ((key.Engine, key.ProfileId) == place) (stale ??= []).Add(key);
                if (stale is not null)
                    foreach (var key in stale) requests.Remove(key);
            }
        }
        foreach (var (engine, profileId) in hosting)
            if (followed.Add((engine.Kind, profileId))) issue(engine, new ListEngineExtensions(profileId));
    }

    /// Takes in what `engine` reported it keeps for `profileId`, publishes the
    /// list, and has each running engine catch up with it.
    internal void Record(Engine engine, Guid profileId, IReadOnlyList<InstalledExtension> extensions, ChangeFeed changes,
        Action<Engine, EngineCommand> issue) {
        if (!IsPersonal(profileId)) return;
        bool isFirst = !Runs(engine, profileId) || heard.Add((engine.Kind, profileId));
        var library = device.Extensions(profileId)
            .Hearing(engine.Kind, extensions, isFirst, Lead?.Kind, extensionId => Requests(engine, profileId, extensionId));
        foreach (var (extensionId, package) in packages)
            library = library.Changing(extensionId, extension => extension with { Package = package });
        Keep(profileId, library, changes, issue);
    }

    /// Keeps `library` as `profileId`'s, publishes it, and has each running
    /// engine catch up with it.
    private void Keep(Guid profileId, ExtensionLibrary library, ChangeFeed changes, Action<Engine, EngineCommand> issue) {
        device.KeepExtensions(profileId, library);
        Publish(profileId, changes);
        foreach (var engine in Runners.Where(engine => Runs(engine, profileId))) CatchUp(engine, profileId, issue);
    }

    /// Publishes `profileId`'s list when one of the person's own Spaces
    /// browses with it and no locked Space does, since a locked Space's
    /// extensions are its grant's to reveal.
    private void Publish(Guid profileId, ChangeFeed changes) {
        if (IsPersonal(profileId) && device.LockedSpace(profileId) is null)
            changes.Publish(new InstalledExtensionsChanged(profileId, device.Extensions(profileId).Listed(engines.All)));
    }

    #endregion

    #region Actions - Catching up

    private ExtensionRequests Requests(Engine engine, Guid profileId, string extensionId) {
        var key = (engine.Kind, profileId, extensionId);
        if (!requests.TryGetValue(key, out var asked)) requests[key] = asked = new();
        return asked;
    }

    /// Asks `engine`, which runs `profileId`, for each thing its copies differ
    /// from the list in, once it said what it keeps. Site access comes before
    /// anything turns on, so an extension never runs with more than the
    /// person allows.
    private void CatchUp(Engine engine, Guid profileId, Action<Engine, EngineCommand> issue) {
        if (!heard.Contains((engine.Kind, profileId))) return;
        foreach (var kept in device.Extensions(profileId).Extensions) {
            var asked = Requests(engine, profileId, kept.Id);
            if (kept.IsMissing(engine.Kind)) {
                if (!asked.Install) Carry(kept, engine, profileId, asked, issue);
                continue;
            }
            if (kept.Place(engine.Kind) is not { State: not ExtensionPlaceState.Refused } place) continue;
            if (place.State == ExtensionPlaceState.Removing) {
                if (!asked.Removal) issue(engine, new ChangeEngineExtension(profileId, kept.Id, ExtensionChange.Remove));
                asked.Removal = true;
                continue;
            }
            asked.Removal = false;
            var chosen = kept.Extension;
            if (chosen.SiteAccess is { } access && place.SiteAccess is { } known && !access.Equals(known) && !asked.SiteAccess) {
                asked.SiteAccess = true;
                issue(engine, new SetEngineExtensionSites(profileId, kept.Id, access));
            }
            if (chosen.Enabled != place.Enabled && !asked.Enabled) {
                asked.Enabled = true;
                issue(engine, new ChangeEngineExtension(profileId, kept.Id,
                    chosen.Enabled ? ExtensionChange.Enable : ExtensionChange.Disable));
            }
            if (chosen.Pinned != place.Pinned && !asked.Pinned) {
                asked.Pinned = true;
                issue(engine, new ChangeEngineExtension(profileId, kept.Id, chosen.Pinned ? ExtensionChange.Pin : ExtensionChange.Unpin));
            }
        }
    }

    /// Has `engine` install the extension the profile already has, from the
    /// package another engine downloaded where there is one. The person
    /// allowed the extension when they added it, so nobody is asked again. A
    /// failure other than a refusal is tried again the next time the engine
    /// begins running the profile.
    private void Carry(LibraryExtension kept, Engine engine, Guid profileId, ExtensionRequests asked, Action<Engine, EngineCommand> issue) {
        var space = device.Persistent()?.Authority.Current.Spaces
            .FirstOrDefault(space => space.ProfileId == profileId && Reach(space.Id, out _) is not null);
        if (space is null) return;
        asked.Install = true;
        var install = new ExtensionInstall(ids.Next(), engine, space.Id, kept.Id, [], preApproved: true) {
            CarriedAccess = kept.Extension.SiteAccess ?? ExtensionSiteAccess.Everywhere
        };
        installs.Add(install.Id, install);
        issue(engine, new DownloadExtension(install.Id, profileId, kept.Id, kept.Package));
    }

    /// `install`'s engine has its copy in `profileId`, and the extension there
    /// starts as one just added.
    internal void Installed(ExtensionInstall install, Guid profileId) {
        install.Installed();
        if (install.IsCarried) firstRuns[(install.Engine.Kind, profileId, install.ExtensionId)] = clock.Now + FirstRunLifetime;
        else if (followed.Any(place => place.ProfileId == profileId && place.Engine != install.Engine.Kind))
            unseen.Add((profileId, install.ExtensionId));
    }

    /// Whether `url`, which an extension opened in `profileId` by itself, is
    /// the first-run page of one that only reached `engine` now. An extension
    /// has to start there as one just added, with nothing stored, but the
    /// person added it before and has seen that page. One they added a moment
    /// ago opens it once, where no other engine did. An extension's own page
    /// names it; a web page may be any arriving one's.
    internal bool RepeatsFirstRun(EngineKind engine, Guid profileId, string url) {
        string? named = Uri.TryCreate(url, UriKind.Absolute, out var page) && page.Scheme.EndsWith("-extension", StringComparison.Ordinal)
            ? page.Host : null;
        var installing = installs.Values
            .Where(install => install.IsCarried && install.Engine.Kind == engine && install.InstallingProfile == profileId)
            .Select(install => install.ExtensionId);
        var arriving = firstRuns.Where(run => run.Key.Engine == engine && run.Key.ProfileId == profileId && run.Value >= clock.Now)
            .Select(run => run.Key.ExtensionId).Concat(installing).Where(extensionId => named is null || extensionId == named).ToArray();
        return arriving.Length > 0 && (!arriving.Any(extensionId => unseen.Remove((profileId, extensionId))) || Shows(profileId, url));
    }

    /// Whether a tab of `profileId` is on the site of `url`.
    private bool Shows(Guid profileId, string url) =>
        new WebAddress(url).Origin is { } site && device.Persistent()?.Authority.Current.Spaces
            .Where(space => space.ProfileId == profileId).SelectMany(space => space.Tabs)
            .Any(tab => tab.Url is { } address && new WebAddress(address).Origin == site) == true;

    /// Changes the extension `extensionId` of Space `spaceId`'s profile as
    /// `change` leaves it. Refused as `Reachable` refuses the Space, with
    /// `UnknownExtension` for one the profile does not have and
    /// `ExtensionNotChangeable` for one the person may not change.
    internal void Change(Guid spaceId, string extensionId, Func<LibraryExtension, LibraryExtension?> change, ChangeFeed changes,
        Action<Engine, EngineCommand> issue) {
        var (space, _) = Reachable(spaceId);
        var extension = Extension(space.ProfileId, extensionId) ?? throw new Rejected(new UnknownExtension(extensionId));
        if (!extension.Changeable) throw new Rejected(new ExtensionNotChangeable(extensionId));
        var library = device.Extensions(space.ProfileId).Changing(extensionId, change);
        if (library.Extensions.Find(kept => kept.Id == extensionId) is { } kept)
            foreach (var engine in Runners)
                Requests(engine, space.ProfileId, extensionId).Renew(kept.Place(engine.Kind), kept.Extension,
                    isInstalling: installs.Values.Any(install => install.IsCarried && install.ExtensionId == extensionId
                        && ReferenceEquals(install.Engine, engine)));
        Keep(space.ProfileId, library, changes, issue);
    }

    /// Moves the extension `extensionId` in Space `spaceId`'s toolbar to just
    /// before `beforeExtensionId`, or last. An engine that shows its own pins
    /// follows.
    internal void Move(Guid spaceId, string extensionId, string? beforeExtensionId, ChangeFeed changes,
        Action<Engine, EngineCommand> issue) {
        var (space, _) = Reachable(spaceId);
        if (!Has(space.ProfileId, extensionId)) throw new Rejected(new UnknownExtension(extensionId));
        if (extensionId == beforeExtensionId) return;
        Keep(space.ProfileId, device.Extensions(space.ProfileId).Moving(extensionId, beforeExtensionId), changes, issue);
        foreach (var engine in Runners.Where(engine => heard.Contains((engine.Kind, space.ProfileId))))
            issue(engine, new MoveEngineExtensionPin(space.ProfileId, extensionId, beforeExtensionId));
    }

    #endregion

    #region Actions - Copies

    /// The Spaces a copy of `extensionId` from `source` may go to: one for
    /// each profile other than `source`'s, a group's primary standing for the
    /// group, of a Space within reach, and none whose profile already has the
    /// extension.
    internal ExtensionCopyDestinationList Destinations(SpaceState source, string extensionId) {
        var targets = CopyTargets(source);
        return new([.. targets.Where(space => !Has(space.ProfileId, extensionId)).Select(space => space.Id)],
            Listed: targets.All(space => device.Extensions(space.ProfileId).IsKnown));
    }

    /// One Space for each profile a copy from `source` could go to: the
    /// person's own Spaces within reach that browse with another profile,
    /// each group's primary in place of its Sub-Spaces, in the order the
    /// workspace keeps them.
    private IReadOnlyList<SpaceState> CopyTargets(SpaceState source) {
        if (device.Persistent()?.Authority is not { } workspace) return [];
        return [.. workspace.Current.Spaces
            .Where(space => space.ProfileId != source.ProfileId && !workspace.IsDeleting(space.Id) && !workspace.IsLocked(space))
            .GroupBy(space => space.ProfileId)
            .Select(group => group.FirstOrDefault(space => space.OwnProfileId == space.ProfileId) ?? group.First())];
    }

    #endregion

    #region Actions - Installs

    /// The install `installId` names while it runs on `engine`, or null.
    internal ExtensionInstall? Running(Guid installId, Engine engine) =>
        installs.TryGetValue(installId, out var install) && ReferenceEquals(install.Engine, engine) ? install : null;

    /// Starts `install`: the engine lists every profile it may go to, so the
    /// copies can tell which already have the extension, and downloads the
    /// package through the first Space's profile. A repeated install changes
    /// nothing.
    internal void Start(ExtensionInstall install, SpaceState source, ChangeFeed changes, Action<Engine, EngineCommand> issue) {
        if (endedReviews.ContainsKey(install.Id) || !installs.TryAdd(install.Id, install)) return;
        foreach (var profileId in CopyTargets(source).Select(space => space.ProfileId).Prepend(source.ProfileId))
            issue(install.Engine, new ListEngineExtensions(profileId));
        issue(install.Engine, new DownloadExtension(install.Id, source.ProfileId, install.ExtensionId));
        changes.Publish(new ExtensionInstallChanged(install.State));
    }

    /// Installs the package in the next Space `install` goes to, or ends it
    /// once none is left. The first Space must still be within reach; a copy
    /// leaves out a Space out of reach now, a profile the install already
    /// put the extension in, and one that already has it, as a pre-approved
    /// install does for its first Space too.
    internal void Advance(ExtensionInstall install, ChangeFeed changes, Action<Engine, EngineCommand> issue) {
        while (install.TryNext(out var spaceId, out var first)) {
            if (Reach(spaceId, out _)?.Space is not { } space) {
                if (!first) continue;
                End(install, ExtensionInstallFailure.SpaceUnavailable, changes, issue);
                return;
            }
            if (install.Holds(space.ProfileId)
                || (!first || install.PreApproved) && !install.IsCarried && Has(space.ProfileId, install.ExtensionId)
                || !first && !StillOffers(install, space)) continue;
            install.Begin(space.Id, space.ProfileId, first);
            issue(install.Engine, new InstallExtensionPackage(install.Id, space.ProfileId));
            return;
        }
        End(install, failure: null, changes, issue);
    }

    /// The copies `chosen` names that `install` may make: for a review a
    /// window shows, only the Spaces its consent offered when it was asked,
    /// each once, whatever may take a copy since; for an
    /// install `InstallExtension` began, every one, as each is checked when
    /// its turn comes.
    private IReadOnlyList<Guid> Chosen(ExtensionInstall install, IReadOnlyList<Guid> chosen) =>
        install.Owner is null ? chosen : [.. chosen.Where(install.Offered.Contains).Distinct()];

    /// The copies a review's consent shows now: those it offered when it was
    /// asked that may still take a copy. A Space that could take one only
    /// since is not shown, and an answer naming it makes no copy there.
    private ExtensionCopyDestinationList Offering(ExtensionInstall install) {
        var now = Copies(install);
        return now with { SpaceIds = [.. now.SpaceIds.Where(install.Offered.Contains)] };
    }

    /// Whether a review a window shows may still copy its extension to
    /// `space`, which its source Space's copies may go to now. An install
    /// `InstallExtension` began is checked only as `Advance` checks every
    /// copy.
    private bool StillOffers(ExtensionInstall install, SpaceState space) =>
        install.Owner is null
        || Reach(install.SpaceId, out _)?.Space is { } source && CopyTargets(source).Any(target => target.Id == space.Id);

    /// Forgets the question each review a window shows asked once its engine
    /// withdrew it, so nothing later declines a question no engine waits on,
    /// and the review shows that the package is being prepared again. An
    /// install `InstallExtension` began keeps what it asked, as it always has.
    internal void Unasked(ChangeFeed changes) {
        foreach (var install in installs.Values)
            if (install.Owner is not null && install.AskingPromptId is { } promptId && !prompts.WaitingPrompts.ContainsKey(promptId)) {
                install.Withdrawn();
                changes.Publish(new ExtensionInstallChanged(install.State));
            }
    }

    /// Refuses a bare start of the install `installId` names with
    /// `ExtensionInstallNeedsReview` where the platform installs only through
    /// a review a window shows. `BeginExtensionReview`
    /// reaches `Review` itself and never comes here.
    internal void RequireBare(Guid installId) {
        if (device.Platform.Prompts.AnswersOnlyThroughWindows) throw new Rejected(new ExtensionInstallNeedsReview(installId));
    }

    /// The install `installId` names while it runs, or null.
    internal ExtensionInstall? Running(Guid installId) => installs.GetValueOrDefault(installId);

    /// The engine asks whether to install `question`'s package for `install`.
    /// A copy whose question asks for the consent already given is answered
    /// with it, and any other declined; a pre-approved install takes its
    /// first question as its consent; otherwise the person is asked.
    internal void Ask(ExtensionInstall install, Guid promptId, ExtensionInstallQuestion question, ChangeFeed changes,
        Action<Engine, EngineCommand> issue) {
        if (install.Consent is { } consent) {
            issue(install.Engine,
                new SettleExtensionInstall(promptId, question.IsCoveredBy(consent.Question), consent.WithholdsSiteAccess));
            return;
        }
        if (install.PreApproved) {
            bool withholds = install.CarriedAccess?.OnlyOnSites ?? question.WithholdsSiteAccess;
            install.Approve(question, withholds);
            issue(install.Engine, new SettleExtensionInstall(promptId, Accepted: true, withholds));
            Publish(install, changes);
            return;
        }
        var declining = new SettleExtensionInstall(promptId, Accepted: false, WithholdsSiteAccess: false);
        if (!prompts.Raised(install.Engine, promptId, pageId: null, question, declining, issue,
                context => ConsentSurface(install, question, context), owner: install.Owner)) return;
        install.Ask(promptId, question, Copies(install).SpaceIds);
        changes.Publish(new ExtensionInstallAsked(promptId, install.Id, question));
        changes.Publish(new ExtensionInstallChanged(install.State));
    }

    /// The person's answer to the question an install waits on. Refused with
    /// `UnknownPrompt` for a prompt that no longer waits, and
    /// `PromptAnswerMismatch` for one that asks something else. When they
    /// accept, the copies go to `CopySpaceIds`, each checked when its turn
    /// comes.
    internal void Answer(AnswerExtensionInstall answer, ChangeFeed changes, Action<Engine, EngineCommand> issue) {
        prompts.Answer<ExtensionInstallQuestion>(answer.PromptId,
            new SettleExtensionInstall(answer.PromptId, answer.Accepted, answer.WithholdsSiteAccess), changes, issue);
        if (installs.Values.FirstOrDefault(install => install.AskingPromptId == answer.PromptId) is not { } asking) return;
        asking.Answer(answer.Accepted, answer.WithholdsSiteAccess, Chosen(asking, answer.CopySpaceIds));
        changes.Publish(new ExtensionInstallChanged(asking.State));
    }

    /// Ends `install`, done when `failure` is null: a question it still waits
    /// on is declined, the engine discards its package, and the core
    /// publishes how it ended.
    internal void End(ExtensionInstall install, ExtensionInstallFailure? failure, ChangeFeed changes,
        Action<Engine, EngineCommand> issue, bool reviewDismissed = false) {
        if (!installs.Remove(install.Id)) return;
        if (install.AskingPromptId is { } promptId) {
            prompts.Settle(promptId, changes);
            issue(install.Engine, new SettleExtensionInstall(promptId, Accepted: false, WithholdsSiteAccess: false));
        }
        install.End(failure);
        if (!reviewDismissed && device.Platform.ExtensionReviews.KeepsEnded && install.Owner is { } owner
            && device.OpenWindow(owner.WindowId)?.WorkspaceId == owner.WorkspaceId)
            endedReviews.Add(install.Id, install);
        issue(install.Engine, new EndExtensionInstall(install.Id));
        Publish(install, changes);
    }

    /// Publishes how `install` stands, unless it only brings an engine level
    /// with the list, which is not the person's to follow.
    private static void Publish(ExtensionInstall install, ChangeFeed changes) {
        if (!install.IsCarried) changes.Publish(new ExtensionInstallChanged(install.State));
    }

    /// The package of `install` is at `package`, where any engine may install
    /// the extension from.
    internal void Downloaded(ExtensionInstall install, string? package) {
        install.Downloaded();
        if (package is not null) packages[install.ExtensionId] = package;
    }

    /// `install`'s engine could not run the package the person allowed. True
    /// when another engine may run it, which the list then keeps it for, or
    /// when the list already has it and now knows this engine cannot.
    internal bool KeepsRefused(ExtensionInstall install, Guid profileId, ChangeFeed changes, Action<Engine, EngineCommand> issue) {
        if (install.Consent is not { } consent) return false;
        var library = device.Extensions(profileId);
        if (install.IsCarried) {
            Keep(profileId, library.Changing(install.ExtensionId, kept => kept.Refusing(install.Engine.Kind)), changes, issue);
            return true;
        }
        if (Runners.Count < 2) return false;
        library = library.Keeping(consent.Question, consent.WithholdsSiteAccess, install.Engine.Kind);
        if (packages.TryGetValue(install.ExtensionId, out string? package))
            library = library.Changing(install.ExtensionId, kept => kept with { Package = package });
        Keep(profileId, library, changes, issue);
        return true;
    }

    /// Stops the install `installId` names, as the person canceling it. One
    /// that already ended changes nothing.
    internal void Cancel(Guid installId, ChangeFeed changes, Action<Engine, EngineCommand> issue) {
        if (installs.GetValueOrDefault(installId) is { } install)
            End(install, ExtensionInstallFailure.Canceled, changes, issue, reviewDismissed: true);
    }

    /// Ends each install whose first Space went out of reach before it was
    /// done, as a Space that locked or began to be deleted. A copy whose Space
    /// went out of reach is skipped and the install moves on, as a copy that
    /// failed is. The engine finishes an install it already began, and the
    /// core ignores it. Then each review ends as `PruneReviews` ends it.
    public void Prune(ChangeFeed changes, Action<Engine, EngineCommand> issue) {
        if (installs.Count > 0) {
            foreach (var install in installs.Values.ToArray()) {
                var sourceGone = install.InstalledCount == 0 && Reach(install.SpaceId, out _) is null;
                var targetGone = install.InstallingSpaceId is { } target && Reach(target, out _) is null;
                if (sourceGone || targetGone && install.InstallingFirst) {
                    End(install, ExtensionInstallFailure.SpaceUnavailable, changes, issue);
                } else if (targetGone) {
                    install.Skipped();
                    Advance(install, changes, issue);
                }
            }
        }
        PruneReviews(changes, issue);
    }

    /// Cancels each review the person has not consented to yet whose window
    /// closed, or whose store listing's page went or moved to another window
    /// or Space; after consent the install finishes the copies
    /// the person chose. Only an install `BeginExtensionReview` began has a
    /// review: one `InstallExtension` begins has no owner, and nothing here
    /// touches it.
    public void PruneReviews(ChangeFeed changes, Action<Engine, EngineCommand> issue) {
        if (installs.Count > 0) {
            List<ExtensionInstall>? canceling = null;
            foreach (var install in installs.Values)
                if (install.Consent is null && install.Owner is { } owner && !Reviewable(owner))
                    (canceling ??= []).Add(install);
            if (canceling is not null)
                foreach (var install in canceling)
                    End(install, ExtensionInstallFailure.Canceled, changes, issue, reviewDismissed: true);
        }
        if (endedReviews.Count > 0) {
            List<Guid>? expired = null;
            foreach (var (id, install) in endedReviews)
                if (install.Owner is { } owner && (device.OpenWindow(owner.WindowId)?.WorkspaceId != owner.WorkspaceId
                    || device.Platform.ExtensionReviews.ProtectsEndedReviewSpaces && ReviewSpaceIsGone(owner)))
                    (expired ??= []).Add(id);
            if (expired is not null)
                foreach (var id in expired) endedReviews.Remove(id);
        }
    }

    /// Whether the review's Space has gone or is leaving its workspace.
    private bool ReviewSpaceIsGone(PromptOwner owner) =>
        device.Attached(owner.WorkspaceId) is not { } workspace || workspace.Current.ViewedSpace(owner.SpaceId) is null
        || workspace.IsDeleting(owner.SpaceId);

    /// Whether a review `owner` holds may still be answered: its window is
    /// open, and its store listing's page, where it began on one, is still in
    /// that window and Space.
    private bool Reviewable(PromptOwner owner) =>
        device.OpenWindow(owner.WindowId) is not null
        && (!device.Platform.ExtensionReviews.ListsAcrossSpaces || device.OpenWindow(owner.WindowId)?.WorkspaceId == owner.WorkspaceId)
        && (owner.PageId is not { } pageId || prompts.Asking(pageId) is { } page && owner.StillHolds(page));

    #endregion

    #region Actions - Reviews

    /// Starts `install` for the review its owner holds: the window `WindowId`
    /// names, over the person's own workspace, and, where it began on a store
    /// listing, that listing's page, which must be in that window and Space. Refused with `WindowNotOpen`, and with
    /// `ExtensionReviewPageMismatch` for a page that does not.
    internal void Review(ExtensionInstall install, SpaceState source, ChangeFeed changes, Action<Engine, EngineCommand> issue) {
        var owner = install.Owner!;
        if (device.OpenWindow(owner.WindowId) is not { } window || window.WorkspaceId != owner.WorkspaceId)
            throw new Rejected(new WindowNotOpen(owner.WindowId));
        if (owner.PageId is { } pageId && !Reviewable(owner)) throw new Rejected(new ExtensionReviewPageMismatch(pageId));
        Start(install, source, changes, issue);
    }

    /// The reviews `window` lists. Windows puts a waiting consent first,
    /// with other reviews listed oldest first.
    internal IEnumerable<RoutedExtensionReview> Reviews(PromptWindow window) =>
        installs.Values.Where(install => install.Owner is { } owner && window.Lists(owner))
            .Concat(endedReviews.Values.Where(install => install.Owner is { } owner && ListsEndedReview(window, owner)))
            .OrderByDescending(install => device.Platform.ExtensionReviews.PrioritizesWaiting
                && install.AskingPromptId is { } promptId && prompts.WaitingPrompts.ContainsKey(promptId))
            .ThenBy(install => install.Arrival)
            .Select(install => new RoutedExtensionReview(install.Owner!.WindowId, install.Owner.SpaceId,
                install.Owner.PageId, install.State,
                install.Stage.Review(install, window.Context(install.AskingPromptId ?? install.Id, install.Owner, address: null))));

    /// Finished reviews belong to the window and honor the Space's access on Windows.
    private bool ListsEndedReview(PromptWindow window, PromptOwner owner) =>
        device.Platform.ExtensionReviews.ProtectsEndedReviewSpaces ? window.Lists(owner) : window.IsReviewWindow(owner);

    /// Puts away a finished review only from the window that lists it.
    internal bool Acknowledge(Guid installId, PromptWindow window, ChangeFeed changes) {
        if (!endedReviews.TryGetValue(installId, out var install)) return false;
        if (install.Owner is not { } owner || !ListsEndedReview(window, owner))
            throw new Rejected(new ExtensionReviewNotInWindow(installId, window.Id));
        endedReviews.Remove(installId);
        changes.Publish(new PromptSettled(installId));
        return true;
    }

    /// Describes the consent and names only the copy destinations it offers.
    private PromptSurface ConsentSurface(ExtensionInstall install, ExtensionInstallQuestion question, PromptContext context) {
        var copies = Offering(install);
        var spaces = device.Persistent()?.Authority.Current;
        IReadOnlyList<ExtensionConsentDestination> destinations = [];
        if (device.Platform.ExtensionReviews.ListsAcrossSpaces && spaces is not null)
            destinations = [.. copies.SpaceIds
                .Select(id => spaces.ViewedSpace(id))
                .OfType<SpaceState>()
                .Select(space => new ExtensionConsentDestination(space.Id, PromptLiteral.SpaceName.Text(space.Settings.Name)))];
        return install.ConsentSurface(question, context, copies, destinations);
    }

    /// The Spaces a copy of `install`'s extension may go to now, or none
    /// while its first Space is out of reach.
    private ExtensionCopyDestinationList Copies(ExtensionInstall install) =>
        Reach(install.SpaceId, out _)?.Space is { } source
            ? Destinations(source, install.ExtensionId) : new([], Listed: false);

    #endregion
}
