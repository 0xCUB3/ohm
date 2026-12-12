<script lang="ts">
    import type { SettingsMenuControl } from "@ohm/contracts";

    import { ChromeButtonPress } from "../../shell/ChromeButtonPress";
    import MenuIconView from "../../shell/ContextMenu/MenuIconView.svelte";
    import SymbolIcon from "../../SymbolIcon.svelte";
    import type { SettingsMenuChoice } from "../SettingsMenuChoice.svelte";

    /**
     * A row's menu of options, as the Mac's pop-up button shows one: the
     * chosen option, with its icon where it has one, at the row's trailing
     * edge, which opens the window's menu of every option (`SettingsMenuChoice`).
     * It always shows the option the core has chosen.
     */
    let {
        id,
        label,
        control,
        menu,
        disabled = false,
    }: {
        /** The button's id, which the row's title labels. */
        id: string;
        label: string;
        control: SettingsMenuControl;
        menu: SettingsMenuChoice;
        disabled?: boolean;
    } = $props();

    const selected = $derived(menu.selectedIn(control));
</script>

<span class="settings-select">
    <button
        {id}
        type="button"
        class="settings-select-trigger"
        aria-label={label}
        {...{ "aria-description": selected?.title }}
        aria-haspopup="menu"
        aria-expanded={menu.isOpen}
        {disabled}
        onclick={(event) => void menu.present(event.currentTarget, control)}
        onkeydown={(event) => menu.press(event, control)}
        {@attach ChromeButtonPress.surface}
    >
        {#if selected?.icon}<MenuIconView icon={selected.icon} />{/if}
        <span class="settings-select-title">{selected?.title ?? ""}</span>
    </button>
    <SymbolIcon name="chevron.up.chevron.down" size={11} class="settings-select-glyph" />
</span>
