using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

/// The questions waiting on the person. An engine raises each one, and the
/// core answers a site's permission request from its Space's choices when they
/// hold one, publishing only what the person must answer. A prompt settles
/// once: the person answers it, its engine withdraws it, or its page goes,
/// moves to another engine, or moves to another window or Space, which the
/// engine still waiting hears as the question's refusal. An answer passes to
/// the engine that asked and is never kept, so a credential that answers a
/// server is in no state, change or saved file. Never saved or synced.
internal sealed class Prompts(Device device, Pages pages) {
    #region Types

    /// A prompt waiting on the person: the engine that asked it, the page that
    /// asked or none for one the engine asks itself, the question, which says
    /// what kind of answer it takes, who it belongs to, the settlement that
    /// refuses it, how it is described in its window, and the address of the
    /// page that asked it. `Arrival` orders it among every prompt waiting.
    internal sealed record Waiting(Engine Engine, Guid? PageId, PromptQuestion Question, PromptOwner? Owner, EngineCommand Declining,
        Func<PromptContext, PromptSurface> Describe, string? Address, bool AsksToLeavePage) {
        public long Arrival { get; } = NextArrival();

        /// Which of its page's documents asked, or null when no page did.
        public long? Document { get; init; }
    }

    #endregion

    #region Static Variables

    /// How many prompts have been asked, which orders them.
    private static long arrivals;

    #endregion

    #region Variables

    private readonly Dictionary<Guid, Waiting> waiting = [];

    /// The prompts waiting on the person.
    internal Dictionary<Guid, Waiting> WaitingPrompts => waiting;

    #endregion

    #region Actions - Reports

    /// Applies an engine's prompt report. A question from a page the core does
    /// not host on that engine is declined at once, and a permission request
    /// the Space's choices answer is answered without asking.
    public void Report(PromptEvent report, Engine engine, ChangeFeed changes, Action<Engine, EngineCommand> issue) =>
        report.Apply(this, engine, changes, issue);

    /// Answers whether a question waits on the person now. A repeated report
    /// changes nothing; a question from a hidden page, which nobody can answer,
    /// or from a page the core does not host on that engine is declined with `declining`, and one `answered` answers from
    /// the page's Space is answered, both at once and without asking. A page's
    /// question belongs to the page's workspace, window and Space as they are
    /// now; a question no page asks belongs to `owner`, or to nobody. Its
    /// window describes it with `describe`.
    internal bool Raised(Engine engine, Guid promptId, Guid? pageId, PromptQuestion question, EngineCommand declining,
        Action<Engine, EngineCommand> issue, Func<PromptContext, PromptSurface> describe, Func<Page, EngineCommand?>? answered = null,
        PromptOwner? owner = null, bool asksToLeavePage = false) {
        if (waiting.ContainsKey(promptId)) return false;
        var page = Asking(pageId);
        if (pageId is not null && (page is null || page.IsHidden || !ReferenceEquals(page.Engine, engine))) {
            issue(engine, declining);
            return false;
        }
        if (page is not null && answered?.Invoke(page) is { } answer) {
            issue(engine, answer);
            return false;
        }
        waiting[promptId] = page is null
            ? new(engine, pageId, question, owner, declining, describe, Address: null, asksToLeavePage)
            : new(engine, pageId, question, PromptOwner.Of(page), declining, describe, page.DocumentAddress ?? page.Live.Url, asksToLeavePage) { Document = page.Documents };
        return true;
    }

    /// The next prompt's place among every prompt asked.
    internal static long NextArrival() => Interlocked.Increment(ref arrivals);

    #endregion

    #region Actions - Pages

