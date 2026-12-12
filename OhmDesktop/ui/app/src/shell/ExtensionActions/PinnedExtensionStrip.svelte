<script lang="ts">
    import { untrack } from "svelte";

    import type { SpaceState } from "@ohm/contracts";

    import type { Session } from "../../Session";
    import type { CoreMenuPresenter } from "../ContextMenu/CoreMenuPresenter";
    import ActionArtwork from "./ActionArtwork.svelte";
    import { ExtensionActionMenus } from "./ExtensionActionMenus";
    import { ExtensionActions } from "./ExtensionActions.svelte";
    import { PinnedExtensionDrag } from "./PinnedExtensionDrag.svelte";

    /**
     * The Mac's BrowserPinnedExtensionStrip in the sidebar: the Space's pinned
     * actions above its tabs, each a 24-point tile that runs it, on the same
     * surface as the address field, shown only while it holds any.
     */
    let {
        session,
        menus,
        space,
        pageId,
        pageKey,
        live,
    }: {
        session: Session;
        /** The window's menus, which an action's own opens on. */
        menus: CoreMenuPresenter;
        space: SpaceState;
        pageId: string | null;
        pageKey: string;
        live: boolean;
    } = $props();

    // A window's session is its own for as long as it is open.
    const actionMenus = new ExtensionActionMenus(
        untrack(() => session),
        untrack(() => menus),
    );
    const drag = new PinnedExtensionDrag(
        untrack(() => session),
        {
            get space() {
                return space;
            },
            get live() {
                return live;
            },
        },
    );
    const actions = untrack(
        () =>
            new ExtensionActions(session, {
                get spaceId() {
                    return live ? space.id : null;
                },
                get profileId() {
                    return space.profileId;
                },
                get pageId() {
                    return pageId;
                },
                get pageKey() {
                    return pageKey;
                },
            }),
    );
    const pinned = $derived(actions.pinnedHere);
</script>

{#if pinned.length > 0}
    <div class="extension-strip" role="toolbar" aria-label="Pinned Extensions" data-extension-space={space.id}>
        {#each pinned as action (action.id)}
            <button
                type="button"
                class={["extension-tile", !action.enabled && "unavailable", drag.carries(action.id) && "carried"]}
                style:translate={drag.position(action.id)}
                data-extension-pin={action.id}
                aria-label={action.name}
                title={action.name}
                onpointerdown={(event) => drag.begin(event)}
                onpointermove={(event) => drag.move(event)}
                onpointerup={(event) => drag.finish(event)}
                onpointercancel={(event) => drag.cancel(event)}
                onlostpointercapture={(event) => drag.cancel(event)}
                onclick={(event) =>
                    drag.activates(event) &&
                    void actions.run(action, pageId, event.currentTarget.getBoundingClientRect())}
                oncontextmenu={(event) => void actionMenus.open(event, space, action, () => pageId)}
            >
                <ActionArtwork {action} size={16} />
            </button>
        {/each}
    </div>
{/if}

<style>
    .extension-strip {
        direction: ltr;
    }

    .extension-tile {
        touch-action: pan-y;
    }

    .extension-tile.carried {
        position: relative;
        z-index: 1;
        cursor: grabbing;
    }
</style>
