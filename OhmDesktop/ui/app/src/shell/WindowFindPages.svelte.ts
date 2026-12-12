import { untrack } from "svelte";
import { SvelteMap } from "svelte/reactivity";

import {
    type EnginePresentation,
    EnginePresentationResponder,
    type FindFinished,
    type PageNavigationCommitted,
    type PageNavigationStarted,
    type PageState,
} from "@ohm/contracts";

import type { Session } from "../Session";
import { PageFindSession } from "./PageFindSession.svelte";

/** The find sessions of the pages this window has opened a find bar on. */
export class WindowFindPages extends EnginePresentationResponder {
    // #region Variables

    private readonly session: Session;
    private readonly pages: SvelteMap<string, PageFindSession>;

    // #endregion

    // #region Constructors

    /** Follows the window's page navigation and lifetime. */
    public constructor(session: Session) {
        super();
        this.session = session;
        this.pages = new SvelteMap();
        $effect(() => {
            void session.coreVersion;
            untrack(() => this.reconcile());
        });
        $effect(() => {
            const fixture = session.engine?.findFixture;
            fixture?.attach(this);
            return () => {
                fixture?.detach(this);
                for (const page of this.pages.values()) page.reset();
                this.pages.clear();
            };
        });
    }

    // #endregion

    // #region Actions - Commands

    /** The session for a page that has used Find in this window, if any. */
    public read(pageId: string): PageFindSession | undefined {
        return this.pages.get(pageId);
    }

    /** Whether the page can step to another match. */
    public canFindAgain(pageId: string): boolean {
        return this.pages.get(pageId)?.canFindAgain ?? false;
    }

    /** Gives an existing page a find bar and focuses its input. */
    public present(pageId: string): void {
        const page = this.hosted(pageId);
        if (!page?.live.url) return;
        let find = this.pages.get(pageId);
        if (!find) {
            find = new PageFindSession(this.session.core, pageId, page.live);
            this.pages.set(pageId, find);
        }
        find.present();
    }

    /** Steps a page's search, preserving that page's keyboard focus. */
    public findAgain(pageId: string, backwards: boolean): void {
        if (this.hosted(pageId)?.live.url) this.pages.get(pageId)?.findAgain(backwards);
    }

    private hosted(pageId: string): PageState | undefined {
        const page = this.session.core.state.pages.get(pageId);
        return page?.workspaceId === this.session.workspaceId &&
            page.windowId === this.session.windowId &&
            page.phase.holdsEnginePage
            ? page
            : undefined;
    }

    // #endregion

    // #region Actions - Engine reports

    /** Delivers the native engine's completion or document commit to its own page. */
    public presented(report: EnginePresentation): void {
        this.respond(report);
    }

    /** Stops the outgoing document's search as navigation starts. */
    public override pageNavigationStarted(report: PageNavigationStarted): void {
        this.navigating(report.pageId);
    }

    /** Stops any search started while the outgoing document was still shown. */
    public override pageNavigationCommitted(report: PageNavigationCommitted): void {
        this.navigating(report.pageId);
    }

    private navigating(pageId: string): void {
        const find = this.pages.get(pageId);
        if (!find) return;
        // Other windows also hear the report, including the one that handed off a page.
        if (this.hosted(pageId)) find.dismiss();
        else find.reset();
    }

    /** Delivers the native completion to the page that issued the search. */
    public override findFinished(report: FindFinished): void {
        this.finished(report);
    }

    /** Delivers a completion to the page which issued the search. */
    public finished(report: FindFinished): void {
        if (this.hosted(report.pageId)) this.pages.get(report.pageId)?.finished(report);
    }

    private reconcile(): void {
        for (const [id, find] of this.pages) {
            const page = this.hosted(id);
            if (page) {
                // Native presentations arrive in document order. The development
                // engine only publishes snapshots of the live document.
                if (!this.session.shell) find.observe(page.live);
                continue;
            }
            find.reset();
            this.pages.delete(id);
        }
    }

    // #endregion
}