    /// Settles each prompt whose page is gone, no longer holds its engine
    /// page, or moved to another engine: the engine that asked closes that
    /// page and what it asked with it, so it hears nothing. Where the platform
    /// `RefusesStrandedPagePrompts`, a prompt whose page moved to another
    /// workspace, window or Space, or whose window closed, settles too, and
    /// the engine, which still waits, hears the question's refusal; one whose
    /// engine's binding retired settles, since no engine waits. Elsewhere such
    /// a prompt goes on waiting as it always has, and belongs where its page
    /// lives now. A page of a Space that locked, or whose Space now has a
    /// choice of its own for the question, lets go of the answer it held.
    public void Prune(ChangeFeed changes, Action<Engine, EngineCommand> issue) {
        ArgumentNullException.ThrowIfNull(changes);
        ArgumentNullException.ThrowIfNull(issue);
        foreach (var (id, prompt) in waiting.ToArray()) {
            if (prompt.PageId is null) continue;
            if (Asking(prompt.PageId) is not { } page || !ReferenceEquals(page.Engine, prompt.Engine)) {
                Settle(id, changes);
                continue;
            }
            if (prompt.Owner is not { } owner || !Stranded(prompt, owner, page)) continue;
            if (!device.Platform.Prompts.RefusesStrandedPagePrompts) {
                if (!owner.StillHolds(page)) waiting[id] = prompt with { Owner = PromptOwner.Of(page) };
                continue;
            }
            Settle(id, changes);
            issue(prompt.Engine, prompt.Declining);
        }
        foreach (var page in pages.All)
            page.ReleaseHeld(question => device.ChoiceScope(page.SpaceId).Locked || !Decision(page.SpaceId, question).Asks);
    }

    /// Whether `prompt`, which `owner` holds, can no longer be answered where
    /// it was asked: its page moved, the window it belongs to closed, or its
    /// engine's binding retired.
    private bool Stranded(Waiting prompt, PromptOwner owner, Page page) =>
        !owner.StillHolds(page) || device.OpenWindow(owner.WindowId) is null || prompt.Engine.IsRetired;

    #endregion

    #region Actions - Answers

    /// The prompt `promptId` names. Refused with `UnknownPrompt` when no such
    /// prompt waits.
    internal Waiting Prompt(Guid promptId) =>
        waiting.TryGetValue(promptId, out var prompt) ? prompt : throw new Rejected(new UnknownPrompt(promptId));

    /// The prompt `promptId` names and its question, which is a `TQuestion`.
    /// Refused with `UnknownPrompt` when no such prompt waits, and
    /// `PromptAnswerMismatch` when it asks another kind of question.
    internal (Waiting Prompt, TQuestion Question) Prompt<TQuestion>(Guid promptId) where TQuestion : PromptQuestion {
        var prompt = Prompt(promptId);
        return prompt.Question is TQuestion question ? (prompt, question) : throw new Rejected(new PromptAnswerMismatch(promptId));
    }

    /// Settles the prompt `promptId` names, which asks a `TQuestion`, and
    /// hands the engine that asked `settlement`. Refused as
    /// `Prompt<TQuestion>` refuses.
    internal void Answer<TQuestion>(Guid promptId, EngineCommand settlement, ChangeFeed changes,
        Action<Engine, EngineCommand> issue) where TQuestion : PromptQuestion {
        var (prompt, _) = Prompt<TQuestion>(promptId);
        Settle(promptId, changes);
        issue(prompt.Engine, settlement);
    }

    #endregion

    #region Actions - Routing

    /// The prompts waiting in `window`, each with its place among every
    /// prompt asked.
    internal IEnumerable<(long Arrival, RoutedPrompt Prompt)> Routed(PromptWindow window) =>
        waiting.Where(entry => window.Lists(entry.Value))
            .Select(entry => (entry.Value.Arrival,
                window.Route(entry.Key, entry.Value.Owner!, entry.Value.Address, entry.Value.Describe)));

    internal bool HasBeforeUnload(Guid pageId) => waiting.Values.Any(prompt => prompt.PageId == pageId && prompt.AsksToLeavePage);

    #endregion

    #region Actions - Rules

    internal void Settle(Guid promptId, ChangeFeed changes) {
        if (waiting.Remove(promptId)) changes.Publish(new PromptSettled(promptId));
    }

    /// What Space `spaceId`'s choices say about `permission`. A capture request
    /// respects a block on either device it asks for, and a combined grant
    /// answers for each device.
    internal SitePermissionDecision Decision(Guid spaceId, PermissionQuestion permission) =>
        (permission.Permission.IsMedia
            ? device.Answer(new CaptureDecision(spaceId, permission.Origin, permission.Permission))
            : device.Answer(new SiteDecision(spaceId, permission.Origin, permission.Permission, Detail: null))).Decision;

    /// The page `pageId` names while the core hosts it and its engine still
    /// holds it, so it may ask; null for none.
    internal Page? Asking(Guid? pageId) =>
        pageId is { } id && pages.Hosted(id) is { Phase.HoldsEnginePage: true } page ? page : null;

    #endregion
}
