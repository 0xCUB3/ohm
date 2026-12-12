import {
    MediaSessionAction,
    type NowPlayingWidgetCard,
    ShowTab,
    type SidebarWidgetAction,
    type SidebarWidgetActionVisitor,
    visitSidebarWidgetAction,
} from "@ohm/contracts";

import type { Session } from "../../Session";
import { SpaceAccess } from "../../spaces/SpaceAccess";
import { ReleasePages } from "../../updates/ReleasePages";
import { SoftwareUpdates } from "../../updates/SoftwareUpdates.svelte";
import { PageMediaSessions } from "../TabStatus/PageMediaSessions.svelte";

/** Performs the offers of BrowserSidebarWidgetAction on the resident page or updater. */
export class SidebarWidgetCommands implements SidebarWidgetActionVisitor<void> {
    // #region Variables

    private readonly session: Session;
    private readonly media: NowPlayingWidgetCard | null;
    private readonly sessions = PageMediaSessions.shared;
    private readonly updates = SoftwareUpdates.shared;

    // #endregion

    // #region Constructors

    public constructor(session: Session, media: NowPlayingWidgetCard | null) {
        this.session = session;
        this.media = media;
    }

    // #endregion

    // #region Actions - Card

    public perform(action: SidebarWidgetAction): void {
        visitSidebarWidgetAction(action, this);
    }

    public showTab(): void {
        void this.activate();
    }

    private async activate(): Promise<void> {
        const { session, media } = this;
        if (!media) return;
        const page = session.state.pages.get(media.pageId);
        if (!page?.tabId || page.workspaceId !== session.workspaceId) return;
        const space = session.state.workspaces.get(page.workspaceId)?.spaces.get(page.spaceId);
        if (!space || !(await SpaceAccess.shared.unlockSpace(session, space))) return;
        if (this.sessions.session(page.id)?.document !== media.document || session.closing.current) return;
        await session.core.sendQuietly(ShowTab({ windowId: session.windowId, spaceId: space.id, tabId: page.tabId }));
    }

    public hideNowPlaying(): void {
        if (this.media) this.sessions.dismiss(this.media.pageId, this.media.document);
    }

    public mute(): void {
        this.setMuted(true);
    }

    public unmute(): void {
        this.setMuted(false);
    }

    private setMuted(muted: boolean): void {
        const { media } = this;
        if (media && this.sessions.session(media.pageId)?.document === media.document)
            this.sessions.setMuted(this.session.core, media.pageId, muted);
    }

    public play(): void {
        this.transport(MediaSessionAction.Play);
    }

    public pause(): void {
        this.transport(MediaSessionAction.Pause);
    }

    public previousTrack(): void {
        this.transport(MediaSessionAction.PreviousTrack);
    }

    public nextTrack(): void {
        this.transport(MediaSessionAction.NextTrack);
    }

    private transport(action: MediaSessionAction): void {
        if (this.media) this.sessions.perform(this.session.core, this.media.pageId, this.media.document, action);
    }

    public hideUpdate(): void {
        this.updates.hideWidget();
    }

    public openReleaseNotes(): void {
        void new ReleasePages(this.session).openOffered();
    }

    public skipUpdate(): void {
        this.updates.skip();
    }

    public downloadUpdate(): void {
        void this.updates.install();
    }

    public dismissUpdate(): void {
        this.updates.dismiss();
    }

    // #endregion
}
