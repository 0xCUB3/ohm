<script lang="ts">
    import { untrack } from "svelte";

    import { SplitNameFieldModel } from "./SplitNameFieldModel.svelte";

    /** The split's name being edited in place: Enter or leaving keeps it, Escape cancels. */
    let { initial, onDone }: { initial: string; onDone: (name: string | null) => void } = $props();

    const model = new SplitNameFieldModel(
        untrack(() => initial),
        {
            finish(name) {
                onDone(name);
            },
        },
    );
</script>

<input
    {@attach model.focus()}
    class="rename-field"
    value={model.initialValue}
    placeholder={model.label}
    aria-label={model.label}
    onclick={(event) => event.stopPropagation()}
    onkeydown={(event) => model.keyDown(event)}
    onfocusout={(event) => model.focusOut(event)}
/>
