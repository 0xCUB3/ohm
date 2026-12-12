import { type Snippet, untrack } from "svelte";
import type { Attachment } from "svelte/attachments";

import { SpacePickerLabel, type SpaceState } from "@ohm/contracts";
import { motion as tokens } from "@ohm/design";

import { Timed } from "../animation/Timed";
import type { WindowAppearance } from "../appearance/WindowAppearance.svelte";
import type { LeafStyle } from "./PagerLeafMotion";
import type { PagerFrame, SpacePager } from "./SpacePager";
import type { SpacePaints } from "./SpacePaints.svelte";
import { SpacePickerMetrics } from "./SpacePickerMetrics";
import type { SpacePickerOverflow } from "./SpacePickerOverflow";
import { SpacePickerPresentation } from "./SpacePickerPresentation";
import { SpacePickerReordering, type SpacePickerReorderingHost } from "./SpacePickerReordering.svelte";
import { type PickerEdges, type PickerFrame, SpacePickerTrack } from "./SpacePickerTrack";

// #region Types

/** The ordered Spaces, the window's paint, and the controls beside the track. */
export interface SpaceSwitcherProps {
    readonly spaces: readonly SpaceState[];
    readonly selectedId: string;
    readonly appearance: WindowAppearance;
    readonly paints: SpacePaints;
    readonly onSelect: (spaceId: string) => void;
    readonly onReorder?: (spaceIds: readonly string[]) => void;
    readonly onOhmMenu?: (spaceId: string, event: MouseEvent) => void;
    readonly leading?: Snippet;
    readonly trailing?: Snippet;
}

interface HighlightFrames {
    readonly outline: { readonly frame: PickerFrame; readonly opacity: number; readonly background: string } | null;
    readonly selection: { readonly frame: PickerFrame; readonly cornerRadius: number; readonly background: string };
}

interface LaneMotion {
    readonly timeline: number | undefined;
    readonly destinationId: string;
    readonly fromPosition: number;
    readonly toPosition: number;
    readonly fromOffset: number;
    readonly toOffset: number;
}

// #endregion

/** The Mac's compact Space switcher, following the Space pager in the sidebar. */
export class SpaceSwitcherModel implements SpacePickerReorderingHost {
    // #region Static Variables

    private static readonly utilityButtonSize = 32;
    private static readonly stripHorizontalInset = 12;
    private static readonly stripSpacing = 2;
    private static readonly groupSelectionInset = 3;
    private static readonly tones = {
        onDark: { well: 0.22, group: 0.09, selector: 0.22 },
        onLight: { well: 0.07, group: 0.4, selector: 0.85 },
    } as const;

    /** The width set aside for each overflow button, in CSS pixels. */
    public static readonly overflowButtonWidth = 28;

    // #endregion

    // #region Variables

    private readonly input: { readonly current: SpaceSwitcherProps };

    /** The Space pager shared with the sidebar strip. */
    public readonly pager: SpacePager;
    private width = $state(0);
    private edges = $state.raw<PickerEdges>({ previous: null, next: null });
    private scrolling: number | null = null;
    private laneMotion: LaneMotion | null = null;
    private readonly frame = $derived.by(() => this.pager.readFrames());
    private readonly base = $derived.by(() => (this.showsDots ? 16 : 40));
    private readonly contentWidth = $derived.by(() => this.style.contentWidth(this.props.spaces.length));
    private readonly groupOrder = $derived.by(() =>
        this.props.spaces.map((space) => `${space.id}:${space.profileId}`).join("|"),
    );
    private readonly groups = $derived.by(
        () => (void this.groupOrder, new SpacePickerPresentation(untrack(() => this.props.spaces))),
    );
    private readonly position = $derived.by(() => this.pickerPosition(this.frame, this.groups.ids, this.restingId));
    private readonly restingId = $derived.by(() => {
        const { frame, props } = this;
        return frame.phase.isAtRest && frame.originId && props.spaces.some((space) => space.id === frame.originId)
            ? frame.originId
            : props.selectedId;
    });

    private get props(): SpaceSwitcherProps {
        return this.input.current;
    }

    /** The strip whose width limits the picker. */
    public strip = $state<HTMLDivElement>();

    /** The picker lane, moved when the selected Space or viewport changes. */
    public lane = $state<HTMLDivElement>();

    /** Whether the device draws dots in the track. */
    public readonly showsDots = $derived.by(() => this.props.appearance.current.shownSpaceIcons.showsDots);

