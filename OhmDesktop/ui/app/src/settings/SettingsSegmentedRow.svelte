<script lang="ts">
    import { untrack } from "svelte";

    import type { SettingsRow, SettingsSegmentedControl } from "@ohm/contracts";

    import { Segmented } from "./controls";
    import type { SettingsPageModel } from "./SettingsPageModel.svelte";
    import SettingsRowFrame from "./SettingsRowFrame.svelte";
    import { SettingsSegmentedChoice } from "./SettingsSegmentedChoice";

    /** A row that chooses one of a few options shown side by side (`SettingsSegmentedControl`), as the Mac's segmented pickers. */
    let { row, control, page }: { row: SettingsRow; control: SettingsSegmentedControl; page: SettingsPageModel } =
        $props();

    const choice = new SettingsSegmentedChoice(untrack(() => page));
</script>

<SettingsRowFrame {row} {page}>
    <Segmented
        label={row.title}
        value={choice.selectedIn(control)}
        choices={choice.choicesIn(control)}
        disabled={!row.isEnabled}
        onChange={(option) => choice.choose(option)}
    />
</SettingsRowFrame>
