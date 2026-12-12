<script lang="ts">
    import type { Snippet } from "svelte";

    import { ChromeButtonPress } from "../../shell/ChromeButtonPress";

    /** A bordered push button in a row or beneath a group. */
    let {
        children,
        onClick,
        destructive,
        disabled,
        label,
        title,
        classes = "settings-button",
    }: {
        children?: Snippet;
        onClick: () => void;
        destructive?: boolean;
        disabled?: boolean;
        label?: string;
        title?: string;
        classes?: string;
    } = $props();
</script>

<button
    type="button"
    class={[classes, destructive && "destructive"]}
    {disabled}
    aria-label={label}
    {title}
    onclick={onClick}
    {@attach ChromeButtonPress.filled}
>
    {@render children?.()}
</button>
