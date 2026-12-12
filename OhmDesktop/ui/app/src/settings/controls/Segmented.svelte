<script lang="ts" generics="T">
    import { ChromeButtonPress } from "../../shell/ChromeButtonPress";
    import type { Choice } from "./index";
    import { RadioNavigation } from "./RadioNavigation";

    /** A few values side by side, one chosen. */
    let {
        value,
        choices,
        onChange,
        label,
        same = Object.is,
        disabled = false,
    }: {
        value: T;
        choices: readonly Choice<T>[];
        onChange: (value: T) => void;
        label: string;
        same?: (left: T, right: T) => boolean;
        disabled?: boolean;
    } = $props();

    const chosenIndex = $derived(choices.findIndex((choice) => same(choice.value, value)));
</script>

<div class="settings-segmented" role="radiogroup" aria-label={label}>
    {#each choices as choice, index (choice.label)}
        {@const chosen = index === chosenIndex}
        <button
            type="button"
            role="radio"
            aria-checked={chosen}
            class={chosen ? "chosen" : undefined}
            tabindex={chosen || (chosenIndex < 0 && index === 0) ? 0 : -1}
            {disabled}
            onclick={() => onChange(choice.value)}
            onkeydown={RadioNavigation.handler(choices, index, onChange)}
            {@attach ChromeButtonPress.surface}
        >
            {choice.label}
        </button>
    {/each}
</div>