    /** OhmMotion.styleChange is omitted entirely when the system reduces motion. */
    public readonly iconChange = $derived.by(() =>
        Timed.reducesMotion() ? { ...tokens.styleChange, duration: 0 } : tokens.styleChange,
    );

    /** The track width reserved between the utilities. */
    public readonly viewport = $derived.by(() =>
        this.pickerViewportWidth(
            this.width,
            this.props.leading ? SpaceSwitcherModel.utilityButtonSize : 0,
            this.props.trailing ? SpaceSwitcherModel.utilityButtonSize : 0,
        ),
    );

    /** The scale that fits the track, or the width the person has chosen. */
    public readonly scale = $derived.by(() =>
        this.fittedScale(this.base, this.props.spaces.length, this.viewport, this.props.appearance),
    );

    /** The metrics of a segment and its surrounding track. */
    public readonly style = $derived.by(() => new SpacePickerMetrics(this.base, this.scale));

    /** Whether to reserve room beside the lane for scrolling controls. */
    public readonly overflows = $derived.by(() => this.contentWidth > this.viewport);

    /** The width of the scroll lane, after reserving its controls. */
    public readonly laneWidth = $derived.by(() =>
        Math.max(0, this.viewport - (this.overflows ? 2 * SpaceSwitcherModel.overflowButtonWidth : 0)),
    );

    /** The frame of the segment track inside the lane. */
    public readonly geometry = $derived.by(
        () => new SpacePickerTrack(this.pager, this.style, this.props.spaces.length, this.laneWidth, this.contentWidth),
    );

    /** The current selection highlight and group outline. */
    public readonly highlight = $derived.by(() =>
        this.showsDots
            ? null
            : this.highlightFrames(this.props.spaces, this.geometry, this.position, this.props.paints, this.groups),
    );

    /** The translucent fill behind the ohm track. */
    public readonly trackFill = $derived.by(() =>
        this.showsDots
            ? undefined
            : `rgb(0 0 0 / ${this.toneAt(this.props.spaces, this.position, this.props.paints).well})`,
    );

    /** The diameter of each space dot in pixels. */
    public readonly diameter = $derived.by(() => 7 * Math.max(this.scale, 0.6));

    /** The width of ohm artwork within a segment. */
    public readonly artworkSize = $derived.by(() => 2 * Math.round((24 * this.scale) / 2));

    /** The Spaces displayed in the switcher, in workspace order. */
    public get spaces(): readonly SpaceState[] {
        return this.props.spaces;
    }

    /** The width of one Space segment in pixels. */
    public get segmentWidth(): number {
        return this.geometry.metrics.segmentWidth;
    }

    /** Whether dragging ohms in this switcher commits Space reordering. */
    public get canReorder(): boolean {
        return Boolean(this.props.onReorder);
    }

    /** The width of the lock drawn over a protected Space's ohm. */
    public readonly lockSize = $derived.by(() => Math.round(6 * this.scale));

    /** Drag reordering controller for the Space ohms in this switcher. */
    public readonly reordering: SpacePickerReordering;

    /** Whether the currently selected Space's ohm is the one lifted during a drag. */
    public get selectionLifted(): boolean {
        return this.reordering.isLifted(this.restingId);
    }

    // #endregion

    // #region Constructors

    /** Follows the pager and measures the lane that houses the switcher. */
    public constructor(input: { readonly current: SpaceSwitcherProps }, pager: SpacePager) {
        this.input = input;
        this.pager = pager;
        this.reordering = new SpacePickerReordering(this);

        $effect(() => {
            const target = this.strip;
            if (!target) return;
            this.width = target.getBoundingClientRect().width;
            const observer = new ResizeObserver(([entry]) => (this.width = entry.contentRect.width + 0));
            observer.observe(target);
            return () => observer.disconnect();
        });

        $effect(() => {
            if (this.reordering.isDragging) return;
            void [this.frame, this.position, this.laneWidth, this.overflows, this.geometry];
            untrack(() => this.centre());
        });
    }

    // #endregion

    // #region Actions - Selection

    /** Whether the segment depicts the Space the pager shows at rest. */
    public isSelected(space: SpaceState): boolean {
        return space.id === this.restingId;
    }

