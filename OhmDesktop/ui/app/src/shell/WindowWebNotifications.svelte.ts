import { untrack } from "svelte";

import {
    AnswerWebNotification,
    EnginePresentationResponder,
    NotificationDisplayCheck,
    type PageNavigationStarted,
    type PageState,
    ShowTab,
    WebNotificationAnswer,
    type WebNotificationClosed,
    type WebNotificationPosted,
} from "@ohm/contracts";

import type { Session } from "../Session";
import { SpaceAccess } from "../spaces/SpaceAccess";

// #region Types

interface PostedNotification {
    readonly posted: WebNotificationPosted;
    readonly token: string;
}

// #endregion

/** Shows the document notifications the core allows, as the Mac's BrowserPage does. */
export class WindowWebNotifications extends EnginePresentationResponder {
    // #region Variables

    private readonly session: Session;
    private readonly posted = new Map<string, PostedNotification>();

    // #endregion

    // #region Constructors

    public constructor(session: Session) {
        super();
        this.session = session;
        $effect(() => {
            void session.state.sitePermissionRevision;
            for (const page of session.state.pages.values()) void page.phase;
            for (const access of session.state.spaceAccess.values()) void access;
            untrack(() => void this.recheck());
        });
    }

    // #endregion

    // #region Actions - Notifications

    public override webNotificationPosted(posted: WebNotificationPosted): void {
        const key = this.key(posted.pageId, posted.notificationId);
        const previous = this.posted.get(key);
        if (previous) this.withdraw(previous);
        const entry = { posted, token: crypto.randomUUID() };
        this.posted.set(key, entry);
        void this.show(entry);
    }

    public override webNotificationClosed(closed: WebNotificationClosed): void {
        const entry = this.posted.get(this.key(closed.pageId, closed.notificationId));
        if (entry) this.withdraw(entry);
    }

    public override pageNavigationStarted(started: PageNavigationStarted): void {
        for (const entry of this.posted.values()) {
            if (entry.posted.pageId === started.pageId) this.decline(entry);
        }
    }

    private async show(entry: PostedNotification): Promise<void> {
        const { shell, closing } = this.session;
        const { posted, token } = entry;
        if (!shell || !(await this.allowed(entry))) {
            this.decline(entry);
            return;
        }
        const clicked = await shell
            .showWebToast(token, posted.title, posted.body, posted.origin.host, posted.silent)
            .catch(() => false);
        if (!clicked || closing.current || !(await this.allowed(entry))) {
            this.decline(entry);
            return;
        }
        const page = this.owner(posted);
        if (!page || !(await this.reveal(page)) || !this.isCurrent(entry)) {
            this.decline(entry);
            return;
        }
        this.posted.delete(this.key(posted.pageId, posted.notificationId));
        this.answer(posted, WebNotificationAnswer.Clicked);
    }

    private async reveal(page: PageState): Promise<boolean> {
        const { core, shell } = this.session;
        const windowId = page.tabId ? page.windowId : null;
        if (page.tabId && !windowId) return false;
        try {
            if (windowId && page.tabId) {
                await core.send(ShowTab({ windowId, spaceId: page.spaceId, tabId: page.tabId }));
            }
            const target = windowId !== this.session.windowId ? windowId?.toUpperCase() : undefined;
            return (await shell?.focusWindow(target)) === true;
        } catch {
            return false;
        }
    }

    // #endregion

    // #region Actions - Authorization

    private owner(posted: WebNotificationPosted): PageState | null {
        const { core, state, workspaceId } = this.session;
        const page = state.pages.get(posted.pageId);
        if (page?.workspaceId !== workspaceId || !page.phase.holdsEnginePage) return null;
        const space = state.workspaces.get(workspaceId)?.spaces.get(page.spaceId);
        return space && !SpaceAccess.shared.isLocked(core, space) ? page : null;
    }

    private async allowed(entry: PostedNotification): Promise<boolean> {
        const { core } = this.session;
        const { posted } = entry;
        const page = this.owner(posted);
        if (!page || !this.isCurrent(entry)) return false;
        const verdict = await core
            .query(NotificationDisplayCheck({ spaceId: page.spaceId, origin: posted.origin }))
            .catch(() => null);
        return verdict?.shows === true && this.isCurrent(entry) && this.owner(posted)?.spaceId === page.spaceId;
    }

    private isCurrent({ posted, token }: PostedNotification): boolean {
        return this.posted.get(this.key(posted.pageId, posted.notificationId))?.token === token;
    }

    private async recheck(): Promise<void> {
        for (const entry of this.posted.values()) {
            if (!(await this.allowed(entry))) this.decline(entry);
        }
    }

    private decline(entry: PostedNotification): void {
        if (!this.isCurrent(entry)) return;
        this.withdraw(entry);
        this.answer(entry.posted, WebNotificationAnswer.Declined);
    }

    private withdraw({ posted, token }: PostedNotification): void {
        this.posted.delete(this.key(posted.pageId, posted.notificationId));
        void this.session.shell?.closeWebToast(token).catch(() => undefined);
    }

    private answer(posted: WebNotificationPosted, answer: WebNotificationAnswer): void {
        void this.session.core
            .request(AnswerWebNotification({ pageId: posted.pageId, notificationId: posted.notificationId, answer }))
            .catch(() => undefined);
    }

    private key(pageId: string, notificationId: string): string {
        return `${pageId}:${notificationId}`;
    }

    // #endregion
}
