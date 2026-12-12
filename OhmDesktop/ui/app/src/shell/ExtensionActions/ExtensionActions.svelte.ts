import { untrack } from "svelte";

import {
    EngineKind,
    type ExtensionAction,
    ExtensionActionLabel,
    ListExtensions,
    PageExtensions,
    PinnedExtensions,
} from "@ohm/contracts";

import { FollowedStore } from "../../core/FollowedStore";
// Prepare the extension destinations with the window's actions, before Settings opens.
import {} from "../../ExtensionPages";
import { ExtensionStore } from "../../ExtensionStore";
import type { Session } from "../../Session";
import { WindowNotices } from "../../WindowNotices";

// #region Types

/** An extension action with artwork ready to draw. */
export interface ActionPresentation extends ExtensionAction {
    readonly iconUrl: string | null;
}

/** The profile and document whose extension actions a view follows. */
export interface ExtensionActionContext {
    /** The active Space whose strip prepares its profile even without a page. */
    readonly spaceId?: string | null;
    readonly profileId: string;
    readonly pageId: string | null;
    readonly pageKey: string;
}

// #endregion

/** Follows a Space's pinned actions and a document's actions, as ChromiumExtensionStore does on the Mac. */
export class ExtensionActions {
    // #region Variables

    private readonly session: Session;
    private readonly context: ExtensionActionContext;
    private readonly revision: FollowedStore<number>;
    private askedProfile: string | null;
    private askedPage: string | null;
    private pinned: readonly ExtensionAction[];
    private page: readonly ExtensionAction[];

    /** The actions for the shown document. */
    public readonly onPage: readonly ActionPresentation[];

    /** The pinned actions with live state from this document where available. */
    public readonly pinnedHere: readonly ActionPresentation[];

    // #endregion

    // #region Constructors

    /** Starts from the prepared Site Controls answer when supplied. */
    public constructor(session: Session, context: ExtensionActionContext, prepared?: readonly ExtensionAction[]) {
        this.session = session;
        this.context = context;
        this.askedProfile = prepared ? context.profileId : null;
        this.askedPage = prepared ? context.pageId : null;
        this.pinned = $state.raw([]);
        this.page = $state.raw(prepared ?? []);
        this.onPage = $derived(this.artwork(this.page));
        this.pinnedHere = $derived(this.artwork(this.withPageState()));
        this.revision = new FollowedStore(
            (changed) => ExtensionStore.shared.subscribe(changed),
            () => ExtensionStore.shared.revision,
        );
        $effect(() => {
            const { spaceId, profileId } = this.context;
            if (spaceId) untrack(() => this.prepare(spaceId, profileId));
        });
        $effect(() => {
            const { profileId, pageId, pageKey } = this.context;
            void pageKey;
            this.revision.current;
            return untrack(() => this.refresh(profileId, pageId));
        });
        $effect(() => this.release(this.onPage));
        $effect(() => this.release(this.pinnedHere));
    }

    // #endregion

    // #region Actions - Reading

    /** Prepares the active strip's profile, as ChromiumExtensionStore does on the Mac. */
    private prepare(spaceId: string, profileId: string): void {
        if (this.session.core.state.installedExtensions.has(profileId)) return;
        void this.session.core
            .sendQuietly(ListExtensions({ spaceId, engine: EngineKind.chromium }))
            .catch(() => undefined);
    }

    private refresh(profileId: string, pageId: string | null): () => void {
        if (this.askedProfile !== profileId) this.pinned = [];
        if (this.askedPage !== pageId) this.page = [];
        this.askedProfile = profileId;
        this.askedPage = pageId;
        let current = true;
        void this.session.core.request(PinnedExtensions({ profileId })).then(
            (list) => {
                if (current) this.pinned = list.actions;
            },
            () => {
                if (current) this.pinned = [];
            },
        );
        if (pageId) {
            void this.session.core.request(PageExtensions({ pageId })).then(
                (list) => {
                    if (current) this.page = list.actions;
                },
                () => {
                    if (current) this.page = [];
                },
            );
        }
        return () => {
            current = false;
        };
    }

    private withPageState(): readonly ExtensionAction[] {
        const live = new Map(this.page.map((action) => [action.id, action]));
        return this.pinned.map((action) => {
            const current = live.get(action.id);
            return current ? { ...current, pinned: true } : action;
        });
    }

    private artwork(actions: readonly ExtensionAction[]): readonly ActionPresentation[] {
        return actions.map((action) => ({
            ...action,
            iconUrl: action.icon?.length ? URL.createObjectURL(new Blob([action.icon as BlobPart])) : null,
        }));
    }

    private release(actions: readonly ActionPresentation[]): () => void {
        return () => {
            for (const action of actions) if (action.iconUrl) URL.revokeObjectURL(action.iconUrl);
        };
    }

    // #endregion

    // #region Actions - Running

    /** Runs the action of the shown page, with its popup anchored to the original button's bounds. */
    public async run(action: ExtensionAction, pageId: string | null, bounds: DOMRect): Promise<void> {
        const shell = this.session.shell;
        if (!shell) return;
        const result = await shell.runExtension(action.id, pageId, bounds, this.context.profileId).catch(() => null);
        if (!result?.ran) this.needsPage();
    }

    private needsPage(): void {
        WindowNotices.shared.post({ message: ExtensionActionLabel.needsPage.text, symbol: "puzzlepiece.extension" });
    }

    // #endregion
}
