<script lang="ts">
    import type { ShortcutBinding } from "@ohm/contracts";

    import SymbolIcon from "../SymbolIcon.svelte";
    import type { ShortcutsModel } from "./ShortcutsModel.svelte";

    /** One command row in Shortcuts, with its recorder and actions menu, as the Mac's BrowserShortcutRow. */
    let { binding, shortcuts }: { binding: ShortcutBinding; shortcuts: ShortcutsModel } = $props();

    const command = $derived(binding.command);
    const recording = $derived(shortcuts.isRecording(command));
</script>

<!-- svelte-ignore a11y_no_static_element_interactions -->
<div class="settings-row shortcut-row" oncontextmenu={(event) => shortcuts.openContextMenu(command, event)}>
    <span class="settings-row-title shortcut-title">{command.title}</span>
    {#if binding.isCustomized}<span class="shortcut-custom">{shortcuts.customBadge}</span>{/if}
    <button
        type="button"
        class={["shortcut-recorder", recording && "recording"]}
        title={shortcuts.recorderHelp}
        aria-label={shortcuts.recorderLabel(command)}
        onclick={(event) => shortcuts.toggleRecord(command, event.currentTarget)}
        onfocusout={() => shortcuts.stopRecording(command)}
        onkeydown={(event) => shortcuts.onRecorderKeyDown(command, event)}
    >
        {shortcuts.recorderText(binding)}
    </button>
    <button
        type="button"
        class="shortcut-actions"
        aria-label={shortcuts.actionsLabel(command)}
        title={shortcuts.actionsHelp}
        onclick={(event) => shortcuts.openActionsMenu(command, event.currentTarget)}
    >
        <SymbolIcon name="ellipsis" size={14} />
    </button>
</div>
