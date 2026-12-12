<script lang="ts">
    import { untrack } from "svelte";

    import type { SpaceState } from "@ohm/contracts";

    import type { Downloads } from "../Downloads.svelte";
    import type { Session } from "../Session";
    import type { CoreMenuPresenter } from "../shell/ContextMenu/CoreMenuPresenter";
    import { SurfaceFocus } from "../shell/SurfaceFocus";
    import SymbolIcon from "../SymbolIcon.svelte";
    import { UtilityListModel } from "./UtilityListModel.svelte";
    import type { UtilityPresentation } from "./UtilityPresentation.svelte";

    /**
     * A Space's utility list in its sidebar page, in place of its tabs, as the
     * Mac's SpaceSidebarUtilityContent: the search toolbar standing where the
     * address field stood, with its filter menu, and below it the list grouped
     * by when, or what to say when there is nothing to list. A click on the
     * list's blank space puts it away.
     */
    let {
        session,
        presentation,
        space,
        downloads,
        menus,
    }: {
        session: Session;
        /** The window's open list, and the search and filter its Spaces share. */
        presentation: UtilityPresentation;
        space: SpaceState;
        downloads: Downloads | null;
        /** The window's menus, which the list's filter menu and its rows' open on. */
        menus: CoreMenuPresenter;
    } = $props();

    const list = new UtilityListModel(
        untrack(() => session),
        untrack(() => presentation),
        untrack(() => space),
        untrack(() => downloads),
        untrack(() => menus),
    );
</script>

<!-- The list and its toolbar come and go at once, as the Mac's presentation swaps them. -->
<div
    class="utility-list"
    role="dialog"
    tabindex="-1"
    aria-label={list.surface.title}
    onkeydown={(event) => list.dismissFromKey(event)}
    {@attach SurfaceFocus.hold(false, ".utility-search-input")}
>
    <div class="utility-toolbar" transition:list.fromEdge|global>
        <div class="utility-search">
            <SymbolIcon name="magnifyingglass" size={11} strokeWidth={2.25} class="utility-search-glyph" />
            <input
                class="utility-search-input"
                placeholder={list.surface.searchPrompt}
                aria-label={list.surface.searchPrompt}
                value={presentation.searchText}
                spellcheck={false}
                oninput={(event) => presentation.search(event.currentTarget.value)}
                onkeydown={(event) => list.handleSearchKeydown(event)}
            />
            {#if presentation.hasSearchText}
                <button
                    class="utility-search-clear"
                    aria-label={list.clearSearchLabel}
                    title={list.clearSearchLabel}
                    onclick={() => presentation.clearSearch()}
                >
                    <SymbolIcon name="xmark.circle.fill" size={13} />
                </button>
            {/if}
        </div>
        <button
            class="utility-filter"
            aria-label={list.surface.filterLabel}
            {...{ "aria-description": list.activeFilter.title }}
            title={list.surface.filterLabel}
            onclick={(event) => list.openFilterMenu(event.currentTarget)}
        >
            <SymbolIcon name="line.3.horizontal.decrease" size={15} />
        </button>
    </div>
    <div class="utility-bodies">
        {#key list.surface}
            <div class="utility-body" transition:list.fade|global>
                {#if list.body}
                    {@const body = list.body}
                    <body.component {...body.props} />
                {/if}
            </div>
        {/key}
    </div>
</div>
