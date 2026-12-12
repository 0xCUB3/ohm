<script lang="ts">
    import type { Snippet } from "svelte";

    import { Presence } from "../../../animation/Presence";
    import { ChromeButtonPress } from "../../ChromeButtonPress";
    import { SheetModel } from "./SheetModel.svelte";

    /**
     * A dialog as the Mac's alert sheet draws one: its question above, its
     * buttons below, the second before the primary one, as Cancel stands
     * before OK. Enter answers with the primary button, and Escape as
     * `onEscape` says, which is the second button unless that would go ahead
     * with something the person should choose.
     *
     * It comes in as it is drawn and goes with the block that holds it, so a
     * view puts it straight in the block that shows it, as a backdrop's.
     */
    let {
        title,
        primary,
        secondary,
        warning = false,
        destructive = false,
        focusSecondary = false,
        invoker,
        onPrimary,
        onSecondary,
        onEscape,
        children,
    }: {
        title: string;
        primary: string;
        secondary?: string;
        warning?: boolean;
        /** The primary button deletes or clears, which the Mac's alert draws in red on a tint of it. */
        destructive?: boolean;
        focusSecondary?: boolean;
        invoker?: HTMLElement;
        onPrimary: () => void;
        onSecondary?: () => void;
        onEscape: () => void;
        children?: Snippet;
    } = $props();

    const sheet = new SheetModel({
        get onPrimary() {
            return onPrimary;
        },
        get onSecondary() {
            return onSecondary;
        },
        get onEscape() {
            return onEscape;
        },
    });
</script>

<div
    class={["sheet", warning && "warning", sheet.wraps && "wraps"]}
    role="alertdialog"
    aria-modal="true"
    aria-label={title}
    transition:Presence.surface|global={SheetModel.presence}
>
    <!-- svelte-ignore a11y_no_noninteractive_element_interactions -->
    <form
        tabindex="-1"
        onsubmit={(event) => sheet.submit(event)}
        onkeydown={(event) => sheet.press(event)}
        {@attach sheet.hold(focusSecondary, invoker)}
    >
        <div class="sheet-body" {@attach sheet.measure()}>
            <h2 class="sheet-title">{title}</h2>
            {@render children?.()}
        </div>
        <div class="sheet-actions">
            {#if secondary}<button
                    type="button"
                    class="sheet-button"
                    onclick={() => sheet.second()}
                    {@attach ChromeButtonPress.filled}
                >
                    {secondary}
                </button>{/if}
            <button
                type="submit"
                class={["sheet-button primary", destructive && "destructive"]}
                {@attach ChromeButtonPress.filled}
            >
                {primary}
            </button>
        </div>
    </form>
</div>
