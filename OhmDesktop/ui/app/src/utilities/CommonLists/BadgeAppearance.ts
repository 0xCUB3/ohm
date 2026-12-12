import type { BrandColor, SpaceTextTone } from "@ohm/contracts";

import { BrandColorStyle } from "../../appearance/BrandColorStyle";

/**
 * Resolves the background, foreground and ring dash lengths of a utility
 * notification badge, matching the Mac's `BrowserUtilityNotificationBadge`.
 */
export class BadgeAppearance {
    // #region Static Variables

    public static readonly hiddenPose = { scale: 0.4, opacity: 0 } as const;

    private static readonly dangerBackground = "var(--danger)";
    private static readonly lightForeground = "white";
    private static readonly darkForeground = "black";

    // #endregion

    // #region Variables

    public readonly background: string;
    public readonly foreground: string;
    public readonly progressDash: string | null;

    // #endregion

    // #region Constructors

    /** The badge over `accent`, its count in `tone`, the tone the core gives over that color, or in the danger tint. */
    public constructor(usesDangerTint: boolean, accent: BrandColor, tone: SpaceTextTone, progress: number | null) {
        this.background = usesDangerTint ? BadgeAppearance.dangerBackground : BrandColorStyle.css(accent);
        this.foreground =
            usesDangerTint || tone.readsLight ? BadgeAppearance.lightForeground : BadgeAppearance.darkForeground;
        this.progressDash = progress !== null ? `${Math.max(Math.min(progress, 1), 0.04) * 100} 100` : null;
    }

    // #endregion
}
