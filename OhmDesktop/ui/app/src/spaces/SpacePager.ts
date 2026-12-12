import { createSubscriber } from "svelte/reactivity";

import { AdjacentDirection } from "@ohm/contracts";

import { CurveSettlement } from "./CurveSettlement";
import { PagerLeafMotion } from "./PagerLeafMotion";
import { PagerPhase } from "./PagerPhase";
import { PagerTimeline } from "./PagerTimeline";

// #region Types

/** What the pager shows, read by the leaves that follow it. */
export interface PagerFrame {
    /** The order the position runs along: the Spaces, or a jump's order. */
    readonly order: readonly string[];
    /** The fractional index in `order`, continuing past an end for a wrapping step. */
    readonly position: number;
    readonly phase: PagerPhase;
    /** The Space a slide began from, or the one shown at rest. */
    readonly originId: string | null;
    /** The Space a slide heads for, or the one shown at rest. */
    readonly destinationId: string | null;
    /** The Spaces whose pages are on screen: the one at rest, or both a slide moves between. */
    readonly pages: readonly string[];
    /**
     * The Spaces beside the one shown, which the leaves keep drawn, unseen, on
     * layers of their own: a swipe or a slide then moves what the compositor
     * already holds. Drawn as the slide began, a Space's banner, page and card
     * cost an integrated GPU several frames, which held the slide's start.
     */
    readonly prepared: readonly string[];
    /** The last change of Space the pager showed at once, without a slide, as under Reduce Motion. */
    readonly dissolve: { readonly from: string; readonly generation: number } | null;
}

/** A settle's course, from its start, for leaves that run it on the compositor. */
export interface SettleTimeline {
    /** Names this settle; another one gets another. */
    readonly id: number;
    /**
     * When its clock started, on the document's animation timeline:
     * the first frame every page it brings on screen could draw. Null while
     * the pager holds it at its start.
     */
    readonly began: number | null;
    /** How long it lasts, in seconds. */
    readonly duration: number;
    /** The shared position samples installed on the document timeline by each compositor leaf. */
    readonly samples: readonly SettleSample[];
    /** The pager's frame `elapsed` seconds in. */
    frameAt(elapsed: number): PagerFrame;
    /** The compositor's current slope in pages per second. */
    velocityAt(elapsed: number): number;
}

export interface SettleSample {
    readonly offset: number;
    readonly frame: PagerFrame;
}

export interface Settling {
    readonly settlement: CurveSettlement;
    readonly destinationId: string;
    /** When the settle was asked for, which bounds how long a page can hold it. */
    readonly requested: number;
    /**
     * Whether pages it brings on screen can hold its start: only a slide from
     * rest, as one a swipe throws carries on from the fingers at once.
     */
    readonly holdable: boolean;
    /** When its clock started, on its first frame free of holds; null until then. */
    began: number | null;
}

/** A pick that the pager commits at the same handoff as a normal Space selection. */
export interface SpaceSelection {
    /** Commits the pick once the pager hands off. */
    commit(): void;
    /** Drops a pick when its slide is replaced. */
    cancel(): void;
}

/** The owning window's commands at the pager's two selection handoffs. */
export interface SpacePagerNavigation {
    /** Commits the destination of a swipe or click that has arrived. */
    arrived(spaceId: string): void;
    /** Advances one Space when a wheel notch asks for a step. */
    step(direction: AdjacentDirection): void;
}

interface Motion {
    readonly originId: string;
    targetId: string | null;
    /** Pages from the origin's place, positive toward the next Space. */
    offset: number;
    initialOffset: number;
    translation: number;
    /** The direction chosen on the first movement. */
    direction: AdjacentDirection | null;
    settling: Settling | null;
    commitsSelection: boolean;
    selection?: SpaceSelection;
    /** Pages an interrupted slide still shows part of, kept on the strip until this one ends. */
    carried?: readonly string[];
}

// #endregion

/** Moves the window's Space strip on the shared clock, as the Mac's SpacePagerViewport. */
export class SpacePager {
    // #region Static Variables

