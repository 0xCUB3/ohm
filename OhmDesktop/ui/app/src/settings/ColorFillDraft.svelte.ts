import { untrack } from "svelte";

import {
    type BrandColor,
    BrandColorStatics,
    type ColorFill,
    ColorFillStatics,
    HarmonizedFill,
    type SpectrumHue,
} from "@ohm/contracts";
import { CoreRejection, type OhmKernel } from "@ohm/core-client";

import type { CoreConnection } from "../Session";
import { ColorWheelPoint } from "../spaces/ColorWheelPoint";
import { metrics } from "./color-popover";
import type { EditedFill } from "./SpaceAppearance/EditedFill";

/**
 * The color popover's copy of the fill its well holds, as the Mac's
 * `OhmColorPopover` keeps one with its `OhmColorStops`: each color with an
 * identity of its own while it stays, so a handle pops in and out as its
 * color comes and goes; which colors Ohm placed and the person has not
 * moved since; and, while the colors are linked, the shape they had when a
 * move began, which every linked move turns and scales as a whole. A color
 * Ohm adds is the core's (`HarmonizedFill`); taking one out, moving one and
 * turning the gradient are changes to this copy. It opens on the fill as the
 * core says a popover edits it (`DrawnFill.straight`), every gradient running
 * straight, as the Mac's popover makes it (`OhmColorPopover`), and hands
 * the well that fill when it differs from the well's.
 *
 * The copy reaches the well at most `commitInterval` apart, and further
 * apart while the window is still drawing the last one; `flush` hands over
 * what is pending at once, as the popover closes. A fill the well takes from
 * elsewhere replaces the copy only once nothing of the copy's own is on its
 * way, so a change arriving while the person drags never moves the handle
 * under the pointer. Construct it while a component initializes.
 */
export class ColorFillDraft {
    // #region Static Variables

    /** How far apart two numbers may be and still be the same number, as each platform keeps them. */
    private static readonly sameNumber = 1e-9;

    // #endregion

    // #region Variables

    private readonly core: OhmKernel;
    private readonly well: EditedFill;
    /** The indices of the colors Ohm placed and the person has not moved. */
    private placed = new Set<number>();
    /** The colors as they stood on the wheel when linked moves began, or null until the next one. */
    private shape: readonly ColorWheelPoint[] | null = null;
    private nextIdentity = 1;
    private pending: number | null = null;
    private pace: number = metrics.commitInterval;
    private current: ColorFill;
    private identities: readonly number[];
    private selected = $state(0);
    private springing = $state(false);
    private linked = $state(true);

    /** The copy as it stands. */
    public get fill(): ColorFill {
        return this.current;
    }

    /** Each color's identity, in order, which its handle is keyed by. */
    public get ids(): readonly number[] {
        return this.identities;
    }

    /** The chosen color's place, which Brightness and the spectrum set. */
    public get chosenIndex(): number {
        return Math.min(this.selected, this.current.colors.length - 1);
    }

    /** The chosen color. */
    public get chosenColor(): BrandColor {
        return this.current.colors[this.chosenIndex];
    }

    /** The chosen color as the wheel reads it. */
    public get chosen(): ColorWheelPoint {
        return ColorWheelPoint.of(this.chosenColor);
    }

    /** Whether the fill is a gradient, which shows the link. */
    public get isGradient(): boolean {
        return this.current.colors.length > ColorFillStatics.minimumColors;
    }

    /** Whether the fill is a gradient whose kind runs toward a direction, which the angle knob turns. */
    public get showsDirection(): boolean {
        return this.isGradient && this.current.kind.takesDirection;
    }

    /** Whether another color fits, as the core keeps a fill's colors. */
    public get canAdd(): boolean {
        return this.current.colors.length < ColorFillStatics.maximumColors;
    }

    /** Whether a color can go, leaving the fewest a fill holds. */
    public get canRemove(): boolean {
        return this.current.colors.length > ColorFillStatics.minimumColors;
    }

    /** Whether the handles spring to their places, as a pick does, rather than follow the pointer at once. */
    public get springs(): boolean {
        return this.springing;
    }

