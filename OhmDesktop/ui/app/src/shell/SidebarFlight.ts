import { type Spring, type SpringCurve, SpringMotion } from "@ohm/design";

// #region Types

/** The position and dressing of the sidebar on its shared animation clock. */
export interface SidebarPose {
    readonly x: number;
    readonly y: number;
    readonly dressing: number;
    readonly shadow: number;
}

// #endregion

/** Compositor tracks for BrowserRootSidebarSurfaceLayer's card, border and shadow. */
export class SidebarFlight {
    // #region Static Variables

    private static readonly samples = 40;

    // #endregion

    // #region Variables

    private readonly horizontal: SpringCurve;
    private readonly vertical: SpringCurve;
    private readonly dressing: SpringCurve;
    private readonly shadow: SpringCurve;
    private readonly animations: readonly Animation[];
    private readonly duration: number;

    /** A phase can hand over on the animation clock before its spring reaches rest. */
    public readonly handoff: Animation | null;

    /** Resolves when this flight settles and rejects if another flight takes over. */
    public get finished(): Promise<Animation[]> {
        return Promise.all(this.animations.map((animation) => animation.finished));
    }

    /** Velocity at the frame being presented, in pixels or opacity units per second. */
    public get velocity(): SidebarPose {
        const elapsed = Math.max(0, Number(this.animations[0]?.currentTime ?? 0));
        const time = elapsed / 1000;
        return {
            x: elapsed < this.duration ? this.horizontal.velocity(time) : 0,
            y: elapsed < this.duration ? this.vertical.velocity(time) : 0,
            dressing: elapsed < this.duration ? this.dressing.velocity(time) : 0,
            shadow: elapsed < this.duration ? this.shadow.velocity(time) : 0,
        };
    }

    // #endregion

    // #region Constructors

    public constructor(
        slot: HTMLElement,
        shadow: HTMLElement | null,
        dressing: readonly HTMLElement[],
        spring: Spring,
        from: SidebarPose,
        to: SidebarPose,
        velocity: SidebarPose,
        handoff: number | null,
    ) {
        const { x, y } = from;
        this.horizontal = SpringMotion.travel(spring, -x, velocity.x);
        this.vertical = SpringMotion.travel(spring, -y, velocity.y);
        this.dressing = SpringMotion.travel(spring, to.dressing - from.dressing, velocity.dressing);
        this.shadow = SpringMotion.travel(spring, to.shadow - from.shadow, velocity.shadow);
        this.duration = Math.max(
            this.horizontal.duration,
            this.vertical.duration,
            this.dressing.duration,
            this.shadow.duration,
        );
        const frames = Array.from({ length: SidebarFlight.samples + 1 }, (_, index) => {
            const offset = index / SidebarFlight.samples;
            if (offset === 1) return { translate: "0px 0px", dressing: to.dressing, shadow: to.shadow };
            const time = (offset * this.duration) / 1000;
            return {
                translate: `${x + this.horizontal.position(time)}px ${y + this.vertical.position(time)}px`,
                dressing: from.dressing + this.dressing.position(time),
                shadow: from.shadow + this.shadow.position(time),
            };
        });
        const options: KeyframeAnimationOptions = { duration: this.duration, fill: "both" };
        const start = performance.now();
        this.animations = [
            slot.animate(
                frames.map(({ translate }) => ({ translate })),
                options,
            ),
            ...(shadow
                ? [
                      shadow.animate(
                          frames.map((pose) => ({ translate: pose.translate, opacity: pose.shadow })),
                          options,
                      ),
                  ]
                : []),
            ...dressing.map((element) =>
                element.animate(
                    frames.map((pose) => ({ opacity: pose.dressing })),
                    options,
                ),
            ),
        ];
        for (const animation of this.animations) animation.startTime = start;
        this.handoff =
            handoff === null ? null : new Animation(new KeyframeEffect(null, [], handoff), document.timeline);
        if (this.handoff) {
            this.handoff.play();
            this.handoff.startTime = start;
        }
    }

    // #endregion

    // #region Actions - Interruption

    /** Gives the next flight control of the same surfaces. */
    public cancel(): void {
        for (const animation of this.animations) animation.cancel();
        this.handoff?.cancel();
    }

    // #endregion
}
