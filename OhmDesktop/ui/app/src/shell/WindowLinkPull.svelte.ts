import { ShouldOpenLinkPull } from "@ohm/contracts";
import type { ShellLinkPull } from "@ohm/core-client";

import type { Session } from "../Session";

/** BrowserPeekPullSession's pointer-following pose, in the window's logical pixels. */
export class WindowLinkPull {
    // #region Static Variables

    private static readonly velocityExpiration = 120;
    private static readonly velocitySmoothing = 35;
    private static readonly minimumInterval = 1;
    private static readonly initialScale = 0.08;
    private static readonly maximumGrowth = 0.72;
    private static readonly scaleDistance = 180;

    // #endregion

    // #region Variables

    public readonly source: DOMRectReadOnly;
    private current: ShellLinkPull;
    private motion = { x: 0, y: 0, scale: 0 };

    public dragging = $state(true);
    public cancelled = false;

    public get x(): number {
        return this.current.x;
    }

    public get y(): number {
        return this.current.y;
    }

    public get scale(): number {
        const distance = Math.hypot(this.x - this.source.x, this.y - this.source.y);
        return (
            WindowLinkPull.initialScale +
            WindowLinkPull.maximumGrowth * (1 - Math.exp(-distance / WindowLinkPull.scaleDistance))
        );
    }

    public get velocity(): readonly number[] {
        return [this.motion.x, this.motion.y, this.motion.scale, this.motion.scale, 0];
    }

    // #endregion

    // #region Constructors

    public constructor(report: ShellLinkPull) {
        this.current = $state.raw(report);
        this.source = new DOMRectReadOnly(report.originX, report.originY);
    }

    // #endregion

    // #region Actions - Following

    public follows(report: ShellLinkPull): boolean {
        return (
            this.current.pageId === report.pageId &&
            this.current.url === report.url &&
            this.source.x === report.originX &&
            this.source.y === report.originY
        );
    }

    public sample(report: ShellLinkPull): void {
        const elapsed = report.time - this.current.time;
        const previousScale = this.scale;
        const dx = report.x - this.x;
        const dy = report.y - this.y;
        this.current = report;
        if (elapsed > WindowLinkPull.velocityExpiration) {
            this.motion = { x: 0, y: 0, scale: 0 };
            return;
        }
        if (elapsed <= WindowLinkPull.minimumInterval) return;
        const weight = Math.min(1, elapsed / WindowLinkPull.velocitySmoothing);
        const speed = 1000 / elapsed;
        this.motion.x += (dx * speed - this.motion.x) * weight;
        this.motion.y += (dy * speed - this.motion.y) * weight;
        this.motion.scale += ((this.scale - previousScale) * speed - this.motion.scale) * weight;
    }

    public accepts(session: Session): Promise<boolean> {
        return session.core.query(
            ShouldOpenLinkPull({
                x: this.x - this.source.x,
                y: this.y - this.source.y,
                velocityX: this.motion.x,
                velocityY: this.motion.y,
            }),
        );
    }

    // #endregion
}
