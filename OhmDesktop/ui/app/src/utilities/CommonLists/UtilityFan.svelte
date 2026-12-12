<script lang="ts">
    import { untrack } from "svelte";

    import { glyphs } from "@ohm/design";

    import { RovingFocus } from "../../shell/RovingFocus";
    import SymbolIcon from "../../SymbolIcon.svelte";
    import type { UtilityPresentation } from "../UtilityPresentation.svelte";
    import NotificationBadge from "./NotificationBadge.svelte";
    import { UtilityFanModel } from "./UtilityFanModel.svelte";

    /**
     * The Mac's BrowserUtilityFanControl: Archive, History and Downloads
     * fanned out from the lists button onto the page beside the sidebar, with
     * the shown list highlighted in the Space's colour.
     */
    let {
        presentation,
    }: {
        /** The window's open list, which the fan shows and changes, and the button it comes out of. */
        presentation: UtilityPresentation;
    } = $props();

    const fan = new UtilityFanModel(untrack(() => presentation));
</script>

<div class="utility-fan" inert={!fan.isExpanded} aria-hidden={!fan.isExpanded} {@attach RovingFocus.toolbar.attach()}>
    {#each fan.surfaces as surface, index (surface.name)}
        <button
            class={["utility-fan-button", fan.isSelected(surface) && "selected"]}
            style:background={fan.backgroundStyle(surface)}
            {@attach (element) => fan.attach(element, index)}
            title={surface.title}
            aria-label={surface.title}
            aria-pressed={fan.isSelected(surface)}
            {...{ "aria-description": fan.ariaDescriptionFor(surface) }}
            onclick={() => presentation.present(surface)}
            onkeydown={(event) => fan.dismissFromKey(event)}
        >
            <SymbolIcon
                name={fan.symbolFor(surface)}
                size={glyphs.paletteIntent.size}
                strokeWidth={fan.strokeWidthFor(surface)}
            />
            {#if fan.showsBadgeFor(surface)}
                <NotificationBadge
                    count={fan.badgeCount}
                    usesDangerTint={fan.badgeUsesDangerTint}
                    accent={fan.badgeColor}
                    tone={fan.badgeTone}
                    progress={fan.badgeProgress}
                />
            {/if}
        </button>
    {/each}
</div>
