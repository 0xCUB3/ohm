<script lang="ts" generics="T">
    import { untrack } from "svelte";

    import { ChromeButtonPress } from "../../shell/ChromeButtonPress";
    import SymbolIcon from "../../SymbolIcon.svelte";
    import { PickerModel, type PickerProps } from "./PickerModel.svelte";
    import Row from "./Row.svelte";

    const props: PickerProps<T> = $props();
    const picker = new PickerModel(untrack(() => props));
    const id = $props.id();
</script>

<Row title={props.title} subtitle={props.subtitle} htmlFor={id} onReset={picker.canReset ? () => picker.reset() : null}>
    <span class="settings-select">
        <select
            {id}
            value={picker.index}
            disabled={props.disabled}
            onchange={(event) => picker.choose(event)}
            {@attach ChromeButtonPress.surface}
        >
            {#each props.choices as choice, at (at)}
                <option value={at}>{choice.label}</option>
            {/each}
        </select>
        <SymbolIcon name="chevron.up.chevron.down" size={11} class="settings-select-glyph" />
    </span>
</Row>
