<script lang="ts">
    import { untrack } from "svelte";

    import { Presence } from "../../animation/Presence";
    import { SheetModel } from "../prompts/PromptSheet/SheetModel.svelte";
    import type { ChoiceQuestion } from "./ChoiceQuestion";
    import { QuestionSheetModel } from "./QuestionSheetModel.svelte";
    import type { WindowQuestions } from "./WindowQuestions.svelte";

    /**
     * A question with its own list of buttons, as the Mac's alert sheet asks
     * it (`BrowserDialogPresenter`): the title and paragraphs above, any
     * fields it takes under them, and its buttons below, the default in the
     * accent. It holds the keyboard until answered (`QuestionSheetModel`).
     */
    let { question, questions }: { question: ChoiceQuestion; questions: WindowQuestions } = $props();

    const sheet = new QuestionSheetModel(
        untrack(() => question),
        untrack(() => questions),
    );
</script>

<div
    class={["sheet", question.warns && "warning", sheet.wraps && "wraps"]}
    role="alertdialog"
    aria-modal="true"
    aria-labelledby={question.titleId}
    aria-describedby={question.describedBy}
    tabindex="-1"
    inert={!sheet.isAsked}
    onkeydown={(event) => sheet.press(event)}
    {@attach sheet.hold()}
    transition:Presence.surface|global={SheetModel.presence}
>
    <div class="sheet-body" {@attach sheet.measure()}>
        <h2 class="sheet-title" id={question.titleId}>{question.title}</h2>
        {#each question.paragraphs as paragraph, index (index)}
            <p class="sheet-message" id={question.paragraphId(index)}>{paragraph}</p>
        {/each}
        {#if question.fields}
            <question.fields.component {...question.fields.props} />
        {/if}
    </div>
    <div class="sheet-actions">
        {#each question.buttons as button, index (index)}
            <button
                type="button"
                class={["sheet-button", button.isDefault && "primary", button.isDestructive && "destructive"]}
                aria-label={button.accessibilityTitle}
                data-default={button.isDefault || undefined}
                onpointerdown={(event) => sheet.beginPress(event)}
                onpointerup={(event) => sheet.finishPress(event, button)}
                onpointercancel={() => sheet.cancelPress()}
                onkeydown={(event) => sheet.pressChoice(event, button)}
                onclick={(event) => sheet.activateChoice(event, button)}
            >
                {button.title}
            </button>
        {/each}
    </div>
</div>
