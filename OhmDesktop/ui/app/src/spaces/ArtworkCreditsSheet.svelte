<script lang="ts">
    import { Presence } from "../animation/Presence";
    import { Sheet } from "../shell/prompts/PromptSheet";
    import type { SpaceQuestions } from "./SpaceQuestions.svelte";

    /** The heraldic artwork's credits, as the Mac's Artwork Credits shows them, over the window's cards. */
    let { questions }: { questions: SpaceQuestions } = $props();
</script>

{#if questions.showsCredits}
    <div
        class="sheet-backdrop"
        in:Presence.transition={{ pose: { opacity: 0 }, timing: questions.backdropFade }}
        out:Presence.transition={{ pose: { opacity: 0 }, timing: questions.backdropFade }}
    >
        <Sheet
            title="Artwork Credits"
            primary="Done"
            onPrimary={() => questions.closeCredits()}
            onEscape={() => questions.closeCredits()}
        >
            <div class="sheet-credits" data-testid="artwork-credits">{questions.credits}</div>
        </Sheet>
    </div>
{/if}
