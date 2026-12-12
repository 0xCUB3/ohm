import { untrack } from "svelte";

import {
    EngineKind,
    type ExtensionAction,
    ListExtensions,
    NextExtensionPopup,
    PageExtensions,
    PinnedExtensions,
    type SpaceState,
} from "@ohm/contracts";

import { FollowedStore } from "../../core/FollowedStore";
import { ExtensionStore } from "../../ExtensionStore";
import type { Session } from "../../Session";
import { SpaceAccess } from "../../spaces/SpaceAccess";

// #region Types

interface PopupContext {
    readonly space: SpaceState | null | undefined;
    readonly pageId: string | null;
}

interface PopupAvailability {
    readonly spaceId: string;
    readonly pageId: string | null;
}

// #endregion

/** Advances the window's extension popup cycle, as the Mac's ChromiumExtensionStore does. */
export class WindowExtensionPopups {
    // #region Variables

    private readonly session: Session;
    private readonly context: PopupContext;
    private readonly revision: FollowedStore<number>;
    private available = $state.raw<PopupAvailability | null>(null);
    private pending = Promise.resolve();

    // #endregion

    // #region Constructors

    public constructor(session: Session, context: PopupContext) {
        this.session = session;
        this.context = context;
        this.revision = new FollowedStore(
            (changed) => ExtensionStore.shared.subscribe(changed),
            () => ExtensionStore.shared.revision,
        );
        $effect(() => {
            const { space, pageId } = context;
            if (!space || !session.shell || SpaceAccess.shared.isLocked(session.core, space)) {
                this.available = null;
                return;
            }
            this.revision.current;
            if (pageId) void session.state.pages.get(pageId)?.live.url;
            const loaded = session.state.installedExtensions.has(space.profileId);
            return untrack(() => this.follow(space, pageId, loaded));
        });
    }

    // #endregion

    // #region Actions - Cycling

    /** Whether this Space and page have any eligible popup actions. */
    public canOpen(pageId: string | null): boolean {
        return this.available?.spaceId === this.context.space?.id && this.available?.pageId === pageId;
    }

    /** Takes the next step for the same Space and page that received the command. */
    public openNext(): void {
        const { space, pageId } = this.context;
        if (!space) return;
        this.pending = this.pending.then(() => this.advance(space, pageId)).catch(() => undefined);
    }

    private async advance(space: SpaceState, pageId: string | null): Promise<void> {
        const { core, shell } = this.session;
        if (!shell || !this.isCurrent(space, pageId)) return;
        const [lists, showing] = await Promise.all([
            this.actions(space.profileId, pageId),
            shell.shownExtensionPopup(),
        ]);
        const [pinned, page] = lists;
        const step = await core.query(NextExtensionPopup({ pinned, page, showing }));
        if (!this.isCurrent(space, pageId)) return;
        if (step.closesPopup) await shell.closeExtensionPopup();
        if (step.extensionId) {
            await shell.runExtension(
                step.extensionId,
                pageId,
                this.anchor(space.id, step.extensionId),
                space.profileId,
            );
        }
    }

    private isCurrent(space: SpaceState, pageId: string | null): boolean {
        const current = this.context.space;
        return (
            current?.id === space.id &&
            current.profileId === space.profileId &&
            this.context.pageId === pageId &&
            !SpaceAccess.shared.isLocked(this.session.core, current)
        );
    }

    private anchor(spaceId: string, extensionId: string): DOMRect {
        const pin = document.querySelector(
            `[data-extension-space="${CSS.escape(spaceId)}"] [data-extension-pin="${CSS.escape(extensionId)}"]`,
        );
        const source = pin ?? document.querySelector(".site-control-trigger, .quick-address");
        return source?.getBoundingClientRect() ?? new DOMRect(window.innerWidth / 2, 0);
    }

    // #endregion

    // #region Actions - Reading

    private follow(space: SpaceState, pageId: string | null, loaded: boolean): () => void {
        let current = true;
        const { core } = this.session;
        if (!loaded && !pageId) {
            void core
                .sendQuietly(ListExtensions({ spaceId: space.id, engine: EngineKind.chromium }))
                .catch(() => undefined);
        }
        void this.actions(space.profileId, pageId)
            .then(([pinned, page]) => core.query(NextExtensionPopup({ pinned, page, showing: null })))
            .then((step) => {
                if (current) this.available = step.extensionId ? { spaceId: space.id, pageId } : null;
            })
            .catch(() => {
                if (current) this.available = null;
            });
        return () => {
            current = false;
        };
    }

    private async actions(
        profileId: string,
        pageId: string | null,
    ): Promise<[readonly ExtensionAction[], readonly ExtensionAction[]]> {
        const { core } = this.session;
        const [pinned, page] = await Promise.all([
            core.request(PinnedExtensions({ profileId })),
            pageId ? core.request(PageExtensions({ pageId })) : Promise.resolve({ actions: [] }),
        ]);
        return [
            pinned.actions.map((action) => ({ ...action, icon: null })),
            page.actions.map((action) => ({ ...action, icon: null })),
        ];
    }

    // #endregion
}
