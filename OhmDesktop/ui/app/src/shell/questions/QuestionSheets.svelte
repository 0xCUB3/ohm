<script lang="ts">
    import { Presence } from "../../animation/Presence";
    import { SheetModel } from "../prompts/PromptSheet/SheetModel.svelte";
    import type { WindowQuestions } from "./WindowQuestions.svelte";

    /**
     * The window's question sheet (`WindowQuestions`), over its cards: the
     * question asked, drawn by the view it names, on a backdrop that fades in
     * as it comes and out as it goes, as the Space questions' did. A question
     * asked in place of another takes its own backdrop; one the core words
     * again keeps its sheet.
     */
    let { questions }: { questions: WindowQuestions } = $props();
</script>

{#each questions.view ? [questions.view] : [] as view (view.key)}
    <div class="sheet-backdrop">
        <div class="sheet-scrim" transition:Presence.surface|global={SheetModel.backdrop}></div>
        <view.component {...view.props} />
    </div>
{/each}