    /** The Mac's value and hint for a Space's accessible segment. */
    public description(locked: boolean, selected: boolean): string {
        const label = selected
            ? locked
                ? SpacePickerLabel.selectedPrivateSpace
                : SpacePickerLabel.selectedOpenSpace
            : locked
              ? SpacePickerLabel.privateSpace
              : SpacePickerLabel.openSpace;
        return `${label.text}. ${SpacePickerLabel.selectHint.text}`;
    }

    /** Asks the sidebar to show this Space, ignoring the trailing click after a drag finishes. */
    public select(space: SpaceState): void {
        if (this.reordering.suppressesActivation) return;
        this.props.onSelect(space.id);
    }

    /** Commits a reordered Space list to the sidebar owner. */
    public reorder(spaceIds: readonly string[]): void {
        this.props.onReorder?.(spaceIds);
    }

    /** Opens a Space ohm's context menu when the switcher supports reordering. */
    public contextMenu(space: SpaceState, event: MouseEvent): void {
        if (!this.props.onOhmMenu || this.props.spaces.length < 2) return;
        this.props.onOhmMenu(space.id, event);
    }

    /** The group outline's opacity, hidden while a Space ohm is dragged. */
    public outlineOpacity(resting: number): number {
        return this.reordering.isDragging ? 0 : resting;
    }

    /** The ring thickness that distinguishes a protected Space's dot. */
    public dotOutline(locked: boolean): string {
        return `inset 0 0 0 ${locked ? 1.5 : this.diameter / 2}px rgb(var(--primary-rgb))`;
    }

    /** BrowserSpaceDot.Field: the shown Space's dot brightest, its group's lighter, the rest dark, blended along the pager. */
    public dotOpacity(space: SpaceState): number {
        const frame = this.frame;
        const selectedId = this.restingId;
        const groups = this.groups;
        let from = selectedId;
        let to = selectedId;
        let fraction = 0;
        const sample = frame.phase.isAtRest ? null : this.pager.interpolate(frame.position, frame.order.length);
        if (sample) {
            from = frame.order[sample.lower];
            to = frame.order[sample.upper];
            fraction = sample.fraction;
        }
        const shares = (other: string): boolean => groups.sharesProfile(space, other);
        const shown = (space.id === from ? 1 - fraction : 0) + (space.id === to ? fraction : 0);
        const grouped = (shares(from) ? 1 - fraction : 0) + (shares(to) ? fraction : 0);
        return 0.18 + (0.45 - 0.18) * grouped + (1 - 0.45) * shown;
    }

    // #endregion

    // #region Actions - Track layout

    /** BrowserSpaceIconSizing.automatic: the largest step from 1 down to 0.3 at which every Space fits. */
    private fittedScale(baseWidth: number, count: number, width: number, appearance: WindowAppearance): number {
        if (!appearance.current.spaceIconSizing.fitsStrip && !appearance.current.shownSpaceIcons.showsDots)
            return appearance.current.spaceIconScale;
        let narrowest = { scale: 1, width: Infinity };
        for (let percent = 100; percent >= 30; percent -= 5) {
            const candidate = new SpacePickerMetrics(baseWidth, percent / 100).contentWidth(count);
            if (candidate <= width) return percent / 100;
            if (candidate < narrowest.width) narrowest = { scale: percent / 100, width: candidate };
        }
        return narrowest.scale;
    }

    /** The width the picker has between the utilities, reserving the larger side on both so it stays centred. */
    private pickerViewportWidth(available: number, leading: number, trailing: number): number {
        const reservation = (width: number): number => (width > 0 ? width + SpaceSwitcherModel.stripSpacing : 0);
        const content = Math.max(0, available - 2 * SpaceSwitcherModel.stripHorizontalInset);
        return Math.max(0, content - 2 * Math.max(reservation(leading), reservation(trailing)));
    }

    /**
     * Where the pager stands among the picker's own order, as Snapshot.place:
     * a jump moves the pager along another order while the icons keep their places.
     */
    private pickerPosition(frame: PagerFrame, ids: readonly string[], selectedId: string): number {
        const resting = Math.max(0, ids.indexOf(selectedId));
        if (frame.phase.isAtRest || frame.order.length !== ids.length) return resting;
        if (frame.order.every((id, index) => id === ids[index])) return frame.position;
        const sample = this.pager.interpolate(frame.position, frame.order.length);
        if (!sample) return resting;
        const lower = ids.indexOf(frame.order[sample.lower]);
        const upper = ids.indexOf(frame.order[sample.upper]);
        if (lower < 0 || upper < 0) return resting;
        return lower + (upper - lower) * sample.fraction;
    }

    // #endregion

