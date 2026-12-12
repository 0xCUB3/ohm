import { motion } from "@ohm/design";

import { Timed } from "../animation/Timed";

// #region Types

interface FlightPoint {
    readonly x: number;
    readonly y: number;
}

/** Where a file flies: from the shown card to the lists button, kept below `top`. */
export interface FlightPath {
    readonly from: FlightPoint;
    readonly to: FlightPoint;
    readonly top: number;
}

// #endregion

/**
 * Drives `BrowserMacDownloadFlightIcon`: the file fades in over a beat, flies
 * along a quadratic arc lifted above both ends by a third of the distance (up
 * to 140px), shrinks to a third, and fades out over the last tenth of its arc.
 */
export class FlyingFileModel {
    // #region Static Variables

    private static readonly appearing = Timed.of(motion.downloadFlightAppearance);
    private static readonly flying = Timed.of(motion.downloadFlightTravel);
    private static readonly maximumLift = 140;
    private static readonly liftShare = 0.3;
    private static readonly topMargin = 20;
    private static readonly sampleMilliseconds = 1000 / 60;

    // #endregion

    // #region Variables

    private readonly path: FlightPath;
    private readonly controlX: number;
    private readonly controlY: number;

    // #endregion

    // #region Constructors

    public constructor(path: FlightPath) {
        this.path = path;
        const lift = Math.min(
            FlyingFileModel.maximumLift,
            Math.hypot(path.to.x - path.from.x, path.to.y - path.from.y) * FlyingFileModel.liftShare,
        );
        this.controlX = (path.from.x + path.to.x) / 2;
        this.controlY = Math.max(path.top + FlyingFileModel.topMargin, Math.min(path.from.y, path.to.y) - lift);
    }

    // #endregion

    // #region Actions - Flight

    /** Samples the arc up front so only the compositor moves the tile. */
    public fly(element: HTMLElement, landed: () => void): () => void {
        const appearance = FlyingFileModel.appearing;
        const travel = FlyingFileModel.flying;
        const takeoff = appearance.duration + travel.delay;
        const duration = takeoff + travel.duration;
        const samples = Math.ceil(travel.duration / FlyingFileModel.sampleMilliseconds);
        const keyframes: Keyframe[] = [
            { ...this.frame(0, 0, 0), easing: appearance.css },
            this.frame(0, 1, appearance.duration / duration),
            ...Array.from({ length: samples + 1 }, (_, index) => {
                const time = index / samples;
                return this.frame(travel.easing(time), 1, (takeoff + travel.duration * time) / duration);
            }),
        ];
        const animation = element.animate(keyframes, { duration, fill: "both" });
        animation.onfinish = landed;
        return () => animation.cancel();
    }

    private frame(progress: number, appearance: number, offset: number): Keyframe {
        const x = FlyingFileModel.along(progress, this.path.from.x, this.controlX, this.path.to.x);
        const y = FlyingFileModel.along(progress, this.path.from.y, this.controlY, this.path.to.y);
        const scale = (1 - progress * 0.68) * (0.55 + 0.45 * appearance);
        return {
            offset,
            transform: `translate(${x}px, ${y}px) translate(-50%, -50%) scale(${scale})`,
            opacity: appearance * (1 - Math.min(Math.max((progress - 0.9) / 0.1, 0), 1)),
        };
    }

    private static along(t: number, start: number, control: number, end: number): number {
        const remaining = 1 - t;
        return remaining * remaining * start + 2 * remaining * t * control + t * t * end;
    }

    // #endregion
}