    /** How long a page can hold a settle at its start, in milliseconds. */
    private static readonly longestHold = 300;

    /**
     * How long the strip rests before its neighbours are drawn: past the end
     * of a slide, and past the frames the Space it landed on takes to draw.
     */
    private static readonly prepareDelay = 250;

    /** SpacePagerViewport bounds the travel admitted on each display frame. */
    private static readonly trackingPagesPerSecond = 4;

    /** The pager shared by this window's Space surfaces. */
    public static readonly shared = new SpacePager(new PagerLeafMotion());

    // #endregion

    // #region Variables

    private readonly trackState: () => void;
    private readonly trackFrames: () => void;

    /** The compositor animations of the pager's leaves. */
    public readonly leaves: PagerLeafMotion;

    private ids: readonly string[] = [];
    private order: readonly string[] = [];
    private jump: { origin: string; target: string } | null = null;
    private selectedId: string | null = null;
    private presentedId: string | null = null;
    private expectedId: string | null = null;
    private pendingSelections: string[] = [];
    private step: { origin: string; destination: string; direction: AdjacentDirection } | null = null;
    private motion: Motion | null = null;
    /** How many settles have begun, which names each one's timeline. */
    private settles = 0;
    private timeline: SettleTimeline | null = null;
    private locked = false;
    /** Pages drawing in place before a slide moves them, which hold its start. */
    private readonly holds = new Set<symbol>();
    private width = 0;
    private currentFrame: PagerFrame = {
        order: [],
        position: 0,
        phase: PagerPhase.idle,
        originId: null,
        destinationId: null,
        pages: [],
        prepared: [],
        dissolve: null,
    };
    /** The shown Space's neighbours, named once the strip has rested a moment; a slide keeps them. */
    private prepared: readonly string[] = [];
    private prepareTimer: ReturnType<typeof setTimeout> | undefined;
    private dissolve: PagerFrame["dissolve"] = null;
    private readonly listeners = new Set<() => void>();
    private readonly frameListeners = new Set<(frame: PagerFrame) => void>();
    private animation = 0;
    private navigation: SpacePagerNavigation | null = null;
    /** What waits for the core to show the Space a slide was led to, such as a command run before it landed. */
    private confirmations: (() => void)[] = [];

    /** The frame last delivered to the leaves. */
    public get frame(): PagerFrame {
        return this.currentFrame;
    }
    /** Whether the window is tracking a swipe or running a settle. */
    public get isMoving(): boolean {
        return this.motion !== null;
    }

    /**
     * The compositor samples this timeline while a settle is active.
     * Null during a swipe or at rest.
     */
    public get settle(): SettleTimeline | null {
        const settling = this.motion?.settling;
        if (!settling) return null;
        if (this.timeline?.id !== this.settles) {
            this.timeline = new PagerTimeline(this.settles, this.currentFrame, settling);
        }
        return this.timeline;
    }

    /** Whether to show the Space immediately, using the system's motion preference. */
    public get reducesMotion(): boolean {
        return matchMedia("(prefers-reduced-motion: reduce)").matches;
    }

    // #endregion

    // #region Constructors

    /** Creates the pager and its two subscriptions in the window's document. */
    public constructor(leaves: PagerLeafMotion) {
        this.leaves = leaves;
        this.trackState = createSubscriber((update) => this.subscribe(update));
        this.trackFrames = createSubscriber((update) => this.subscribeFrames(() => update()));
    }

    // #endregion

    // #region Actions - Selection

    /** The Spaces in their order and the one the core shows; called as the window draws. */
    public update(ids: readonly string[], selectedId: string, navigation: SpacePagerNavigation): void {
        this.navigation = navigation;
        const idsChanged = ids.length !== this.ids.length || ids.some((id, index) => id !== this.ids[index]);
        const selectionChanged = selectedId !== this.selectedId;
        if (!idsChanged && !selectionChanged) return;
        this.ids = ids;
        this.arrange();
        this.selectedId = selectedId;
        this.takeSelection(selectedId, idsChanged, selectionChanged);
        this.publish();
    }

