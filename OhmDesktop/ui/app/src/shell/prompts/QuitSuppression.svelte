<script lang="ts">
    import type { QuitConfirmation } from "./QuitConfirmation.svelte";

    /** "Don’t ask again" under "Quit Ohm?", as the Mac's alert shows its suppression button. */
    let { confirmation }: { confirmation: QuitConfirmation } = $props();
</script>

<label class="suppression">
    <input type="checkbox" bind:checked={confirmation.stopsAsking} />
    Don’t ask again
</label>

<style>
    .suppression {
        display: flex;
        align-items: center;
        gap: var(--ohm-space-small);
        margin-top: var(--ohm-space-small);
        font-size: 12px;
    }
</style>