    // #region Actions - Highlights

    /** Keeps the selector on the same compositor clock as the pager's page and backdrop layers. */
    public selectionMotion(): Attachment<HTMLSpanElement> {
        return (element) => {
            $effect(() => {
                const { geometry, groups, restingId } = this;
                const { spaces, paints } = this.props;
                const drag = this.reordering.selectionTransform(restingId);
                const style = (frame: PagerFrame): LeafStyle => {
                    const position = this.pickerPosition(frame, groups.ids, frame.originId ?? restingId);
                    const x = this.highlightFrames(spaces, geometry, position, paints, groups)?.selection.frame.x ?? 0;
                    return { transform: `translateX(${x}px)${drag ? ` ${drag}` : ""}` };
                };
                return untrack(() =>
                    this.pager.subscribeFrames((frame) => {
                        const settle = frame.phase.timeline(this.pager);
                        if (settle && !drag) {
                            this.pager.leaves.animate(element, settle, style);
                            return;
                        }
                        this.pager.leaves.stop(element);
                        this.pager.leaves.apply(element, style(frame));
                    }),
                );
            });
            return () => this.pager.leaves.stop(element);
        };
    }

    /**
     * The selector and a group's highlight, as PlatformSpacePickerPresentation
     * draws them: white, at the strength the picker's tone over each Space's
     * sidebar gives, blended along the pager, with no outline; inside a group,
     * the selector stands three points into the group's highlight, its corners
     * concentric with it.
     */
    private highlightFrames(
        spaces: readonly SpaceState[],
        geometry: SpacePickerTrack,
        position: number,
        paints: SpacePaints,
        groups: SpacePickerPresentation,
    ): HighlightFrames | null {
        const sample = this.pager.interpolate(position, geometry.count);
        if (!sample) return null;
        const tone = this.toneAt(spaces, position, paints);

        let outline: { frame: PickerFrame; opacity: number; background: string } | null = null;
        if (groups.outlinesGroups) {
            const wrap = (index: number): PickerFrame => {
                const group = groups.at(index);
                const first = geometry.segmentAt(group.first);
                const last = geometry.segmentAt(group.last);
                return { ...first, width: last.x + last.width - first.x };
            };
            const grouped = (index: number): number => (groups.isGrouped(index) ? 1 : 0);
            outline = {
                frame: geometry.blend(wrap(sample.lower), wrap(sample.upper), sample.fraction),
                opacity: grouped(sample.lower) + (grouped(sample.upper) - grouped(sample.lower)) * sample.fraction,
                background: `rgb(255 255 255 / ${tone.group})`,
            };
        }
        const inset = SpaceSwitcherModel.groupSelectionInset * (outline?.opacity ?? 0);
        const segment = geometry.blend(
            geometry.segmentAt(sample.lower),
            geometry.segmentAt(sample.upper),
            sample.fraction,
        );
        return {
            outline,
            selection: {
                frame: {
                    x: segment.x + inset,
                    y: segment.y + inset,
                    width: segment.width - 2 * inset,
                    height: segment.height - 2 * inset,
                },
                cornerRadius: Math.max(0, geometry.metrics.cornerRadius - inset),
                background: `rgb(255 255 255 / ${tone.selector})`,
            },
        };
    }

    /** The tone over each Space's sidebar, blended between the two the pager stands between. */
    private toneAt(
        spaces: readonly SpaceState[],
        position: number,
        paints: SpacePaints,
    ): { well: number; group: number; selector: number } {
        const toneOf = (index: number): { well: number; group: number; selector: number } =>
            spaces[index] && paints.toneOf(spaces[index]).readsLight
                ? SpaceSwitcherModel.tones.onDark
                : SpaceSwitcherModel.tones.onLight;
        const sample = this.pager.interpolate(position, spaces.length);
        const lower = toneOf(sample?.lower ?? 0);
        const upper = toneOf(sample?.upper ?? 0);
        const fraction = sample?.fraction ?? 0;
        return {
            well: lower.well + (upper.well - lower.well) * fraction,
            group: lower.group + (upper.group - lower.group) * fraction,
            selector: lower.selector + (upper.selector - lower.selector) * fraction,
        };
    }

    // #endregion

    // #region Actions - Scrolling

    /** Reads the hidden Spaces after the lane scrolled. */
    public scrolled(lane: HTMLElement): void {
        this.edges = this.geometry.overflowEdges(lane);
    }

