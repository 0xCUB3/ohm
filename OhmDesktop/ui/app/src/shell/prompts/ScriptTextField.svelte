<script lang="ts">
    import { untrack } from "svelte";

    import type { SheetFields } from "./SheetFields";

    /**
     * A script question's one field, under the page's message, named by it,
     * as the Mac's alert holds its `NSTextField`. Its text stays in the field
     * itself (`SheetFields`); it starts with what the page put in it, once.
     */
    let { fields, defaultText, labelledBy }: { fields: SheetFields; defaultText: string; labelledBy: string } =
        $props();

    const field = untrack(() => fields.textField(defaultText));
</script>

<input
    class="sheet-field"
    aria-labelledby={labelledBy}
    autocomplete="off"
    spellcheck="false"
    data-autofocus
    {@attach field}
/>
