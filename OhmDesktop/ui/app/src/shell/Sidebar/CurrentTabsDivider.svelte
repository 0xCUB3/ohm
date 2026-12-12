<script lang="ts">
    import { SidebarLabel } from "@ohm/contracts";

    import SymbolIcon from "../../SymbolIcon.svelte";
    import type { HeldModifiers } from "../HeldModifiers.svelte";
    import type { WindowSidebar } from "./WindowSidebar.svelte";

    /**
     * BrowserCurrentTabsDivider on a pointer shell: the line between the saved
     * tabs and the open ones, and Clear at its trailing end while the pointer
     * rests over the Space's page and there is something to clear (styles.css).
     * Clear archives the open tabs but the shown one; holding Alt, as Option on
     * the Mac, makes it Clear All. The line stops short of the control.
     */
    let {
        modifiers,
        canClearOthers,
        canClearAll,
        sidebar,
        spaceId,
    }: {
        /** The modifier keys held in the window now. */
        modifiers: HeldModifiers;
        canClearOthers: boolean;
        canClearAll: boolean;
        sidebar: WindowSidebar;
        spaceId: string;
    } = $props();

    const clearsAll = $derived(modifiers.alt);
    const canClear = $derived(clearsAll ? canClearAll : canClearOthers);
</script>

<div class="current-tabs-divider" role="presentation">
    <span class="current-tabs-line"></span>
    {#if canClear}
        <button
            type="button"
            class="current-tabs-clear"
            data-testid="clear-current-tabs"
            aria-label={clearsAll ? SidebarLabel.clearAllTitle.text : SidebarLabel.clearOthersTitle.text}
            {...{
                "aria-description": clearsAll
                    ? SidebarLabel.clearAllDescription.text
                    : SidebarLabel.clearOthersDescription.text,
            }}
            onclick={() => sidebar.clearCurrentTabs(spaceId, clearsAll)}
        >
            <span>{clearsAll ? SidebarLabel.clearAll.text : SidebarLabel.clear.text}</span>
            <SymbolIcon name="archivebox" size={11} />
            <SymbolIcon name="arrow.down" size={11} />
        </button>
    {/if}
</div>
