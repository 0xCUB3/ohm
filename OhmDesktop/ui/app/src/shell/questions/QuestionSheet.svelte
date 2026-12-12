<script lang="ts">
    import { untrack } from "svelte";

    import { Presence } from "../../animation/Presence";
    import { SheetModel } from "../prompts/PromptSheet/SheetModel.svelte";
    import { QuestionSheetModel } from "./QuestionSheetModel.svelte";
    import type { WindowQuestion } from "./WindowQuestion";
    import type { WindowQuestions } from "./WindowQuestions.svelte";

    /**
     * One question, as the Mac's alert sheet asks it: the title and message
     * above, anything more the question needs under them, and Cancel before
     * the confirm button, drawn as destructive where going ahead deletes or
     * clears. It holds the keyboard until answered (`QuestionSheetModel`).
     */
    let { question, questions }: { question: WindowQuestion; questions: WindowQuestions } = $props();

    const sheet = new QuestionSheetModel(
        untrack(() => question),
        untrack(() => questions),
    );
</script>

<div
    class={["sheet", question.isDestructive && "warning", sheet.wraps && "wraps"]}
    role="alertdialog"
    aria-modal="true"
    aria-labelledby={sheet.titleId}
    aria-describedby={sheet.messageId}
    tabindex="-1"
    inert={!sheet.isAsked}
    onkeydown={(event) => sheet.press(event)}
    {@attach sheet.hold()}
    transition:Presence.surface|global={SheetModel.presence}
>
    <div class="sheet-body" {@attach sheet.measure()}>
        <h2 class="sheet-title" id={sheet.titleId}>{question.title}</h2>
        <p class="sheet-message" id={sheet.messageId}>{question.message}</p>
        {#if question.detail}
            <question.detail.component {...question.detail.props} />
        {/if}
    </div>
    <div class="sheet-actions">
        <button
            type="button"
            class="sheet-button"
            data-answer="cancel"
            onpointerdown={(event) => sheet.beginPress(event)}
            onpointerup={(event) => sheet.finishLocalPress(event, false)}
            onpointercancel={() => sheet.cancelPress()}
            onkeydown={(event) => sheet.pressLocal(event, false)}
            onclick={(event) => sheet.activateLocal(event, false)}
        >
            {sheet.cancelTitle}
        </button>
        <button
            type="button"
            class={["sheet-button primary", question.isDestructive && "destructive"]}
            data-answer="confirm"
            onpointerdown={(event) => sheet.beginPress(event)}
            onpointerup={(event) => sheet.finishLocalPress(event, true)}
            onpointercancel={() => sheet.cancelPress()}
            onkeydown={(event) => sheet.pressLocal(event, true)}
            onclick={(event) => sheet.activateLocal(event, true)}
        >
            {question.confirmTitle}
        </button>
    </div>
</div>
