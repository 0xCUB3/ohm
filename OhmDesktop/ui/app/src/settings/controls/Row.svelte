<script lang="ts">
    import type { Snippet } from "svelte";

    import { motion as tokens } from "@ohm/design";

    import { Timed } from "../../animation/Timed";
    import { ChromeButtonPress } from "../../shell/ChromeButtonPress";
    import SymbolIcon from "../../SymbolIcon.svelte";
    import { SettingsRowTitle } from "./SettingsRowTitle";

    /**
     * OhmSettingRow: the title, and the subtitle under it, on the left, and
     * the control on the right; a row that changed from how it ships offers to
     * go back, beside its title and in its menu.
     */
    let {
        title,
        subtitle,
        onReset,
        children,
        htmlFor,
        testId,
        accessory,
        onContextMenu,
    }: {
        title: string | Snippet;
        subtitle?: string | Snippet;
        onReset?: (() => void) | null;
        children?: Snippet;
        /** The control the title labels. */
        htmlFor?: string;
        /** The row's handle for tests, the accessibility identifier the Mac's control ships with. */
        testId?: string | null;
        /** What sits beside the title on its line, as a reset that keeps its slot there. */
        accessory?: Snippet;
        /** Opens the row's menu where the person asked for it. */
        onContextMenu?: (event: MouseEvent) => void;
    } = $props();

    const titleId = $props.id();
    SettingsRowTitle.provide(titleId);
</script>

{#snippet text(content: string | Snippet)}
    {#if typeof content === "string"}{content}{:else}{@render content()}{/if}
{/snippet}

<!-- The row's menu repeats what its controls offer, as ShortcutRow's does; the row itself is not a control. -->
<!-- svelte-ignore a11y_no_static_element_interactions -->
<div class="settings-row" data-testid={testId ?? undefined} oncontextmenu={onContextMenu}>
    <div class="settings-row-text">
        <span class="settings-row-title">
            {#if htmlFor}
                <label id={titleId} for={htmlFor}>{@render text(title)}</label>
            {:else}
                <span id={titleId}>{@render text(title)}</span>
            {/if}
            {#if onReset !== undefined && !accessory}
                <button
                    type="button"
                    class="settings-row-reset settings-row-reset-slot"
                    class:shown={onReset}
                    inert={!onReset}
                    style:transition={Timed.transitionStyle("opacity", tokens.surface)}
                    aria-label="Reset to Default"
                    title="Reset to Default"
                    onclick={onReset}
                    {@attach ChromeButtonPress.surface}
                >
                    <SymbolIcon name="arrow.counterclockwise" size={10} strokeWidth={2.75} />
                </button>
            {/if}
            {@render accessory?.()}
        </span>
        {#if subtitle}<span class="settings-row-subtitle">{@render text(subtitle)}</span>{/if}
    </div>
    {#if children}<div class="settings-row-control">{@render children()}</div>{/if}
</div>