    /** Whether this button can scroll to a hidden Space. */
    public canReveal(direction: SpacePickerOverflow): boolean {
        return direction.target(this.edges) !== null;
    }

    /** Scrolls this button's hidden segment into the lane. */
    public reveal(direction: SpacePickerOverflow): void {
        const element = this.lane;
        const target = direction.target(this.edges);
        if (!element || target === null || this.reordering.isDragging) return;
        const shape = this.geometry;
        const { trackPadding, segmentWidth } = shape.metrics;
        const start = shape.offset + trackPadding + target * segmentWidth;
        const goal = direction.goal(start, segmentWidth, this.laneWidth);
        const limit = element.scrollWidth - element.clientWidth;
        // The lane scrolls there on the token's spring, a step each frame, and
        // says which Spaces lie beyond its edges once it arrives.
        const from = element.scrollLeft;
        const to = Math.min(limit, Math.max(0, goal));
        this.cancelReveal();
        if (Timed.reducesMotion()) {
            element.scrollLeft = to;
            this.edges = shape.overflowEdges(element);
            return;
        }
        const { duration, easing } = Timed.of(tokens.scrollAlignment);
        let began: number | null = null;
        const step = (now: number): void => {
            began ??= now;
            const progress = duration > 0 ? Math.min(1, (now - began) / duration) : 1;
            element.scrollLeft = from + (to - from) * easing(progress);
            if (progress < 1) {
                this.scrolling = requestAnimationFrame(step);
                return;
            }
            this.scrolling = null;
            this.edges = shape.overflowEdges(element);
        };
        this.scrolling = requestAnimationFrame(step);
    }

    /** Stops a reveal before a drag reads the lane's geometry. */
    public cancelReveal(): void {
        if (this.scrolling === null) return;
        cancelAnimationFrame(this.scrolling);
        this.scrolling = null;
    }

    private centre(): void {
        const element = this.lane;
        if (!element || this.reordering.isDragging) return;
        const { frame, position, laneWidth, geometry } = this;
        const { segmentWidth, trackPadding } = geometry.metrics;
        const timeline = frame.phase.timeline(this.pager)?.id;
        const key = `${position} ${frame.destinationId} ${timeline} ${laneWidth} ${geometry.count} ${segmentWidth} ${geometry.offset} ${trackPadding}`;
        if (element.dataset.centred === key) return;
        element.dataset.centred = key;
        this.cancelReveal();
        // Leave a fitting lane where it is, without forcing layout on a moving frame.
        if (!this.overflows) {
            this.laneMotion = null;
            if (this.edges.previous !== null || this.edges.next !== null) this.edges = { previous: null, next: null };
            return;
        }
        element.scrollLeft = this.laneOffset(element, geometry, position, laneWidth);
        this.edges = geometry.overflowEdges(element);
    }

    private laneOffset(element: HTMLElement, geometry: SpacePickerTrack, position: number, width: number): number {
        const centered = (at: number): number => {
            const segment = geometry.frameAt(at);
            if (!segment) return element.scrollLeft;
            const limit = element.scrollWidth - element.clientWidth;
            return Math.min(limit, Math.max(0, segment.x + segment.width / 2 - width / 2));
        };
        const frame = this.frame;
        const destinationId = frame.destinationId;
        if (frame.phase.isAtRest || !destinationId) {
            this.laneMotion = null;
            return centered(position);
        }
        const settle = frame.phase.timeline(this.pager);
        const destination = this.groups.ids.indexOf(destinationId);
        if (destination < 0) return element.scrollLeft;
        const first = settle?.samples[0]?.frame.position;
        const last = settle?.samples.at(-1)?.frame.position;
        const place = settle ? frame.position : position;
        let motion = this.laneMotion;
        // Pick up at the real scroll offset, including after wheel scrolling
        // the lane manually. The pager's selection supplies all further progress.
        if (motion?.timeline !== settle?.id || motion?.destinationId !== destinationId) {
            motion = {
                timeline: settle?.id,
                destinationId,
                fromPosition: first ?? position,
                toPosition: last ?? destination,
                fromOffset: element.scrollLeft,
                toOffset: centered(destination),
            };
            this.laneMotion = motion;
        }
        const distance = motion.toPosition - motion.fromPosition;
        const progress = distance === 0 ? 0 : Math.min(1, Math.max(0, (place - motion.fromPosition) / distance));
        return motion.fromOffset + (motion.toOffset - motion.fromOffset) * progress;
    }

    // #endregion
}