    private takeSelection(selectedId: string, idsChanged: boolean, selectionChanged: boolean): void {
        if (idsChanged) {
            this.cancel();
            this.presentedId = selectedId;
            this.expectedId = null;
            this.pendingSelections = [];
            this.confirm();
            return;
        }
        if (this.expectedId === selectedId) {
            // The core showed the Space a swipe settled on.
            this.expectedId = null;
            this.pendingSelections = [];
            if (!this.motion) this.presentedId = selectedId;
            this.confirm();
            return;
        }
        const earlier = this.pendingSelections.indexOf(selectedId);
        if (earlier >= 0) {
            this.pendingSelections.splice(0, earlier + 1);
            return;
        }
        if (!selectionChanged) return;
        this.confirm();
        this.expectedId = null;
        this.pendingSelections = [];
        if (this.motion && !this.reducesMotion && !this.locked) {
            if (this.motion.settling?.destinationId !== selectedId) this.retarget(selectedId);
            return;
        }
        this.cancel();
        const origin = this.presentedId;
        const step =
            origin && !this.reducesMotion && !this.locked
                ? (this.stepBetween(origin, selectedId) ?? this.beginJump(origin, selectedId))
                : null;
        if (origin && step) {
            this.animate(origin, selectedId, step, false);
            return;
        }
        if (origin && origin !== selectedId && !this.reducesMotion)
            this.dissolve = { from: origin, generation: (this.dissolve?.generation ?? 0) + 1 };
        this.presentedId = selectedId;
    }

    /** Holds the strip still while a drag owns the pointer: paging under it would move the rows it aims at. */
    public setLocked(locked: boolean): void {
        if (locked === this.locked) return;
        this.locked = locked;
        if (locked && this.motion) {
            this.cancel();
            this.presentedId = this.selectedId;
            this.expectedId = null;
            this.pendingSelections = [];
            this.publish();
        }
    }

    /**
     * Notes a Next or Previous Space command, whose step slides around the
     * ends, and returns the Space it leads to: from the one the window is
     * about to show, should a change already be on its way to the core.
     */
    public noteStep(direction: AdjacentDirection): string | null {
        const origin = this.expectedId ?? this.selectedId;
        if (!origin) return null;
        const destination = this.commandNeighbor(origin, direction);
        if (!destination) return null;
        this.step = { origin, destination, direction };
        return destination;
    }

    /**
     * Starts the slide to `target` at once, for a change of Space the window is
     * about to ask the core for, as the Mac's pager moves with its selection.
     * The core's answer, and the window drawing the Space it shows, then come
     * beneath the slide. A page already drawn can start on the next render
     * frame, and a new page can hold the shared clock while it draws. Says
     * whether the strip moves.
     *
     * A slide that `commitsAtEnd` asks the core only as it lands, as a swipe
     * does, so the window draws the new Space at rest; `commitNow` asks at once
     * for a command that can't wait for it.
     */
    public lead(target: string, commitsAtEnd = false, selection?: SpaceSelection): boolean {
        if (this.locked || this.reducesMotion || !this.ids.includes(target) || target === this.expectedId) return false;
        const heading = this.motion?.settling?.destinationId;
        // Already on its way there, as a second click on the same ohm finds it.
        if (heading === target) {
            if (selection && this.motion) {
                this.motion.selection?.cancel();
                this.motion.selection = selection;
                this.motion.commitsSelection = true;
            }
            return true;
        }
        if (this.motion) {
            this.retarget(target);
        } else {
            const origin = this.presentedId;
            if (!origin || origin === target) return false;
            const step = this.stepBetween(origin, target) ?? this.beginJump(origin, target);
            // Where it can't slide, the window shows the Space once it has it.
            if (!step) {
                this.publish();
                return false;
            }
            this.animate(origin, target, step, false);
        }
        if (!this.motion) return false;
        if (commitsAtEnd) {
            this.motion.commitsSelection = true;
            this.motion.selection = selection;
        } else {
            this.expect(target);
        }
        this.publish();
        return true;
    }

