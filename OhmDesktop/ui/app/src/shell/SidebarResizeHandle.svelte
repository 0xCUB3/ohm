<script lang="ts">
    import { untrack } from "svelte";

    import type { WindowAppearance } from "../appearance/WindowAppearance.svelte";
    import { SidebarResizeModel } from "./SidebarResizeModel.svelte";

    /**
     * The sidebar's resize handle, as the Mac's BrowserSidebarResizeHandle: a
     * grip at the sidebar's edge that a drag widens or narrows within its
     * bounds, the page following live, showing a thin bar while it moves.
     */
    let {
        appearance,
        grip = $bindable(null),
        width,
        center,
        floating,
        onResize,
        onResizeEnded,
        onLeave,
    }: {
        appearance: WindowAppearance;
        /** The grip, for the slot to tell whether the pointer is on the card's edge. */
        grip?: HTMLDivElement | null;
        width: number;
        /** Where the grip's middle stands, as a CSS length from the window's leading edge. */
        center: string;
        floating: boolean;
        onResize: (width: number) => void;
        onResizeEnded: (width: number) => void;
        onLeave: (event: MouseEvent) => void;
    } = $props();

    const model = new SidebarResizeModel(
        untrack(() => appearance),
        {
            get width() {
                return width;
            },
            resize(next) {
                onResize(next);
            },
            end(next) {
                onResizeEnded(next);
            },
        },
    );
</script>

<!-- svelte-ignore a11y_no_noninteractive_tabindex, a11y_no_noninteractive_element_interactions -->
<div
    bind:this={grip}
    class={`sidebar-resize-handle${model.active ? " active" : ""}${floating ? " floating" : ""}`}
    style:--handle-edge="calc({center} - {model.hitWidth / 2}px)"
    style:width="{model.hitWidth}px"
    role="separator"
    aria-orientation="vertical"
    aria-label={model.label}
    aria-valuenow={Math.round(width)}
    aria-valuemin={model.minimumWidth}
    aria-valuemax={model.maximumWidth}
    tabindex="0"
    onpointerdown={(event) => model.begin(event)}
    onpointermove={(event) => model.move(event)}
    onpointerup={(event) => model.finish(event)}
    onpointercancel={(event) => model.cancel(event)}
    onlostpointercapture={(event) => model.cancel(event)}
    onkeydown={(event) => model.keyDown(event)}
    onmouseleave={onLeave}
>
    <span class="sidebar-resize-indicator" aria-hidden="true"></span>
</div>
