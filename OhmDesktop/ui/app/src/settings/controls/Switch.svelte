<script lang="ts">
    import { motion as tokens } from "@ohm/design";

    import { LayoutMotion } from "../../animation/LayoutMotion.svelte";
    import { ChromeButtonPress } from "../../shell/ChromeButtonPress";
    import { SettingsRowTitle } from "./SettingsRowTitle";

    let {
        id,
        checked,
        onChange,
        disabled,
        label,
        title,
        classes = "settings-switch",
        knobClass = "settings-switch-knob",
    }: {
        id?: string;
        checked: boolean;
        onChange: (checked: boolean) => void;
        disabled?: boolean;
        label?: string;
        title?: string;
        classes?: string;
        knobClass?: string;
    } = $props();

    const rowTitleId = SettingsRowTitle.current();
    let knob: HTMLSpanElement | undefined;
    const knobMotion = new LayoutMotion({ element: () => knob, track: () => checked, timing: () => tokens.collection });
</script>

<button
    {id}
    type="button"
    role="switch"
    aria-checked={checked}
    aria-label={label}
    aria-labelledby={label ? undefined : rowTitleId}
    {disabled}
    {title}
    class={[classes, checked && "on"]}
    onclick={() => onChange(!checked)}
    {@attach ChromeButtonPress.surface}
>
    <span bind:this={knob} class={knobClass}></span>
</button>
