<script lang="ts">
    import { AppModel } from "./AppModel.svelte";
    import QuickWindow from "./quick-window/QuickWindow.svelte";
    import SessionRecoveryView from "./recovery/SessionRecoveryView.svelte";
    import SetupWindow from "./setup/SetupWindow.svelte";
    import BrowserWindow from "./shell/BrowserWindow.svelte";
    import ContextMenuLayer from "./shell/ContextMenu/ContextMenuLayer.svelte";

    const app = new AppModel();
    const setup = $derived(app.launcher.shown);
</script>

{#if app.session?.quick}
    <QuickWindow session={app.session} menuLayer={app.menuLayer} />
    <ContextMenuLayer layer={app.menuLayer} />
{:else if app.session}
    {#if app.showsBrowserWindow}
        <BrowserWindow session={app.session} menuLayer={app.menuLayer} />
    {/if}
    {#if setup}
        <SetupWindow session={app.session} entry={setup.entry} launcher={app.launcher} menuLayer={app.menuLayer} />
    {/if}
    <ContextMenuLayer layer={app.menuLayer} />
{:else if app.recovery}
    <SessionRecoveryView recovery={app.recovery} />
{:else}
    {#if app.failure}
        <div class="boot-failure">{app.failure}</div>
    {:else}
        <div class="window-loading"></div>
    {/if}
{/if}
