using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

/// Prepares to close pages, windows or the app. Each page that would close and
/// that its engine holds is asked in turn whether it may go, one page at a
/// time; the first that asks to stay ends the preparation not allowed. A page
/// that goes meanwhile has nothing to ask, and one that shows another document
/// after it agreed voids the answer. Quitting with downloads in progress then
/// asks the person, and a quit allowed tells the device, whose windows then
/// stay the ones the next launch reopens.
internal sealed class ClosePreparations(Device device, Pages pages, Prompts prompts, Downloads downloads, DataDeletions deletions,
    IIdSource ids) {
    #region Types

    internal sealed class Preparation(Guid requestId, bool quits, IReadOnlyList<Guid> pageIds, Action<bool, ChangeFeed>? completion) {
        public Action<bool, ChangeFeed>? Completion { get; } = completion;
        public Guid RequestId { get; } = requestId;
        public bool Quits { get; } = quits;
        public bool Canceled { get; set; }
        /// All pages covered by the close, even when they could not be asked at first.
        public IReadOnlyList<Guid> Pages { get; } = pageIds;
        /// The pages still to ask, in order.
        public Queue<Guid> Pending { get; } = new(pageIds);
        /// Each page asked, with how many documents it had shown when asked.
        public Dictionary<Guid, long> Asked { get; } = [];
        /// The page whose answer the preparation waits for.
        public Guid? Awaiting { get; set; }
        /// The question about downloads in progress, while it waits.
        public Guid? PromptId { get; set; }
    }

    #endregion

    #region Variables

    private Preparation? underway;

    /// The preparation under way, or null.
    internal Preparation? Underway => underway;

    /// The question about downloads in progress the preparation under way
    /// waits for, or null.
    internal Guid? QuitPromptId => underway?.PromptId;

    /// The pages this device hosts, which a preparation asks.
    internal Pages Pages => pages;

    /// This device's windows and the workspaces they show.
    internal Device Device => device;

    /// Erasing what the engines keep for a profile, which a Space's deletion
    /// waits on.
    internal DataDeletions DataDeletions => deletions;

    #endregion

    #region Actions - Intents

    /// Runs one close intent, publishing what it changed and handing the engine
    /// commands it causes to `issue`.
    public void Handle(CloseIntent intent, ChangeFeed changes, Action<Engine, EngineCommand> issue) => intent.Apply(this, changes, issue);

    /// Begins preparing to close `pageIds`, and to quit when `quits`. A close
    /// with no page to ask is ready at once, even while another preparation is
    /// under way; any other is refused with `ClosePreparationUnderway` then.
    internal void Start(Guid requestId, bool quits, IEnumerable<Guid> pageIds, ChangeFeed changes, Action<Engine, EngineCommand> issue,
        Action<bool, ChangeFeed>? completion = null) {
        var closing = pageIds.Distinct().ToList();
        if (!quits && closing.All(pageId => Asking(pageId) is null)) {
            if (completion is not null) completion(true, changes);
            else changes.Publish(new CloseReady(requestId, Allowed: true));
            return;
        }
        if (underway is not null) throw new Rejected(new ClosePreparationUnderway(underway.RequestId));
        underway = new(requestId, quits, closing, completion);
        Advance(changes, issue);
    }

    internal void CancelQuit(Guid requestId, ChangeFeed changes) {
        if (underway is not { Quits: true, Canceled: false } preparation || preparation.RequestId != requestId) return;
        if (preparation.Awaiting is null) {
            Finish(allowed: false, changes);
            return;
        }
        // Keep the in-flight engine check until it answers. Its reply only
        // identifies a page and could otherwise be taken for a later quit's.
        preparation.Canceled = true;
        changes.Publish(new CloseReady(requestId, Allowed: false));
    }

    #endregion

    #region Actions - Tabs

    /// Asks about the exact tabs an intent would dismiss. An answer applies
    /// only while the issuing window and the dismissal's targets still match.
    internal void DismissTabs(OhmApp app, SessionIntent intent, Guid windowId,
        Func<NativeSessionAuthority, IEnumerable<Guid>> targets, ChangeFeed changes, Action<ChangeFeed, IReadOnlySet<Guid>> commit) {
        var workspace = device.Workspace(intent.WorkspaceId);
        var tabs = targets(workspace).Distinct().ToArray();
        var tabIds = tabs.ToHashSet();
        var live = pages.DismissiblePagesOfTabs(workspace.WorkspaceId, tabs);
        if (live.Length == 0) {
            commit(changes, tabIds);
            return;
        }
        if (Device.Refusal(workspace, intent, app.Clock.Now, pages) is { } refusal) throw new Rejected(refusal);
        var pageIds = live.ToHashSet();
        Start(ids.Next(), quits: false, live, changes, app.Issue, (allowed, answer) => {
            if (!allowed || workspace.IssuingWindow(windowId) is null) return;
            try {
                if (!tabIds.SetEquals(targets(workspace)) || !pageIds.SetEquals(pages.DismissiblePagesOfTabs(workspace.WorkspaceId, tabs)))
                    return;
                commit(answer, tabIds);
            } catch (Rejected error) when (error.Rejection is SaveFailed) {
                answer.Publish(new PlatformActionRequested(windowId, new ShowRejectionNotice(error.Rejection)));
            } catch (Rejected) {
                // The Space or selection no longer permits the dismissal.
            }
        });
    }

    #endregion

    #region Actions - Engines

    /// Moving engines discards the old document. Its normal before-unload
    /// decision must finish first, and a canceled or stale move changes no
    /// site preference. A page that moved, closed or lost access while the
    /// question was open never moves from this answer. `edit` changes what the
    /// site remembers once the move is accepted; a move the person asked for
    /// without one keeps the page on `engine` while it stays on the site.
    internal void Move(Page page, Engine engine, string? address, RehostReason reason, PageTurn turn,
        Action<Guid, SiteOrigin>? edit = null, AddressResolution? fallback = null) {
        var previous = page.Engine;
        long document = page.Documents;
        var origin = address is null ? null : new WebAddress(address).Origin;
        var siteEngine = origin is null ? null : device.ChosenEngine(page.SpaceId, origin);
        Start(ids.Next(), quits: false, [page.Id], turn.Changes, turn.Issue, (allowed, changes) => {
            if (!allowed || !ReferenceEquals(pages.Hosted(page.Id), page) || !ReferenceEquals(page.Engine, previous)
                || page.Documents != document || pages.Shown(page) is null)
                return;
            if (edit is not null && origin is not null) {
                if (device.ChosenEngine(page.SpaceId, origin) != siteEngine) return;
                edit(page.SpaceId, origin);
            }
            pages.Rehost(page, engine, address, reason, new PageTurn(changes, turn.Issue, this));
            if (edit is null && reason.KeepsSite) page.KeepEngine(origin);
            if (fallback is not null) page.FallBackToHttp(fallback);
        });
    }

    /// Going back or forward to an entry another engine held discards the
    /// document the page shows, as a move does, so its before-unload decision
    /// finishes first. A canceled answer leaves the page where it is, and a
    /// page that moved, closed or showed another document while the question
    /// was open does not go.
    internal void Return(Page page, Guid entryId, PageTurn turn) {
        var previous = page.Engine;
        long document = page.Documents;
        Start(ids.Next(), quits: false, [page.Id], turn.Changes, turn.Issue, (allowed, changes) => {
            if (!allowed || !ReferenceEquals(pages.Hosted(page.Id), page) || !ReferenceEquals(page.Engine, previous)
                || page.Documents != document || pages.Shown(page) is null)
                return;
            pages.Return(page, entryId, new PageTurn(changes, turn.Issue, this));
        });
    }

    /// Going back past the first page of a tab another tab opened closes the
    /// tab and discards its document, so its before-unload decision finishes
    /// first, as the tab's close button asks it. A canceled answer leaves the
    /// tab open, and a page that moved, closed, showed another document, gained
    /// an entry to go back to, or lost the tab that opened it, as its tab saved
    /// or pinned does, while the question was open does not close; one that
    /// did not, closes what owns it, returning its window to `returningTo`.
    internal void CloseOwner(Page page, Guid returningTo, PageTurn turn) {
        var previous = page.Engine;
        long document = page.Documents;
        var owner = (page.WorkspaceId, page.SpaceId, page.TabId, page.WindowId);
        Start(ids.Next(), quits: false, [page.Id], turn.Changes, turn.Issue, (allowed, changes) => {
            if (!allowed || !ReferenceEquals(pages.Hosted(page.Id), page) || !ReferenceEquals(page.Engine, previous)
                || page.Documents != document || (page.WorkspaceId, page.SpaceId, page.TabId, page.WindowId) != owner
                || page.OpenerTabId != returningTo || page.History.CanGoBack || pages.Shown(page) is null)
                return;
            pages.CloseOwner(page, new PageTurn(changes, turn.Issue, this), returningTo);
        });
    }

    #endregion

    #region Actions - Reports

    /// The page the preparation waits for went, so it has nothing to answer.
    public void Prune(ChangeFeed changes, Action<Engine, EngineCommand> issue) {
        ArgumentNullException.ThrowIfNull(changes);
        ArgumentNullException.ThrowIfNull(issue);
        if (underway?.Awaiting is not { } pageId || Asking(pageId) is not null) return;
        underway.Awaiting = null;
        underway.Asked.Remove(pageId);
        Advance(changes, issue);
    }

    /// A renderer that stopped cannot answer for its old document. Abort the
    /// close so an automatic recovery cannot make that document's choice.
    internal void PageStopped(Guid pageId, ChangeFeed changes) {
        if (underway?.Awaiting == pageId) Finish(allowed: false, changes);
    }

    #endregion

    #region Actions - Rules

    /// Asks the next page that may still ask, or finishes: not allowed when a
    /// page that agreed shows another document since, and for a quit with
    /// downloads in progress, once the person answers.
    internal void Advance(ChangeFeed changes, Action<Engine, EngineCommand> issue) {
        var preparation = underway!;
        if (preparation.Canceled) {
            Finish(allowed: false, changes);
            return;
        }
        while (preparation.Pending.TryDequeue(out var pageId)) {
            if (Asking(pageId) is not { } page) continue;
            preparation.Awaiting = page.Id;
            preparation.Asked[page.Id] = page.Documents;
            if (device.Platform.Prompts.AnswersOnlyThroughWindows && prompts.HasBeforeUnload(page.Id))
                changes.Publish(new ClosePageAsked(page.Id));
            issue(page.Engine, new CheckBeforeUnload(page.Id));
            return;
        }
        if (!StillAgreed(preparation)) {
            Finish(allowed: false, changes);
            return;
        }
        int live = downloads.LiveCount;
        if (preparation.Quits && live > 0) {
            preparation.PromptId = ids.Next();
            changes.Publish(new QuitWithDownloadsAsked(preparation.PromptId.Value, preparation.RequestId, live));
            return;
        }
        Finish(allowed: true, changes);
    }

    internal void Finish(bool allowed, ChangeFeed changes) {
        var preparation = underway!;
        underway = null;
        allowed = allowed && StillAgreed(preparation);
        if (preparation.Quits && allowed) device.AcceptQuit();
        if (preparation.PromptId is { } prompt) changes.Publish(new PromptSettled(prompt));
        if (preparation.Completion is { } completion) completion(allowed, changes);
        else if (!preparation.Canceled) changes.Publish(new CloseReady(preparation.RequestId, allowed));
    }

    private bool StillAgreed(Preparation preparation) => preparation.Pages.All(pageId =>
        Asking(pageId) is not { } page
            || preparation.Asked.TryGetValue(pageId, out long document) && document == page.Documents);

    /// A live page, which its engine can ask.
    private Page? Asking(Guid pageId) => pages.Hosted(pageId) is { } page && page.Phase == PagePhase.Live ? page : null;

    #endregion
}