    /** Whether moving one color orbits the rest with it. */
    public get isLinked(): boolean {
        return this.linked;
    }

    /** The colors the Brightness track runs through: the chosen color from black to white. */
    public get brightnessTrack(): readonly BrandColor[] {
        const chosen = this.chosen;
        return Array.from(
            { length: metrics.trackSteps + 1 },
            (_, step) => chosen.withLightness(step / metrics.trackSteps).color,
        );
    }

    // #endregion

    // #region Constructors

    /**
     * A copy of `well`'s fill as the core says a popover edits it, which asks
     * `connection`'s core for the colors it adds and hands `flush` the way to
     * hand over what is pending. The well must already hold a fill the core
     * drew.
     */
    public constructor(connection: CoreConnection, well: EditedFill, flush: { current: (() => void) | null }) {
        this.core = connection.core;
        this.well = well;
        const drawn = untrack(() => well.drawn);
        if (!drawn) throw new Error("A color popover opens only on a fill the core has drawn.");
        this.current = $state.raw(drawn.straight);
        this.identities = $state.raw(drawn.straight.colors.map(() => this.nextIdentity++));
        $effect(() => this.followWell(this.well.drawn?.picked ?? null, this.well.isSettled));
        flush.current = () => this.flush();
        $effect(() => () => this.release(flush));
        if (!this.drawsSame(drawn.picked)) this.schedule();
    }

    // #endregion

    // #region Actions - Colors

    /** Chooses the color at `index`. */
    public choose(index: number): void {
        this.selected = index;
    }

    /**
     * Moves the color at `index` to `color`, which makes it the person's.
     * Linked, the rest orbit with it as the gradient stood when linked moves
     * began; unlinked, no other color moves. `springs` says the handles
     * spring there, as a pick does, rather than follow the pointer.
     */
    public move(color: BrandColor, index: number, springs: boolean): void {
        const colors = this.current.colors;
        if (index < 0 || index >= colors.length) return;
        if (!this.linked || !this.isGradient) {
            this.shape = null;
            this.placed.delete(index);
            this.edit({ ...this.current, colors: colors.map((each, at) => (at === index ? color : each)) }, springs);
            return;
        }
        if (this.shape?.length !== colors.length) this.shape = colors.map((each) => ColorWheelPoint.of(each));
        const from = this.shape[index];
        const to = ColorWheelPoint.of(color);
        const orbited = this.shape.map((stop, at) => (at === index ? color : stop.orbiting(from, to).color));
        this.placed.delete(index);
        this.edit({ ...this.current, colors: orbited }, springs);
    }

    /** Sets the chosen color's lightness, held short of black and white so it keeps its hue. */
    public brighten(lightness: number): void {
        const held = Math.min(Math.max(lightness, ColorWheelPoint.edgeLightness), 1 - ColorWheelPoint.edgeLightness);
        this.move(this.chosen.withLightness(held).color, this.chosenIndex, false);
    }

    /** Sets the chosen color to `hue`'s, as a spectrum swatch does. */
    public pick(hue: SpectrumHue): void {
        this.move(hue.color, this.chosenIndex, true);
    }

    /** Whether the chosen color looks the same as `hue`'s, allowing for rounding, as the core's colors match. */
    public isPicked(hue: SpectrumHue): boolean {
        const chosen = this.chosenColor;
        const within = BrandColorStatics.matchTolerance;
        return (
            Math.abs(chosen.red - hue.color.red) < within &&
            Math.abs(chosen.green - hue.color.green) < within &&
            Math.abs(chosen.blue - hue.color.blue) < within
        );
    }

