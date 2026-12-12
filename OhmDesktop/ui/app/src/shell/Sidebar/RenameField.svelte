<script lang="ts">
    import { untrack } from "svelte";

    import { RenameFieldModel } from "./RenameFieldModel.svelte";

    /**
     * A title being renamed in place, as the Mac's rename field: it starts with
     * the whole name selected; Enter or leaving it keeps the name, and Escape
     * cancels.
     */
    let {
        initial,
        placeholder,
        onDone,
    }: {
        initial: string;
        placeholder: string;
        onDone: (title: string | null) => void;
    } = $props();

    const model = new RenameFieldModel(
        untrack(() => initial),
        {
            finish(title) {
                onDone(title);
            },
        },
    );
</script>

<!-- It takes the keys as it appears, from whatever had them. -->
<input
    class="rename-field"
    bind:value={model.draft}
    {placeholder}
    aria-label={placeholder}
    spellcheck={false}
    {@attach model.focus()}
    onfocusin={(event) => event.currentTarget.select()}
    onclick={(event) => event.stopPropagation()}
    onkeydown={(event) => model.keyDown(event)}
    onfocusout={() => model.focusOut()}
/>
