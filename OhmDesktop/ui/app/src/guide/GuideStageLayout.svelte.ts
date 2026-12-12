import type { GuideChapter } from "@ohm/contracts";
import { motion as tokens } from "@ohm/design";

import type { Timing } from "../animation/MotionTypes";
import { Timed } from "../animation/Timed";

/**
 * Responsive stage geometry for `GettingStartedView`, matching the Mac's
 * `BrowserGettingStartedView.practiceStage(wide:height:)`: measures the guide
 * container via `ResizeObserver` and derives column widths, stage height and
 * practice-window placement.
 */
export class GuideStageLayout {
    // #region Variables

    private measured = $state.raw({ width: 0, height: 0 });

    /** Whether the stage has room for the instructions column beside the practice window. */
    public get wide(): boolean {
        return this.measured.width >= 820;
    }

    /** Outer column padding, in pixels. */
    public get padding(): number {
        return this.measured.width < 600 ? 20 : 30;
    }

    /** Usable stage width inside the 1240px max column and its padding. */
    public get stageWidth(): number {
        return Math.max(0, Math.min(this.measured.width, 1240) - this.padding * 2);
    }

    /** Height of the practice window, clamped as on the Mac. */
    public get height(): number {
        return Math.max(560, Math.min(680, this.measured.height - 175));
    }

    /** Width of the instructions column when beside the practice window. */
    public get instructionsWidth(): number {
        return this.wide ? 280 : 220;
    }

    /** Timing for stage geometry transitions. */
    public get stageTiming(): Timing {
        return Timed.reducesMotion() ? { duration: 0 } : tokens.guideStage;
    }

    /** Timing for chapter instructions fade transitions. */
    public get fadeTiming(): Timing {
        return Timed.reducesMotion() ? { duration: 0 } : tokens.guideChapter;
    }

    // #endregion

    // #region Actions - Layout

    /** Follows `element`'s client box until the returned teardown disconnects the observer. */
    public measure(element: HTMLElement): () => void {
        this.take(element);
        const observer = new ResizeObserver(() => this.take(element));
        observer.observe(element);
        return () => observer.disconnect();
    }

    /** Horizontal offset of the practice window for `chapter`. */
    public windowX(chapter: GuideChapter): number {
        return chapter.showsLessons && this.wide ? this.instructionsWidth + 28 : 0;
    }

    /** Vertical offset of the practice window for `chapter`. */
    public windowY(chapter: GuideChapter): number {
        return chapter.showsLessons && !this.wide ? 310 : 0;
    }

    /** Width of the practice window for `chapter`. */
    public windowWidth(chapter: GuideChapter): number {
        return chapter.showsLessons && this.wide
            ? Math.max(760, this.stageWidth - this.windowX(chapter))
            : this.stageWidth;
    }

    /** Width of the instructions column for the current container size. */
    public instructionsBoxWidth(): number {
        return this.wide ? this.instructionsWidth : this.stageWidth;
    }

    /** Height of the instructions box for the current container size. */
    public instructionsBoxHeight(): number {
        return this.wide ? this.height : 290;
    }

    /** Total stage height for `chapter`. */
    public stageHeight(chapter: GuideChapter): number {
        return this.height + this.windowY(chapter);
    }

    private take(element: HTMLElement): void {
        const width = element.clientWidth;
        const height = element.clientHeight;
        if (width !== this.measured.width || height !== this.measured.height) {
            this.measured = { width, height };
        }
    }

    // #endregion
}
