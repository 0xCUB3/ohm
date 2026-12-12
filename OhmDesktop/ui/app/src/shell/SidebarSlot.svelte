<script lang="ts">
    import SidebarResizeHandle from "./SidebarResizeHandle.svelte";
    import { SidebarSlotModel, type SidebarSlotProps } from "./SidebarSlotModel.svelte";
    import { SpaceBanner } from "./SpaceBanner";
    import { WindowFrameState } from "./WindowFrameState";

    const props: SidebarSlotProps = $props();
    const model = new SidebarSlotModel({
        get current() {
            return props;
        },
        get nativeFullscreen() {
            return props.shell ? WindowFrameState.frameOf(props.shell).fullscreen : null;
        },
    });
</script>

{#if model.showsResizeHandle}
    <!-- Docked, the handle stands in the gap between the sidebar and the
       page; floating, on the card's edge, above the card's hits. -->
    <SidebarResizeHandle
        appearance={props.appearance}
        bind:grip={model.grip}
        width={props.width}
        center={model.resizeCenter}
        floating={model.isFloating}
        onResize={props.onResize}
        onResizeEnded={props.onResizeEnded}
        onLeave={(event) => model.left(event)}
    />
{/if}
<!-- The strip along the leading edge, and beside a card the inset between
     it and the window's edge, which counts as the card, both in the edge's host.
     Each portaled element has its own block so moving it cannot strand siblings. -->
{#if model.showsRevealStrip}
    <!-- Out of the window, where it went decides. -->
    <!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_static_element_interactions -->
    <div
        bind:this={model.strip}
        class="sidebar-edge"
        style:width="{props.appearance.current.sidebarRevealWidth}px"
        {@attach model.edgePortal()}
        onmouseenter={(event) => model.reach(event)}
        onmousemove={(event) => model.reach(event)}
        onmouseleave={(event) => model.leftStrip(event)}
        onclick={() => model.revealNow()}
    ></div>
{/if}
{#if model.showsRevealStrip}
    <div
        bind:this={model.revealPreview}
        class="sidebar-edge sidebar-reveal-preview"
        style:width="{props.appearance.current.sidebarRevealWidth}px"
        aria-hidden="true"
        {@attach model.edgePortal()}
    ></div>
{/if}
{#if model.isFloating}
    <!-- The card's whole region takes the pointer: the window's drag area
       would otherwise lie over its padding and the page's margin beside
       it, and a pointer there would have left the window. -->
    <div
        class="sidebar-card-region"
        style:width="{model.cardRegionWidth}px"
        aria-hidden="true"
        {@attach model.edgePortal()}
    ></div>
{/if}
{#if model.isFloating}
    <!-- svelte-ignore a11y_no_static_element_interactions -->
    <div
        class="sidebar-edge inset"
        style:width="{SidebarSlotModel.cardInset}px"
        onmouseleave={(event) => model.left(event)}
        {@attach model.edgePortal()}
    ></div>
{/if}
<!-- The card's shadow, backdrop and sheen stay drawn, unseen, while the
     sidebar is docked, so the card comes out on its first frame rather
     than after the frames drawing them would take. -->
<div bind:this={model.shadow} class={model.shadowClass} aria-hidden="true"></div>
<!-- svelte-ignore a11y_no_static_element_interactions -->
<div
    bind:this={model.slot}
    class={model.slotClass}
    class:tracking-retreat={model.tracksRetreat}
    inert={props.presentation.isCollapsed}
    onmouseleave={(event) => model.left(event)}
>
    <div class="sidebar-card-dressing" aria-hidden="true">
        <SpaceBanner spaces={props.spaces} spaceId={props.spaceId} paints={props.paints} />
        <div class="sidebar-card-sheen"></div>
    </div>
    <div class="sidebar-card-border" aria-hidden="true"></div>
    {@render props.children?.()}
</div>