    /** Adds a color where Ohm's harmony puts it, as the core places it, and chooses it. */
    public async add(): Promise<void> {
        if (!this.canAdd) return;
        const asked = this.current;
        let answer: ColorFill;
        try {
            answer = await this.core.query(HarmonizedFill({ fill: asked, ohmPlacedSecond: this.placed.has(1) }));
        } catch (error) {
            // A fill the core refuses to add to keeps its colors; any other failure is not a refusal.
            if (error instanceof CoreRejection) return;
            throw error;
        }
        // A copy the person changed while the core answered keeps their change.
        if (this.current !== asked || answer.colors.length <= asked.colors.length) return;
        this.shape = null;
        this.identities = [...this.identities, this.nextIdentity++];
        this.placed.add(answer.colors.length - 1);
        this.edit({ ...asked, colors: answer.colors }, true);
        this.selected = answer.colors.length - 1;
    }

    /** Takes the chosen color out, leaving the rest where they are. */
    public remove(): void {
        if (!this.canRemove) return;
        const index = this.chosenIndex;
        this.shape = null;
        this.identities = this.identities.filter((_, at) => at !== index);
        this.placed = new Set([...this.placed].filter((at) => at !== index).map((at) => (at > index ? at - 1 : at)));
        this.edit({ ...this.current, colors: this.current.colors.filter((_, at) => at !== index) }, true);
        this.selected = Math.min(index, this.current.colors.length - 1);
    }

    /** Turns the gradient toward `degrees`. */
    public turn(degrees: number): void {
        this.edit({ ...this.current, degrees }, false);
    }

    /** Links or unlinks the colors; the next linked move starts from the colors as they are then. */
    public toggleLink(): void {
        this.linked = !this.linked;
        this.shape = null;
    }

    /**
     * Takes `incoming`, the well's fill as it changed elsewhere, unless it
     * draws the same as the copy, or the copy has a change of its own still
     * on its way to the well.
     */
    public follows(incoming: ColorFill): void {
        if (this.pending !== null || this.drawsSame(incoming)) return;
        this.current = incoming;
        if (this.identities.length !== incoming.colors.length) {
            this.identities = incoming.colors.map(() => this.nextIdentity++);
            this.placed = new Set();
        }
        this.shape = null;
    }

    /** Hands the well what is pending at once, as the popover closes. */
    public flush(): void {
        if (this.pending === null) return;
        window.clearTimeout(this.pending);
        this.pending = null;
        this.well.commit(this.current);
    }

    /** Hands over what is pending as the popover goes, and lets its flush go. */
    private release(flush: { current: (() => void) | null }): void {
        this.flush();
        flush.current = null;
    }

    private edit(next: ColorFill, springs: boolean): void {
        this.current = next;
        this.springing = springs;
        this.schedule();
    }

    /** Hands the copy over once the pace has passed; waking late slows the pace, waking on time quickens it. */
    private schedule(): void {
        if (this.pending !== null) return;
        const wait = this.pace;
        const asked = performance.now();
        this.pending = window.setTimeout(() => this.commit(wait, asked), wait);
    }

    private commit(wait: number, asked: number): void {
        const late = performance.now() - asked - wait;
        this.pace =
            late > metrics.lateness
                ? Math.min(wait + late, metrics.slowestCommitInterval)
                : Math.max(wait - metrics.paceStep, metrics.commitInterval);
        this.pending = null;
        this.well.commit(this.current);
    }

    /** Follows the well's fill once the person's last change has reached it. */
    private followWell(incoming: ColorFill | null, settled: boolean): void {
        untrack(() => {
            if (incoming && settled) this.follows(incoming);
        });
    }

    /** Whether `other` draws as the copy does: its colors, and for a gradient its kind and direction. */
    private drawsSame(other: ColorFill): boolean {
        const colors = this.current.colors;
        if (other.colors.length !== colors.length) return false;
        if (!colors.every((color, at) => this.sameColor(color, other.colors[at]))) return false;
        return (
            colors.length === ColorFillStatics.minimumColors ||
            (other.kind === this.current.kind &&
                Math.abs(other.degrees - this.current.degrees) <= ColorFillDraft.sameNumber)
        );
    }

    private sameColor(left: BrandColor, right: BrandColor): boolean {
        const same = ColorFillDraft.sameNumber;
        return (
            Math.abs(left.red - right.red) <= same &&
            Math.abs(left.green - right.green) <= same &&
            Math.abs(left.blue - right.blue) <= same
        );
    }

    // #endregion
}
