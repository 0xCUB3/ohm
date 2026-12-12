<script lang="ts">
    import type { SettingsRow } from "@ohm/contracts";
    import { motion } from "@ohm/design";

    import { Timed } from "../animation/Timed";
    import type { AppearanceAccent } from "./AppearanceAccent";
    import { Switch } from "./controls";
    import type { SettingsPageModel } from "./SettingsPageModel.svelte";
    import SettingsRowFrame from "./SettingsRowFrame.svelte";

    /**
     * The accent row the core leaves to the platform (`SettingsSurface.appearanceAccent`),
     * as the Mac's `BrowserAppearanceAccentRow`: the row's frame with its reset, the
     * color well, which keeps its place hidden while the Space's accent is in charge,
     * and the switch.
     */
    let { row, page, accent }: { row: SettingsRow; page: SettingsPageModel; accent: AppearanceAccent } = $props();

    const id = $props.id();
</script>

<SettingsRowFrame {row} {page} htmlFor={id}>
    <input
        class="settings-accent-color"
        class:waiting={accent.follows}
        style:transition={Timed.transitionStyle("opacity", motion.surface)}
        type="color"
        aria-label={accent.wellLabel}
        aria-hidden={accent.follows}
        disabled={accent.follows || !row.isEnabled}
        value={accent.wellColor}
        oninput={(event) => accent.pick(event.currentTarget.value)}
    />
    <Switch {id} checked={accent.follows} disabled={!row.isEnabled} onChange={(follows) => accent.follow(follows)} />
</SettingsRowFrame>

<style>
    .waiting {
        opacity: 0;
    }
</style>
