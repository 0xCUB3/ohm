<script lang="ts">
    import type { UtilityListSections } from "@ohm/contracts";

    import type { UtilityListModel } from "./UtilityListModel.svelte";

    /**
     * A utility list's rows under their time sections' headings, newest first,
     * as the Mac's BrowserUtilityListSectionList. A click on the space between
     * the rows puts the list away.
     */
    let { answer, list }: { answer: UtilityListSections; list: UtilityListModel } = $props();
</script>

<!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_static_element_interactions -->
<div class="utility-sections" onclick={(event) => list.dismissIfBlank(event)}>
    {#each answer.sections as section (section.id)}
        <!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_static_element_interactions -->
        <section class="utility-section" onclick={(event) => list.dismissIfBlank(event)}>
            <h3 class="utility-section-title">{section.title}</h3>
            {#each section.rows as row (row.id)}
                {@const view = list.rows.of(row)}
                <view.component {...view.props} />
            {/each}
        </section>
    {/each}
</div>
