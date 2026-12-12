import { DesignMotion } from "@ohm/contracts";
import { motion } from "@ohm/design";

import { Timed } from "../../animation/Timed";

/** The floating lift's flight and handoff, as in BrowserSidebarLandingPresenter. */
export class SidebarLanding {
    // #region Static Variables

    private static readonly expiration = 1000;
    private static readonly ease = [
        DesignMotion.sidebarLandingFirstControlX,
        DesignMotion.sidebarLandingFirstControlY,
        DesignMotion.sidebarLandingSecondControlX,
        DesignMotion.sidebarLandingSecondControlY,
    ] as const;

    // #endregion

    // #region Variables

    private readonly preview: HTMLElement;
    private readonly originalBounds: DOMRect;
    private flight: Animation | undefined;
    private hiddenRows: Animation[] = [];
    private deadline: ReturnType<typeof setTimeout> | undefined;
    private handoff = 0;

    // #endregion

    // #region Constructors

    public constructor(
        private readonly source: HTMLElement,
        private readonly host: HTMLElement,
    ) {
        this.originalBounds = source.getBoundingClientRect();
        this.preview = source.cloneNode(true) as HTMLElement;
        this.preview.style.borderRadius = getComputedStyle(source).borderRadius;
    }

    // #endregion

    // #region Actions - Flight

    /** The presentation from which the flight can take over before layout changes. */
    public drawn(): DOMRect {
        return this.source.isConnected ? this.source.getBoundingClientRect() : this.originalBounds;
    }

    /** Joins a visible button, or hands off to rows laid out in their final slots. */
    public fly(
        bounds: DOMRect,
        destination: DOMRect,
        join: { readonly x: number; readonly y: number } | null,
        rows: readonly HTMLElement[],
    ): void {
        if (!this.host.isConnected || !bounds.width || !bounds.height || !destination.width || !destination.height)
            return;
        const preview = this.preview;
        Object.assign(preview.style, {
            left: "0px",
            top: "0px",
            width: `${bounds.width}px`,
            height: `${bounds.height}px`,
            translate: "none",
            transform: "none",
            transformOrigin: "0 0",
        });
        preview.classList.add("landing");
        this.host.append(preview);
        const zero = preview.getBoundingClientRect();
        preview.style.translate = `${bounds.left - zero.left}px ${bounds.top - zero.top}px`;

        const reduced = Timed.reducesMotion();
        const width = destination.width / bounds.width;
        const height = destination.height / bounds.height;
        const fit = Math.min(1, width, height);
        const x = join ? destination.left + destination.width / 2 - join.x * fit : destination.left;
        const y = join ? destination.top + destination.height / 2 - join.y * fit : destination.top;
        const transform = `translate(${x - bounds.left}px, ${y - bounds.top}px) scale(${join ? fit : width}, ${join ? fit : height})`;
        const { duration, css: easing } = Timed.of({
            duration: reduced ? motion.dismissal.duration : DesignMotion.dragSource.durationMilliseconds / 1000,
            ease: SidebarLanding.ease,
        });
        const frames = reduced
            ? [{ opacity: 1 }, { opacity: 0 }]
            : [
                  { transform: "none", opacity: 1 },
                  { transform, opacity: join ? 0 : 1 },
              ];
        if (!reduced && !join) {
            this.hiddenRows = rows.map((row) => row.animate([{ opacity: 0 }, { opacity: 0 }], { fill: "both" }));
        }
        this.flight = preview.animate(frames, { duration, easing, fill: "both" });
        this.flight.onfinish = () => {
            if (join || reduced) {
                this.clear();
                return;
            }
            this.revealRows();
            // Leave the art at the destination through the row's first display turn.
            this.handoff = requestAnimationFrame(() => {
                this.handoff = requestAnimationFrame(() => this.clear());
            });
        };
        this.deadline = setTimeout(() => this.clear(), SidebarLanding.expiration);
    }

    public clear(): void {
        clearTimeout(this.deadline);
        cancelAnimationFrame(this.handoff);
        this.flight?.cancel();
        this.revealRows();
        this.preview.remove();
    }

    private revealRows(): void {
        for (const hidden of this.hiddenRows) hidden.cancel();
        this.hiddenRows = [];
    }

    // #endregion
}
