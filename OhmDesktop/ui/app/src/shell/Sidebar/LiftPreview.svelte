<script lang="ts">
    import type { FolderState, TabState } from "@ohm/contracts";
    import { glyphs } from "@ohm/design";

    import type { Session } from "../../Session";
    import SymbolIcon from "../../SymbolIcon.svelte";
    import { LiftPreviewModel } from "./LiftPreviewModel.svelte";
    import type { Lift, SidebarLift } from "./SidebarLift.svelte";
    import TabIcon from "./TabIcon.svelte";

    /**
     * What a lift carries, under the pointer where it grabbed it, as the Mac's
     * lift preview: a row, or a tile for a pinned tab, a little larger than
     * itself, with a shadow; and why the aimed drop is refused, beside it.
     */
    let {
        session,
        drag,
        lift,
        tab,
        folder,
        pageId,
    }: {
        session: Session;
        drag: SidebarLift;
        lift: Lift;
        tab: TabState | undefined;
        folder: FolderState | undefined;
        pageId: string | null;
    } = $props();

    const model = new LiftPreviewModel({
        get drag() {
            return drag;
        },
        get lift() {
            return lift;
        },
        get tab() {
            return tab;
        },
    });
</script>

<div style:display="contents" {@attach (element) => drag.attachPreview(element)}>
    <div
        class={["lift-preview", model.tile && "tile", model.card && "card"]}
        style:translate={model.pointer}
        style:width="{model.width}px"
        style:height="{model.height}px"
        {@attach (element) => model.attach(element)}
        aria-hidden="true"
    >
        {#if tab}
            <TabIcon {session} {tab} {pageId} size={model.iconSize} />
        {/if}
        {#if folder}
            <SymbolIcon name={folder.displaySymbol} role={glyphs.row} />
        {/if}
        {#if !model.tile}
            <span class="row-title">{tab?.displayTitle ?? folder?.title}</span>
        {/if}
    </div>
    {#if lift.refusal}
        <div
            class="lift-refusal"
            style:left="{lift.pointer.x + 12}px"
            style:top="{lift.pointer.y + model.height + 12}px"
            role="status"
        >
            <SymbolIcon name="nosign" role={glyphs.row} />
            {lift.refusal}
        </div>
    {/if}
</div>