    /**
     * Asks the core now for the Space a slide is still to ask for as it lands,
     * for a command that acts on the Space the window shows, and resolves once
     * the window shows it (or a moment later, should the answer not come).
     * Null where there's nothing to wait for.
     */
    public commitNow(): Promise<void> | null {
        const motion = this.motion;
        const destination = motion?.settling?.destinationId;
        if (!motion || !destination || !motion.commitsSelection) return null;
        motion.commitsSelection = false;
        if (destination === (this.expectedId ?? this.selectedId)) {
            motion.selection?.cancel();
            return null;
        }
        this.expect(destination);
        const confirmed = new Promise<void>((resolve) => {
            this.confirmations.push(resolve);
            setTimeout(resolve, 500);
        });
        this.sendSelection(destination, motion.selection);
        return confirmed;
    }

    private confirm(): void {
        const waiting = this.confirmations;
        this.confirmations = [];
        for (const resolve of waiting) resolve();
    }

    private expect(destination: string): void {
        this.expectedId = destination;
        this.pendingSelections.push(destination);
    }

    /** Puts the strip back where the window is, for a change of Space it led that the core didn't make. */
    public abandon(target: string): void {
        if (this.expectedId !== target) return;
        this.expectedId = null;
        this.pendingSelections = [];
        this.confirm();
        this.cancel();
        this.presentedId = this.selectedId;
        this.publish();
    }

    /**
     * Holds a settle at its start until the returned release, for a page it
     * brings on screen that draws in place first, so its first frames don't
     * come late; a settle waits no longer than `longestHold`.
     */
    public holdStart(): () => void {
        const hold = Symbol("hold");
        this.holds.add(hold);
        return () => {
            this.holds.delete(hold);
        };
    }

    /** Measures the page the strip moves, before a slide reads it. */
    public setWidth(width: number): void {
        if (width > 0) this.width = width;
    }

    /** Tracks changes to the phase, prepared pages or visible pages. */
    private subscribe(listener: () => void): () => void {
        this.listeners.add(listener);
        return () => void this.listeners.delete(listener);
    }

    /** Follows every frame, for leaves that move without drawing again. */
    public subscribeFrames(listener: (frame: PagerFrame) => void): () => void {
        this.frameListeners.add(listener);
        listener(this.currentFrame);
        return () => void this.frameListeners.delete(listener);
    }

    // #endregion

    // #region Actions - Swiping

    /** Begins a swipe, from the page nearest what is on screen; false where none can begin. */
    public beginTracking(): boolean {
        if (this.locked || this.ids.length < 2 || this.width <= 0) return false;
        const previous = this.motion;
        let origin = previous?.originId ?? this.presentedId;
        if (!origin) return false;
        let inherited = 0;
        if (previous) {
            // Restart from the nearest visible page, keeping what of the slide is on screen.
            const position = this.pickup().position;
            const count = this.order.length;
            const reached = Math.round(position);
            const nearestIndex =
                count > 2 ? ((reached % count) + count) % count : Math.min(count - 1, Math.max(0, reached));
            origin = this.order[nearestIndex];
            // Keep a jump's temporary order until the handoff, so the visible
            // pair still occupies the same places when the fingers take over.
            inherited = position - this.placedIndex(nearestIndex, position, count);
        }
        this.stopClock();
        this.presentedId = origin;
        previous?.selection?.cancel();
        this.motion = {
            originId: origin,
            targetId: null,
            offset: inherited,
            initialOffset: inherited,
            translation: 0,
            direction: null,
            settling: null,
            commitsSelection: true,
            carried: previous ? this.currentFrame.pages : undefined,
        };
        this.publish();
        return true;
    }

