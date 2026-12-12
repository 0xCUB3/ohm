<script lang="ts">
    import type { MenuSectionHeaderRow } from "@ohm/contracts";

    import type { MenuPanel } from "./MenuPanel.svelte";

    /** The heading of the rows below it, as a section header in the Mac's menus. */
    let { row, panel, index }: { row: MenuSectionHeaderRow; panel: MenuPanel; index: number } = $props();
</script>

<div id={panel.rowId(index)} class="context-menu-section-header" role="presentation">{row.title}</div>
