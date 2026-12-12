<script lang="ts">
    import { type Snippet, untrack } from "svelte";

    import { TabPreviewLabel, type TabState } from "@ohm/contracts";
    import { glyphs } from "@ohm/design";

    import SymbolIcon from "../SymbolIcon.svelte";
    import { FolderPreviewModel } from "./FolderPreviewModel.svelte";
    import type { PreviewState } from "./PreviewState.svelte";
    import type { TabPreviewLayerModel } from "./TabPreviewLayerModel.svelte";

    const { layer, row }: { layer: TabPreviewLayerModel; row: Snippet<[TabState, PreviewState]> } = $props();
    const model = new FolderPreviewModel(untrack(() => layer));
</script>

<!-- svelte-ignore a11y_no_static_element_interactions -->
<div class="folder-preview" onpointerenter={() => model.focus()}>
    <label class="folder-preview-search">
        <SymbolIcon name="magnifyingglass" role={glyphs.menu} />
        <input
            bind:this={model.search}
            bind:value={model.query}
            aria-label={TabPreviewLabel.searchTabs.text}
            placeholder={TabPreviewLabel.searchTabs.text}
            onkeydown={(event) => model.openFirst(event)}
        />
    </label>
    <div class="folder-preview-list">
        {#each model.matches as tab (tab.id)}
            {@render row(tab, layer.inner)}
        {:else}
            <span class="folder-preview-empty">{model.emptyMessage}</span>
        {/each}
    </div>
</div>