    /** Moves a swipe by `pixels` toward the next Space (negative toward the previous). */
    public track(pixels: number): void {
        const motion = this.motion;
        if (!motion || motion.settling || this.locked || this.width <= 0) return;
        const delta = pixels / this.width;
        if (!motion.direction && delta !== 0) {
            motion.direction = delta > 0 ? AdjacentDirection.next : AdjacentDirection.previous;
            motion.targetId = this.neighbor(motion.originId, motion.direction, this.order);
        }
        const step = motion.direction?.step ?? 0;
        const reach = (direction: AdjacentDirection): number =>
            this.neighbor(motion.originId, direction, this.order) ? 1 : 0;
        const available =
            step > 0
                ? reach(AdjacentDirection.next) - motion.initialOffset
                : motion.initialOffset + reach(AdjacentDirection.previous);
        const pending = motion.initialOffset + motion.translation - motion.offset;
        // Reverse from what is on screen rather than unwinding travel not yet shown.
        if (delta * pending < 0) motion.translation = motion.offset - motion.initialOffset;
        const travel = Math.min(Math.max(0, available), Math.max(0, (motion.translation + delta) * step));
        motion.translation = travel * step;
        this.startClock();
        if (motion.targetId && !this.currentFrame.pages.includes(motion.targetId)) this.publish();
    }

    /**
     * Ends a swipe moving `pixelsPerSecond` toward the next Space, as the Mac's
     * endInteractiveMotion: it settles on the neighbour when it is past halfway
     * or thrown there (what it had moved plus 0.15 s more at its speed), else
     * back where it began, carrying on from the fingers' speed either way.
     */
    public release(pixelsPerSecond: number, cancelled = false): void {
        const motion = this.motion;
        if (!motion || motion.settling) return;
        const step = motion.direction?.step ?? 0;
        const travel = Math.max(0, motion.translation * step);
        const velocity = cancelled || travel === 0 ? 0 : pixelsPerSecond / this.width;
        const progress = Math.max(travel, motion.offset * step);
        const projected = progress + velocity * step * 0.15;
        const target = motion.targetId;
        const completes = !cancelled && travel > 0 && projected >= 0.5 && target !== null;
        this.startSettlement(completes ? target : motion.originId, completes ? Math.max(0, velocity * step) : 0);
    }

    // #endregion

    // #region Actions - Strip geometry

    /** Where the page at `index` stands near `position`: its own index, or one strip length away where a step joins the ends. */
    public placedIndex(index: number, position: number, count: number): number {
        if (count <= 2 || !Number.isFinite(position)) return index;
        return index + count * Math.round((position - index) / count);
    }

    /**
     * SpacePagerPresentation.jumpOrder: `ids` with `target` moved beside
     * `origin`, on the side it lies, when they are further apart than next door.
     */
    private jumpOrder(ids: readonly string[], origin: string, target: string): string[] | null {
        const originIndex = ids.indexOf(origin);
        const targetIndex = ids.indexOf(target);
        if (originIndex < 0 || targetIndex < 0 || Math.abs(targetIndex - originIndex) <= 1) return null;
        const order = [...ids];
        const [moved] = order.splice(targetIndex, 1);
        const shifted = targetIndex < originIndex ? originIndex - 1 : originIndex;
        order.splice(targetIndex < originIndex ? shifted : shifted + 1, 0, moved);
        return order;
    }

    /**
     * SpacePagerInterpolation: the two Spaces either side of `position` among
     * `count`, and how far along it is; past the last it runs on to the first.
     */
    public interpolate(position: number, count: number): { lower: number; upper: number; fraction: number } | null {
        if (count <= 0 || !Number.isFinite(position)) return null;
        const placed = count > 2 ? ((position % count) + count) % count : Math.min(count - 1, Math.max(0, position));
        const lower = Math.floor(placed);
        const upper = count > 2 ? (lower + 1) % count : Math.min(count - 1, lower + 1);
        return { lower, upper, fraction: placed - lower };
    }

    // #endregion

    // #region Actions - Settlement

    private neighbor(origin: string, direction: AdjacentDirection, order = this.ids): string | null {
        const index = order.indexOf(origin);
        return index < 0 ? null : (order[index + direction.step] ?? null);
    }

