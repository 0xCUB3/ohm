<script lang="ts">
    import { untrack } from "svelte";

    import { TabIcon } from "./Sidebar";
    import { TabPreviewCardModel, type TabPreviewCardProps } from "./TabPreviewCardModel.svelte";

    const props: TabPreviewCardProps = $props();
    const model = new TabPreviewCardModel(untrack(() => props));
</script>

<div class="tab-preview-header">
    <TabIcon session={props.session} tab={props.tab} pageId={props.pageId} size={16} />
    <div class="tab-preview-text">
        <span class="tab-preview-title">{props.tab.displayTitle}</span>
        {#if model.domain}
            <span class="tab-preview-site">{model.domain}</span>
        {/if}
    </div>
</div>
{#if props.picture}
    <img
        class="tab-preview-picture"
        src={props.picture}
        alt=""
        style:height="{model.height}px"
        onload={(event) => model.loaded(event)}
    />
{/if}
