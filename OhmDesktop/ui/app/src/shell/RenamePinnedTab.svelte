<script lang="ts">
    import { untrack } from "svelte";

    import type { TabState } from "@ohm/contracts";

    import type { Session } from "../Session";
    import { PinnedTabRenameModel } from "./PinnedTabRenameModel.svelte";
    import { Sheet } from "./prompts/PromptSheet";

    /** A pinned tile has no room for a field, so its rename asks in a dialog, as the Mac's does. */
    let {
        session,
        spaceId,
        tab,
        onDone,
    }: {
        session: Session;
        spaceId: string;
        tab: TabState;
        onDone: () => void;
    } = $props();

    const model = new PinnedTabRenameModel(
        untrack(() => session),
        untrack(() => spaceId),
        untrack(() => tab),
        {
            done() {
                onDone();
            },
        },
    );
</script>

<Sheet
    title={model.heading}
    primary={model.confirmLabel}
    secondary={model.cancelLabel}
    onPrimary={() => model.commit()}
    onEscape={() => model.cancel()}
>
    <input
        class="sheet-field"
        placeholder={model.fieldLabel}
        aria-label={model.fieldLabel}
        bind:value={model.title}
        onfocusin={(event) => event.currentTarget.select()}
        data-autofocus="true"
    />
</Sheet>