    /** The destination of a Next or Previous command, which wraps at the ends. */
    private commandNeighbor(origin: string, direction: AdjacentDirection): string | null {
        const index = this.ids.indexOf(origin);
        const count = this.ids.length;
        return index < 0 || count < 2 ? null : this.ids[(index + direction.step + count) % count];
    }

    /** One page forward or back between neighbours, or around the ends for a Next or Previous step. */
    private stepBetween(origin: string, target: string): AdjacentDirection | null {
        const originIndex = this.ids.indexOf(origin);
        const targetIndex = this.ids.indexOf(target);
        if (originIndex < 0 || targetIndex < 0) return null;
        const step = this.step;
        this.step = null;
        if (Math.abs(targetIndex - originIndex) === 1)
            return targetIndex > originIndex ? AdjacentDirection.next : AdjacentDirection.previous;
        if (this.ids.length > 2 && step && step.origin === origin && step.destination === target) return step.direction;
        return null;
    }

    private beginJump(origin: string, target: string): AdjacentDirection | null {
        if (!this.jumpOrder(this.ids, origin, target)) return null;
        this.jump = { origin, target };
        this.arrange();
        return this.ids.indexOf(target) > this.ids.indexOf(origin)
            ? AdjacentDirection.next
            : AdjacentDirection.previous;
    }

    private arrange(): void {
        this.order = (this.jump && this.jumpOrder(this.ids, this.jump.origin, this.jump.target)) || this.ids;
    }

    private animate(origin: string, destination: string, step: AdjacentDirection, commitsSelection: boolean): void {
        this.presentedId = origin;
        this.motion = {
            originId: origin,
            targetId: destination,
            offset: 0,
            initialOffset: 0,
            translation: 0,
            direction: step,
            settling: null,
            commitsSelection,
        };
        this.startSettlement(destination);
    }

    private retarget(destination: string): void {
        const previous = this.motion;
        if (!previous) return;
        const { position, velocity, time } = this.pickup();
        const heading = previous.settling?.destinationId ?? previous.originId;
        const step = this.stepBetween(heading, destination);
        const index = this.order.indexOf(heading);
        const count = this.order.length;
        const headingPlace = previous.settling?.settlement.end ?? this.placedIndex(index, position, count);
        const targetIndex = this.order.indexOf(destination);
        const adjacent = headingPlace + (step?.step ?? 0);
        const end =
            step && ((adjacent % count) + count) % count === targetIndex
                ? adjacent
                : targetIndex + headingPlace - index;
        this.stopClock();
        const offset = position - index;
        this.presentedId = heading;
        previous.selection?.cancel();
        // Admit every page crossed by the new flight and keep the visible
        // pages through the velocity pickup, which may briefly move away.
        const first = Math.floor(Math.min(position, end));
        const last = Math.ceil(Math.max(position, end));
        const carried = this.order.filter((_, pageIndex) => {
            const placed = this.placedIndex(pageIndex, position, count);
            const firstCopy = pageIndex + count * Math.ceil((first - pageIndex) / count);
            return Math.abs(placed - position) < 1 || firstCopy <= last;
        });
        this.motion = {
            originId: heading,
            targetId: destination,
            offset,
            initialOffset: offset,
            translation: 0,
            direction: step,
            settling: null,
            commitsSelection: false,
            carried,
        };
        this.startSettlement(destination, 0, { end, time, velocity });
    }

    private pickup(): { position: number; velocity: number | null; time: number } {
        const time = this.documentTime();
        const settle = this.motion?.settling;
        if (settle?.began === null || !settle) return { position: this.currentFrame.position, velocity: null, time };
        const elapsed = Math.max(0, time - settle.began) / 1000;
        const timeline = this.settle;
        return {
            position: timeline?.frameAt(elapsed).position ?? this.currentFrame.position,
            velocity: timeline?.velocityAt(elapsed) ?? null,
            time,
        };
    }

