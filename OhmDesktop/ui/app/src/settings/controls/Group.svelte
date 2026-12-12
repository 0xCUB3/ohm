<script lang="ts">
    import type { Snippet } from "svelte";

    import { motion as tokens } from "@ohm/design";

    import { Presence } from "../../animation/Presence";

    /**
     * The Mac's OhmSettingsGroup in a grouped form: a section's title, with a
     * quiet Reset that fades in once something in it changed, its rows on one
     * card, and its footnote beneath.
     */
    let {
        title,
        footer,
        onReset,
        disabled = false,
        trailing,
        children,
    }: {
        title?: string;
        footer?: string | Snippet;
        /** Puts the group's rows back as they ship, offered while any of them changed. */
        onReset?: (() => void) | null;
        /** Whether every row in this group is disabled and waits. */
        disabled?: boolean;
        /** What sits on the header's trailing edge, as a Reset that keeps its place there. */
        trailing?: Snippet;
        children?: Snippet;
    } = $props();

    const id = $props.id();
</script>

<section class={["settings-group", disabled && "disabled"]} aria-labelledby={title ? id : undefined}>
    {#if title || onReset !== undefined || trailing}
        <div class="settings-group-header">
            {#if title}<h3 {id}>{title}</h3>{/if}
            {#if onReset}
                <button
                    type="button"
                    class="settings-group-reset"
                    onclick={onReset}
                    in:Presence.transition|global={{ pose: { opacity: 0 }, timing: tokens.surface }}
                    out:Presence.transition={{ pose: { opacity: 0 }, timing: tokens.surface }}
                >
                    Reset
                </button>
            {/if}
            {@render trailing?.()}
        </div>
    {/if}
    <div class="settings-card" aria-disabled={disabled || undefined} inert={disabled}>{@render children?.()}</div>
    {#if footer}
        <p class="settings-footer">
            {#if typeof footer === "string"}{footer}{:else}{@render footer()}{/if}
        </p>
    {/if}
</section>
