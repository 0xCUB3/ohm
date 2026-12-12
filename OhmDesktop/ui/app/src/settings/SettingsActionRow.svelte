<script lang="ts">
    import type { SettingsActionControl, SettingsRow } from "@ohm/contracts";

    import SymbolIcon from "../SymbolIcon.svelte";
    import { Button } from "./controls";
    import type { SettingsPageModel } from "./SettingsPageModel.svelte";

    /**
     * A row that is a button (`SettingsActionControl`), as the Mac's bordered buttons in a settings form: at
     * the row's start, or at its end where the core says it stands there, as Appearance's Reset All does.
     */
    let { row, control, page }: { row: SettingsRow; control: SettingsActionControl; page: SettingsPageModel } =
        $props();
</script>

<div class="settings-row" class:ends={control.standsAtEnd} data-testid={row.item.accessibilityIdentifier ?? undefined}>
    <Button onClick={() => page.commit(control.action)} destructive={control.isDestructive} disabled={!row.isEnabled}>
        {#if control.symbol}<SymbolIcon name={control.symbol} size={13} />{/if}
        {control.title}
    </Button>
</div>

<style>
    .ends {
        justify-content: flex-end;
    }
</style>
