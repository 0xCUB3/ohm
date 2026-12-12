<script lang="ts">
    import { untrack } from "svelte";

    import { type ExtensionAction, ExtensionActionLabel, SiteControlLabel, type SpaceState } from "@ohm/contracts";

    import type { Session } from "../../Session";
    import SymbolIcon from "../../SymbolIcon.svelte";
    import type { CoreMenuPresenter } from "../ContextMenu/CoreMenuPresenter";
    import ActionArtwork from "./ActionArtwork.svelte";
    import { SiteExtensions } from "./SiteExtensions";

    /**
     * The Mac's BrowserSiteExtensionsSection in Site Controls: every action the
     * page offers, four to a row, each running on a click, with a pin that shows
     * on hover; and the way to manage extensions.
     */
    let {
        session,
        menus,
        space,
        pageId,
        pageKey,
        prepared,
        hasInstall,
        expanded = false,
        onRun,
        onManage,
    }: {
        session: Session;
        /** The window's menus, which an action's own opens on. */
        menus: CoreMenuPresenter;
        space: SpaceState;
        pageId: string;
        pageKey: string;
        prepared: readonly ExtensionAction[];
        hasInstall: boolean;
        expanded?: boolean;
        /** Puts Site Controls away before an action runs, so its popup opens over the page. */
        onRun: (run: () => void) => void;
        onManage: () => void;
    } = $props();

    const actions = untrack(
        () =>
            new SiteExtensions(
                {
                    get space() {
                        return space;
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
                    get expanded() {
                        return expanded;
                    },
                    get hasInstall() {
                        return hasInstall;
                    },
                },
                session,
                menus,
                prepared,
            ),
    );
</script>

<div class="site-extensions">
    <div class="site-extensions-header">
        <span>{SiteControlLabel.extensions.text}</span>
        <button
            type="button"
            data-site-page={expanded ? undefined : SiteControlLabel.extensions.name}
            class="site-extensions-manage"
            aria-label={SiteControlLabel.manageExtensions.text}
            title={SiteControlLabel.manageExtensions.text}
            onclick={onManage}
        >
            <SymbolIcon name="plus" size={11} strokeWidth={2.5} />
        </button>
    </div>
    {#if actions.isEmpty}
        <span class="site-extensions-empty">
            <SymbolIcon name="puzzlepiece.extension" size={12} />
            {SiteControlLabel.noExtensionActions.text}
        </span>
    {/if}
    {#if actions.shown.length > 0}
        <div class="site-extensions-grid">
            {#each actions.shown as action (action.id)}
                {@const pin = actions.pinTitle(action)}
                <div class="site-extension">
                    <button
                        type="button"
                        class={["site-extension-action", !action.enabled && "unavailable"]}
                        aria-label={action.name}
                        title={action.name}
                        onclick={(event) => onRun(actions.anchored(action, event.currentTarget))}
                        oncontextmenu={(event) => actions.menu(event, action)}
                    >
                        <ActionArtwork {action} size={17} />
                    </button>
                    <button
                        type="button"
                        class={["site-extension-pin", action.pinned && "pinned"]}
                        aria-label={pin}
                        title={pin}
                        onclick={() => void actions.pin(action)}
                    >
                        <SymbolIcon name={action.pinned ? "pin.fill" : "pin"} size={9} />
                    </button>
                </div>
            {/each}
            {#if actions.hasMore}
                <button
                    type="button"
                    class="site-extension-action site-extension-overflow"
                    aria-label={ExtensionActionLabel.allExtensions.text}
                    title={ExtensionActionLabel.allExtensions.text}
                    onclick={onManage}
                >
                    <SymbolIcon name="ellipsis" size={17} />
                    <span aria-hidden="true">+{actions.moreCount}</span>
                </button>
            {/if}
        </div>
    {/if}
</div>

<style>
    .site-extension-overflow {
        position: relative;
    }

    .site-extension-overflow span {
        position: absolute;
        inset-block-start: 2px;
        inset-inline-end: 4px;
        color: var(--prompt-ink-secondary);
        font-size: 10px;
        font-weight: 700;
    }
</style>
