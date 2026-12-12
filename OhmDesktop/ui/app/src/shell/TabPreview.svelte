<script lang="ts">
    import { untrack } from "svelte";

    import FolderPreviewCard from "./FolderPreviewCard.svelte";
    import PreviewSurface from "./PreviewSurface.svelte";
    import TabPreviewCard from "./TabPreviewCard.svelte";
    import { TabPreviewLayerModel, type TabPreviewLayerProps } from "./TabPreviewLayerModel.svelte";

    const props: TabPreviewLayerProps = $props();
    const model = new TabPreviewLayerModel(untrack(() => props));
    const shown = $derived(model.shown);
    const area = $derived(model.area);
    const tab = $derived(model.tab);
    const folder = $derived(model.folder);
    const nested = $derived(model.nested);
    const innerShown = $derived(model.inner.shown);
</script>

<div class="tab-preview-layer" {@attach model.mount}>
    {#if model.enabled && shown && area}
        <!-- svelte-ignore a11y_no_static_element_interactions -->
        <div
            class="tab-preview-cover"
            style:left="{model.coverLeft}px"
            style:top="{area.top}px"
            style:width="{model.coveringWidth}px"
            style:height="{area.height}px"
            onpointermove={(event) => model.pointerOnPage(event)}
            onpointerdown={() => model.close()}
        ></div>
        {#if folder || tab}
            <PreviewSurface appearance={props.session.appearance} state={model.outer} row={shown.row} edge={model.edge}>
                {#if folder}
                    {#key folder.id}
                        <FolderPreviewCard layer={model} row={props.folderRow} />
                    {/key}
                {:else}
                    {#if tab}
                        <TabPreviewCard
                            session={props.session}
                            {tab}
                            pageId={model.page(tab.id)}
                            picture={model.picture(tab.id)}
                        />
                    {/if}
                {/if}
            </PreviewSurface>
        {/if}
        {#if nested && innerShown}
            <PreviewSurface
                appearance={props.session.appearance}
                state={model.inner}
                parent={model.outer}
                row={innerShown.row}
                edge={model.nestedEdge(innerShown.row)}
            >
                <TabPreviewCard
                    session={props.session}
                    tab={nested}
                    pageId={model.page(nested.id)}
                    picture={model.picture(nested.id)}
                />
            </PreviewSurface>
        {/if}
    {/if}
</div>