    /** Slides to the destination on SpacePagerSettlement's measured curve. */
    private startSettlement(
        destination: string,
        releaseSpeed = 0,
        pickup?: { readonly end: number; readonly time: number; readonly velocity: number | null },
    ): void {
        const motion = this.motion;
        if (!motion) return;
        const originIndex = this.order.indexOf(motion.originId);
        const start = originIndex + motion.offset;
        const end =
            pickup?.end ??
            (destination === motion.originId ? originIndex : originIndex + (motion.direction?.step ?? 0));
        if (this.reducesMotion || (Math.abs(end - start) < 0.0001 && !pickup?.velocity)) {
            this.finish(destination);
            return;
        }
        const settlement = new CurveSettlement(start, end, releaseSpeed, pickup?.velocity);
        const holdable = !pickup && Math.abs(start - Math.round(start)) < 0.0001;
        motion.settling = {
            settlement,
            destinationId: destination,
            requested: performance.now(),
            holdable,
            began: pickup?.time ?? null,
        };
        this.timeline = null;
        this.settles++;
        this.startClock();
        this.publish();
    }

    private finish(destination: string): void {
        const motion = this.motion;
        this.stopClock();
        this.motion = null;
        this.jump = null;
        this.arrange();
        this.presentedId = destination;
        const committed = this.expectedId ?? this.selectedId;
        if (motion?.commitsSelection && destination !== committed) {
            this.expect(destination);
            this.sendSelection(destination, motion.selection);
        } else {
            motion?.selection?.cancel();
        }
        this.publish();
    }

    private sendSelection(destination: string, selection: SpaceSelection | undefined): void {
        if (selection) selection.commit();
        else this.navigation?.arrived(destination);
    }

    private cancel(): void {
        this.stopClock();
        this.motion?.selection?.cancel();
        this.motion = null;
        this.jump = null;
        this.arrange();
    }

    private startClock(): void {
        if (this.animation) return;
        let lastFrame = this.documentTime();
        const tick = (now: number): void => {
            this.animation = 0;
            const motion = this.motion;
            if (!motion) return;
            const settling = motion.settling;
            if (settling) {
                if (settling.began === null) {
                    // The clock starts on the first frame no page holds, at most a
                    // moment after the settle was asked for, so a slide opens on its
                    // first step rather than past the frames the window spent drawing.
                    if (settling.holdable && this.holds.size > 0 && now - settling.requested < SpacePager.longestHold) {
                        this.animation = requestAnimationFrame(tick);
                        return;
                    }
                    this.startSettleClock(now);
                }
                const began = settling.began ?? now;
                if ((now - began) / 1000 >= settling.settlement.duration) {
                    this.finish(settling.destinationId);
                    return;
                }
            } else {
                const pending = motion.initialOffset + motion.translation - motion.offset;
                const interval = Math.min(1 / 60, Math.max(0, (now - lastFrame) / 1000));
                const budget = SpacePager.trackingPagesPerSecond * interval;
                motion.offset += Math.sign(pending) * Math.min(budget, Math.abs(pending));
            }
            lastFrame = now;
            this.publishFrame(now);
            if (motion.settling || motion.initialOffset + motion.translation !== motion.offset) {
                this.animation = requestAnimationFrame(tick);
            }
        };
        this.animation = requestAnimationFrame(tick);
    }

    private documentTime(): number {
        const time = document.timeline.currentTime;
        return typeof time === "number" ? time : performance.now();
    }

    /** Starts the settle's clock at `time`, if it hasn't started, and with it every leaf held at its start. */
    private startSettleClock(time: number): void {
        const settling = this.motion?.settling;
        if (!settling || settling.began !== null) return;
        settling.began = time;
        this.leaves.startHeldSettle(this.settles, time);
    }

    private stopClock(): void {
        if (this.animation) cancelAnimationFrame(this.animation);
        this.animation = 0;
    }

    // #endregion

    // #region Actions - Following

    /** Follows changes in the phase, prepared pages or visible pages. */
    public read(): PagerFrame {
        this.trackState();
        return this.currentFrame;
    }

    /** Follows every frame for a component that draws as the strip moves. */
    public readFrames(): PagerFrame {
        this.trackFrames();
        return this.currentFrame;
    }

