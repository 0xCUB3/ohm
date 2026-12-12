import { untrack } from "svelte";

import {
    ChooseShareSource,
    EnginePresentationResponder,
    type PageViewClosed,
    ShareSourceChoice,
    type ShareSourcesOffered,
    type ShareSourcesWithdrawn,
} from "@ohm/contracts";

import type { Session } from "../../Session";

/** The engine's outstanding screen-share offer, as BrowserPage holds it on the Mac. */
export class WindowShareSources extends EnginePresentationResponder {
    // #region Variables

    private readonly session: Session;
    public offer = $state.raw<ShareSourcesOffered | null>(null);

    // #endregion

    // #region Constructors

    public constructor(session: Session) {
        super();
        this.session = session;
    }

    // #endregion

    // #region Actions - Engine reports

    public override shareSourcesOffered(offer: ShareSourcesOffered): void {
        const previous = untrack(() => this.offer);
        if (previous?.shareId === offer.shareId) return;
        if (previous) this.answer(previous, ShareSourceChoice.Cancel);
        this.offer = offer;
    }

    public override shareSourcesWithdrawn(report: ShareSourcesWithdrawn): void {
        if (this.offer?.shareId === report.shareId) this.offer = null;
    }

    public override pageViewClosed(report: PageViewClosed): void {
        if (this.offer?.pageId === report.pageId) this.offer = null;
    }

    // #endregion

    // #region Actions - Answering

    /** Answers this offer once and removes its picker while the engine settles it. */
    public answer(
        offer: ShareSourcesOffered,
        choice: ShareSourceChoice,
        tabPageId: string | null = null,
        audio = false,
    ): void {
        if (this.offer?.shareId !== offer.shareId) return;
        this.offer = null;
        const { pageId, shareId } = offer;
        void this.session.core
            .request(ChooseShareSource({ pageId, shareId, choice, tabPageId, audio }))
            .catch(() => false);
    }

    // #endregion
}
