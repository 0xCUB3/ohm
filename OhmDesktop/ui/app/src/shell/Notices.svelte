<script lang="ts">
    import { untrack } from "svelte";

    import { glyphs } from "@ohm/design";

    import SymbolIcon from "../SymbolIcon.svelte";
    import { type NoticeLayerSource, NoticesModel } from "./NoticesModel.svelte";

    let source: NoticeLayerSource = $props();
    const model = untrack(() => new NoticesModel(source));
</script>

<div class="spoken-status" role="status">
    {#key model.announcementId}{model.announcement}{/key}
</div>
<div class="spoken-status" role="alert">
    {#key model.announcementId}{model.failure}{/key}
</div>
<div class="notices">
    {#each model.notices as shown (shown.id)}
        <div class="notice" {@attach (element) => model.attach(element, shown)}>
            <SymbolIcon name={shown.symbol} size={glyphs.toolbar.size} />
            <span aria-label={shown.accessibilityLabel}>{shown.message}</span>
            {#if shown.action}
                <button
                    type="button"
                    class="notice-action"
                    data-testid="notice-action"
                    onclick={() => model.perform(shown)}
                >
                    {shown.action.title}
                </button>
            {/if}
        </div>
    {/each}
</div>
