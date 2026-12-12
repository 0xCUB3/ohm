<script lang="ts">
    import { untrack } from "svelte";

    import type { SettingsNumberControl, SettingsRow } from "@ohm/contracts";

    import type { SettingsPageModel } from "./SettingsPageModel.svelte";
    import SettingsRowFrame from "./SettingsRowFrame.svelte";
    import { SettingsSlider } from "./SettingsSlider.svelte";

    /** A row whose value is a number chosen with a slider (`SettingsNumberControl`), as the Mac's OhmSettingSlider. */
    let { row, control, page }: { row: SettingsRow; control: SettingsNumberControl; page: SettingsPageModel } =
        $props();

    const id = $props.id();
    const slider = new SettingsSlider(untrack(() => page));
</script>

<SettingsRowFrame {row} {page} htmlFor={id}>
    <input
        {id}
        type="range"
        class="settings-appearance-slider"
        disabled={!row.isEnabled}
        style:--filled={slider.filled(control)}
        min={control.minimum}
        max={control.maximum}
        step={control.step ?? "any"}
        value={slider.value(control)}
        aria-valuetext={slider.readout(control)}
        onpointerdown={() => slider.grab()}
        oninput={(event) => slider.pick(control, event.currentTarget.valueAsNumber)}
        onpointerup={() => slider.release()}
        onpointercancel={() => slider.release()}
        onchange={() => slider.release()}
    />
    <span class="forge-readout">{slider.readout(control)}</span>
</SettingsRowFrame>
