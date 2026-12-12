<script lang="ts">
    import type { Snippet } from "svelte";

    import { glyphs } from "@ohm/design";

    import SymbolIcon from "../../SymbolIcon.svelte";
    import type { MenuPanel } from "./MenuPanel.svelte";

    /**
     * The row of a menu the person can point at: it highlights under the
     * pointer or the keys, says what it is to assistive technologies, and
     * leads with the checkmark's column when a row of its panel shows one.
     * What it shows after that is the row's own.
     */
    let {
        panel,
        index,
        enabled,
        checkable = false,
        exclusive = false,
        checked = false,
        opensSubmenu = false,
        keyShortcuts,
        children,
    }: {
        panel: MenuPanel;
        index: number;
        enabled: boolean;
        /** Whether the row shows whether it is on, as a toggle does. */
        checkable?: boolean;
        /** Whether the row is one of a set only one of which is on, as a pop-up button's options are. */
        exclusive?: boolean;
        checked?: boolean;
        /** Whether the row opens a submenu beside it. */
        opensSubmenu?: boolean;
        keyShortcuts?: string;
        children: Snippet;
    } = $props();

    const role = $derived(checkable ? (exclusive ? "menuitemradio" : "menuitemcheckbox") : "menuitem");
</script>

<div
    id={panel.rowId(index)}
    class={["context-menu-item", panel.highlights(index) && "highlighted", !enabled && "disabled"]}
    {role}
    aria-checked={checkable ? checked : undefined}
    aria-disabled={!enabled || undefined}
    aria-haspopup={opensSubmenu ? "menu" : undefined}
    aria-expanded={opensSubmenu ? panel.opens(index) : undefined}
    aria-controls={opensSubmenu ? panel.submenuId(index) : undefined}
    aria-keyshortcuts={keyShortcuts}
    onpointerenter={(event) => panel.hover(index, event)}
    onclick={() => panel.choose(index)}
>
    {#if panel.showsChecks}
        <span class="context-menu-check" aria-hidden="true">
            {#if checked}<SymbolIcon name="checkmark" role={glyphs.menuAccessory} />{/if}
        </span>
    {/if}
    {@render children()}
</div>