    /** Runs the window's adjacent Space command in the given direction. */
    public stepTowards(direction: AdjacentDirection): void {
        const origin = this.expectedId ?? this.motion?.settling?.destinationId ?? this.presentedId;
        if (!origin || !this.neighbor(origin, direction)) return;
        this.navigation?.step(direction);
    }

    /** The frame as of now, and every listener told; the pages mounted change only at a slide's ends. */
    private publish(): void {
        const before = this.currentFrame;
        this.publishFrame();
        const after = this.currentFrame;
        if (
            before.phase !== after.phase ||
            before.pages.join() !== after.pages.join() ||
            before.order.join() !== after.order.join() ||
            before.originId !== after.originId ||
            before.destinationId !== after.destinationId ||
            before.dissolve !== after.dissolve ||
            before.prepared !== after.prepared
        ) {
            for (const listener of this.listeners) listener();
        }
        if (after.phase.isAtRest) this.schedulePrepare();
    }

    /** Once the strip has rested a moment, names the shown Space's neighbours for the leaves to draw ahead of a slide. */
    private schedulePrepare(): void {
        clearTimeout(this.prepareTimer);
        this.prepareTimer = setTimeout(() => {
            const origin = this.presentedId;
            if (this.motion || !origin) return;
            const prepared = [
                ...new Set([
                    this.commandNeighbor(origin, AdjacentDirection.previous),
                    this.commandNeighbor(origin, AdjacentDirection.next),
                ]),
            ].filter((id): id is string => !!id && id !== origin);
            if (prepared.join() === this.prepared.join()) return;
            this.prepared = prepared;
            this.publish();
        }, SpacePager.prepareDelay);
    }

    /** Tells the frame listeners where the strip stands at `time`, on the document's timeline. */
    private publishFrame(time = this.documentTime()): void {
        const motion = this.motion;
        const origin = motion?.originId ?? this.presentedId;
        const originIndex = origin ? this.order.indexOf(origin) : -1;
        let position = Math.max(0, originIndex);
        const settling = motion?.settling;
        if (settling) {
            const elapsed = settling.began === null ? 0 : Math.max(0, time - settling.began) / 1000;
            // The first publication installs the snapshot's order and visible
            // pages. Subsequent frames read the compositor's own sample grid.
            position = this.timeline?.frameAt(elapsed).position ?? settling.settlement.position(elapsed);
        }
        if (!settling && motion) position = originIndex + motion.offset;
        const destination = motion?.settling?.destinationId ?? motion?.targetId ?? origin;
        const pages = motion
            ? [
                  ...new Set(
                      [
                          ...(motion.carried ?? []),
                          motion.originId,
                          motion.targetId,
                          motion.settling?.destinationId,
                      ].filter((id): id is string => !!id && this.ids.includes(id)),
                  ),
              ]
            : origin
              ? [origin]
              : [];
        const previous = this.currentFrame;
        const phase: PagerPhase = !motion
            ? PagerPhase.idle
            : motion.settling
              ? PagerPhase.settling
              : PagerPhase.tracking;
        const sameOrder = previous.order.join() === this.order.join();
        const samePages = previous.pages.join() === pages.join();
        const prepared = this.prepared.filter((id) => this.ids.includes(id));
        const samePrepared = previous.prepared.join() === prepared.join();
        if (
            sameOrder &&
            samePages &&
            samePrepared &&
            previous.position === position &&
            previous.phase === phase &&
            previous.originId === origin &&
            previous.destinationId === destination &&
            previous.dissolve === this.dissolve
        )
            return;
        this.currentFrame = {
            order: sameOrder ? previous.order : this.order,
            position,
            phase,
            originId: origin,
            destinationId: destination,
            pages: samePages ? previous.pages : pages,
            prepared: samePrepared ? previous.prepared : prepared,
            dissolve: this.dissolve,
        };
        for (const listener of this.frameListeners) listener(this.currentFrame);
    }

    // #endregion
}
