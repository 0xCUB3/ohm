<script lang="ts">
    import type { MenuSeparatorRow } from "@ohm/contracts";

    import type { MenuPanel } from "./MenuPanel.svelte";

    /** The line between two groups of a menu's rows; it draws nothing of the row, nor of where it stands. */
    let _props: { row: MenuSeparatorRow; panel: MenuPanel; index: number } = $props();
</script>

<div class="context-menu-separator" role="separator"></div>
