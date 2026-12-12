<script lang="ts">
    import type { DownloadUtilityRow } from "@ohm/contracts";

    import type { Downloads } from "../Downloads.svelte";
    import { DownloadRow } from "../shell/DownloadsPanel";
    import type { DownloadRowMenus } from "../shell/DownloadsPanel/DownloadRowMenus";

    /**
     * One download's row in the sidebar's Downloads list, drawn by DownloadRow
     * from the core's DownloadUtilityRow while the window has its downloads.
     */
    let { row, downloads, menus }: { row: DownloadUtilityRow; downloads: Downloads | null; menus: DownloadRowMenus } =
        $props();
</script>

{#if downloads}
    <div class="utility-row-download">
        <DownloadRow presentation={row.presentation} {menus} />
    </div>
{/if}
