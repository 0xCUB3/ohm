<script lang="ts">
    import type { BrandColor, SpaceTextTone } from "@ohm/contracts";
    import { motion as tokens } from "@ohm/design";

    import { Presence } from "../../animation/Presence";
    import { BadgeAppearance } from "./BadgeAppearance";

    /**
     * BrowserUtilityNotificationBadge: the unseen count, up to 99, on a capsule
     * of the Space's accent, its count in the tone that reads over it, or of the
     * danger tint, optionally ringed with aggregate download progress.
     */
    let {
        count,
        usesDangerTint,
        accent,
        tone,
        progress,
    }: {
        count: number;
        usesDangerTint: boolean;
        accent: BrandColor;
        tone: SpaceTextTone;
        progress: number | null;
    } = $props();

    const appearance = $derived(new BadgeAppearance(usesDangerTint, accent, tone, progress));
</script>

<span
    class="utility-badge"
    aria-hidden="true"
    style:background={appearance.background}
    style:color={appearance.foreground}
    in:Presence.transition|global={{ pose: BadgeAppearance.hiddenPose, timing: tokens.floatingPane }}
    out:Presence.transition={{ pose: BadgeAppearance.hiddenPose, timing: tokens.floatingPane }}
>
    {count}{#if appearance.progressDash}
        <svg class="utility-badge-ring" viewBox="0 0 100 100" preserveAspectRatio="none">
            <rect
                x="0.75"
                y="0.75"
                width="98.5"
                height="98.5"
                rx="49"
                ry="49"
                pathLength={100}
                stroke-dasharray={appearance.progressDash}
            />
        </svg>
    {/if}
</span>
