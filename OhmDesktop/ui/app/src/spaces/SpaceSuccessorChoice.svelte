<script lang="ts">
    import type { SpaceDeletionQuestion } from "./SpaceDeletionQuestion.svelte";

    /** The Mac's choice of the Sub-Space that keeps the group of a primary deleted alone (`BrowserSpaceSuccessorSheet`). */
    let { question }: { question: SpaceDeletionQuestion } = $props();
</script>

<select
    class="sheet-field sheet-choice"
    aria-label="New primary"
    data-testid="space-deletion-successor"
    value={question.successor?.spaceId ?? ""}
    onchange={(event) => question.choose(event.currentTarget.value)}
>
    {#each question.successors as candidate (candidate.spaceId)}
        <option value={candidate.spaceId}>{candidate.name}</option>
    {/each}
</select>
