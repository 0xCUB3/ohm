<script lang="ts">
    import type { Snippet } from "svelte";
    import type { HTMLButtonAttributes } from "svelte/elements";

    import { glyphs } from "@ohm/design";

    import SymbolIcon from "../SymbolIcon.svelte";
    import { ChromeButtonPress } from "./ChromeButtonPress";

    /** One of the window's small symbol buttons. */
    let {
        symbol,
        children,
        label,
        onClick,
        disabled = false,
        pressed,
        hasPopup,
        className,
        role = glyphs.compactControl,
        size = role.size,
    }: {
        symbol?: string;
        children?: Snippet;
        label: string;
        /** Hears the click with the button, for a menu that opens below it. */
        onClick?: (button: HTMLButtonElement, event: MouseEvent) => void;
        disabled?: boolean;
        pressed?: boolean;
        hasPopup?: HTMLButtonAttributes["aria-haspopup"];
        className?: string;
        role?: typeof glyphs.toolbar;
        /** The symbol's box. */
        size?: number;
    } = $props();
</script>

<button
    type="button"
    class={className ? `chrome-button ${className}` : "chrome-button"}
    aria-label={label}
    aria-haspopup={hasPopup}
    aria-pressed={pressed}
    title={label}
    {disabled}
    onclick={(event) => onClick?.(event.currentTarget, event)}
    {@attach ChromeButtonPress.surface}
>
    {#if children}
        {@render children()}
    {:else if symbol}
        <SymbolIcon name={symbol} {role} {size} />
    {/if}
</button>
