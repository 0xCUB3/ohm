<script lang="ts" module>
    export type { SwitcherControls, SwitcherHold, SwitcherStart } from "./RecentTabHold.svelte";
</script>

<script lang="ts">
    import { untrack } from "svelte";

    import { DesignGlyph, RecentTabLabel, type SpaceState, type TabState } from "@ohm/contracts";

    import { Presence } from "../animation/Presence";
    import { TabIcon } from "../shell/Sidebar";
    import { SpaceIdentityIcon } from "../spaces/SpaceIdentity";
    import { RecentTabPanel, type RecentTabPanelProps } from "./RecentTabPanel.svelte";

    const props: RecentTabPanelProps = $props();
    const panel = new RecentTabPanel(untrack(() => props));
    const session = $derived(props.session);
</script>

<!--
  A page's picture over its icon and title, or its icon large on the tab's
  colour while no picture exists, with its Space's icon in the picture's
  corner when the list mixes Spaces.
-->
{#snippet switcherPage(
    tab: TabState,
    pageId: string | null,
    picture: string | null,
    width: number,
    badge: SpaceState | null,
)}
    <div class="recent-tabs-page" style:width="{width}px">
        <div class="recent-tabs-thumbnail" style:background={panel.thumbnailColor(tab)}>
            <TabIcon {session} {tab} {pageId} size={DesignGlyph.recentTabPlaceholder.size} />
            {#if picture}
                <img src={picture} alt="" decoding="async" />
            {/if}
            {#if badge}
                <span class="recent-tabs-badge">
                    <SpaceIdentityIcon
                        symbol={badge.settings.symbol}
                        branding={badge.settings.look}
                        paint={badge.settings.paint}
                        size={DesignGlyph.recentTabSpace.size}
                    />
                </span>
            {/if}
        </div>
        <div class="recent-tabs-title">
            <TabIcon {session} {tab} {pageId} size={DesignGlyph.recentTabFavicon.size} />
            <span>{tab.displayTitle}</span>
        </div>
    </div>
{/snippet}

<!-- svelte-ignore a11y_no_static_element_interactions -->
<div class="recent-tabs-layer" inert={panel.ended} onpointermove={(event) => panel.pointerMoved(event)}>
    {#if panel.isOpen}
        <!-- A click outside the panel leaves things as they were, and goes no further. -->
        <!-- svelte-ignore a11y_no_static_element_interactions -->
        <div class="recent-tabs-backdrop" onpointerdown={(event) => panel.dismissFromPointer(event)}></div>
        <div
            class="recent-tabs-panel"
            role="group"
            aria-label={RecentTabLabel.panel.text}
            transition:Presence.transition|global={panel.presence}
            style:width="{panel.width}px"
            style:height="{panel.height}px"
            onpointerdown={(event) => event.preventDefault()}
        >
            <div class="recent-tabs-cards" style:transform={panel.scaleTransform}>
                {#if panel.hasCards}
                    <div bind:this={panel.ring} class="recent-tabs-highlight" aria-hidden="true"></div>
                {/if}
                {#each panel.list as item, at (panel.key(item))}
                    <button
                        class="recent-tabs-card"
                        tabindex={-1}
                        aria-label={panel.spoken(at)}
                        aria-current={panel.isHighlighted(at)}
                        onpointermove={(event) => panel.pointed(event, at)}
                        onclick={() => panel.commitAt(at)}
                    >
                        {#each item.tabIds as tabId, page (tabId)}
                            {@const tab = panel.tab(tabId)}
                            {#if tab}
                                {@const picture = props.pictures.picture(tabId)}
                                {@render switcherPage(
                                    tab,
                                    panel.page(tabId),
                                    picture,
                                    panel.pageWidth(item.tabIds.length),
                                    panel.badge(item, page),
                                )}
                            {/if}
                        {/each}
                    </button>
                {/each}
            </div>
        </div>
    {/if}
    <div class="visually-hidden" aria-live="polite">{panel.announcement}</div>
</div>
