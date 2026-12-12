<script lang="ts">
    import { untrack } from "svelte";

    import { DesignLayout } from "@ohm/contracts";
    import { motion } from "@ohm/design";

    import { Presence } from "../../animation/Presence";
    import type { CoreMenuPresenter } from "../../shell/ContextMenu/CoreMenuPresenter";
    import ProgressRing from "../../shell/DownloadsPanel/ProgressRing.svelte";
    import SymbolIcon from "../../SymbolIcon.svelte";
    import type { UtilityPresentation } from "../UtilityPresentation.svelte";
    import { CommonListsButtonModel } from "./CommonListsButtonModel.svelte";
    import NotificationBadge from "./NotificationBadge.svelte";

    /**
     * The switcher's page-side accessory, matching the Mac's
     * BrowserSpaceSwitcherCommonListsButton: one control for Archive, History
     * and Downloads, wearing the symbol of the list it opens and badged while
     * downloads have finished unseen.
     */
    let {
        presentation,
        menus,
    }: {
        /** The window's open list, which the button opens and closes, and the badge it wears. */
        presentation: UtilityPresentation;
        /** The window's menus, which the button's own opens on. */
        menus: CoreMenuPresenter;
    } = $props();

    const button = new CommonListsButtonModel(
        untrack(() => presentation),
        untrack(() => menus),
    );
</script>

<button
    {@attach (element) => presentation.attachTrigger(element)}
    class={["chrome-button common-lists-button", button.isExpanded && "expanded"]}
    aria-label={button.openedSurface.title}
    {...{ "aria-description": button.ariaDescription }}
    aria-expanded={button.isExpanded}
    title={button.tooltip}
    style:transform={button.transformStyle}
    onclick={() => presentation.toggleLists()}
    onpointerdown={(event) => button.handlePointerDown(event)}
    onkeydown={(event) => button.handleKeyDown(event)}
    onkeyup={(event) => button.handleKeyUp(event)}
    onblur={() => button.handleBlur()}
    oncontextmenu={(event) => button.handleContextMenu(event)}
>
    {#if button.showsProgress}
        <span
            class="common-lists-progress"
            style:--download-progress-ink={button.progressInk}
            transition:Presence.transition={{ pose: { opacity: 0 }, timing: motion.contentState }}
        >
            <ProgressRing
                value={button.badgeProgress}
                size={button.progressDiameter}
                lineWidth={DesignLayout.downloadControlStroke.points}
            />
        </span>
    {/if}
    <span class="common-lists-symbol" {@attach (node) => button.attachBounce(node)}>
        <SymbolIcon name={button.openedSurface.symbol} size={16} strokeWidth={button.symbolStrokeWidth} />
    </span>
    {#if button.showsBadge}
        <NotificationBadge
            count={button.badgeCount}
            usesDangerTint={button.badgeUsesDangerTint}
            accent={button.badgeColor}
            tone={button.badgeTone}
            progress={null}
        />
    {/if}
</button>
