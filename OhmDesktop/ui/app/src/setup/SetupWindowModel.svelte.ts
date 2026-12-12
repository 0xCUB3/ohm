import { untrack } from "svelte";
import type { Attachment } from "svelte/attachments";
import type { TransitionConfig } from "svelte/transition";

import {
    DesignLayout,
    type Intent,
    performSetupMove,
    type SetupEntry,
    type SetupFinishMove,
    type SetupFlowState,
    type SetupGoMove,
    SetupLabel,
    type SetupLeaveMove,
    type SetupMovePerformer,
    type SetupOfferedButton,
    SetupSpacePlace,
    type SetupWalkChip,
    ShowSetupPlace,
    StartSetup,
} from "@ohm/contracts";
import { motion as tokens, type Spring } from "@ohm/design";

import type { Timing } from "../animation/MotionTypes";
import { PoseAnimation } from "../animation/PoseAnimation";
import { SpringAnimation } from "../animation/SpringAnimation";
import { Timed } from "../animation/Timed";
import { KeyboardKey } from "../core/KeyboardKey";
import type { Session } from "../Session";
import { SurfaceFocus } from "../shell/SurfaceFocus";
import { WindowNotices } from "../WindowNotices";
import { SetupHandOver } from "./SetupHandOver";
import { SetupImportModel } from "./SetupImportModel.svelte";
import type { SetupLauncher } from "./SetupLauncher.svelte";
import { SetupRefusal } from "./SetupRefusal";

/** Setup's published walk and moves, as the Mac's BrowserSetupStepsPanel and BrowserOnboardingFlow take them. */
export class SetupWindowModel implements SetupMovePerformer {
    // #region Static Variables

    /** BrowserSetupWindowMetrics' inset around the preview. */
    public static readonly previewInset = DesignLayout.setupPreviewInset.points;
    private static readonly still = { duration: 0 };

    // #endregion

    // #region Variables

    private readonly session: Session;
    private readonly launcher: SetupLauncher;
    private readonly handOver: SetupHandOver;
    private lastEditedSpaceId = $state<string | null>(null);
    private starting = $state(true);
    private moving = false;
    private takingOver = $state(false);
    private active = true;
    private handOverFrame = 0;
    private result: string | null = null;
    public readonly importing: SetupImportModel;
    public readonly holdsWalk = $derived.by(() => this.finishing || this.importing.working || this.importing.searching);

    /** The root that takes the keyboard and fades into the browser window. */
    public root = $state<HTMLDivElement>();

    /** A refused move's explanation, in the core's words when it has them. */
    public error = $state<string | null>(null);

    /** Whether Setup is finishing, including while its window hands over. */
    public finishing = $state(false);

    /** The size of the room Setup draws over. */
    public size = $state.raw({ width: innerWidth, height: innerHeight });

    /** Whether the room can only fit the steps. */
    public readonly narrow = $derived(this.size.width < DesignLayout.setupRoomMinimumWidth.points);

    /** The width of the sheet once the steps share the room with the preview. */
    public readonly stepsWidth = $derived(
        this.narrow
            ? this.size.width
            : Math.min(
                  DesignLayout.setupPanelMaximumWidth.points,
                  Math.max(DesignLayout.setupPanelMinimumWidth.points, this.size.width / 3),
              ),
    );

    /** The sheet's motion, as the Mac's BrowserSetupWindowContent moves it. */
    public readonly sheetMotion = $derived(Timed.reducesMotion() ? SetupWindowModel.still : tokens.onboardingSheet);

    /** The motion from Setup's paper room to the browser window. */
    public readonly handOverMotion = $derived(
        Timed.reducesMotion() ? SetupWindowModel.still : tokens.onboardingHandOver,
    );

    /** The flow this presentation opened, once its StartSetup answer has arrived. */
    public readonly flow = $derived.by((): SetupFlowState | null => {
        this.session.coreVersion;
        return this.starting ? null : this.session.core.state.setupFlow;
    });

    private readonly draft = $derived.by(() => (this.session.coreVersion, this.session.core.state.setupDraft));

    /** The first draft Space, ready beneath the welcome. */
    public readonly firstSpaceId = $derived(this.draft?.spaces[0]?.spaceId ?? null);

    /** The Space being edited, or the last edited Space kept in view on steps that edit none. */
    public readonly shownSpaceId = $derived.by(
        () =>
            this.flow?.walk.editedSpaceId ??
            this.importing.previewSpaceId ??
            this.lastEditedSpaceId ??
            this.firstSpaceId,
    );

    /** The look of the preview's Space, which colors the paper room. */
    public readonly shownLook = $derived(
        this.draft?.spaces.find((space) => space.spaceId === this.shownSpaceId)?.customization.branding ?? null,
    );

    /** Whether the preview and sheet are moving into the browser window. */
    public get isTakingOver(): boolean {
        return this.takingOver;
    }

    // #endregion

    // #region Constructors

    /** Opens Setup for this window and gives it the keyboard while it is showing. */
    public constructor(session: Session, entry: SetupEntry, launcher: SetupLauncher) {
        this.session = session;
        this.launcher = launcher;
        this.handOver = new SetupHandOver(session, launcher);
        this.importing = new SetupImportModel(session);
        const held = launcher.shown?.held;
        void this.send(StartSetup({ workspaceId: session.workspaceId, entry })).then(
            (started) => (this.starting = !started),
        );

        $effect(() => {
            const before = document.title;
            document.title = SetupLabel.windowTitle.text;
            const resize = (): void => {
                this.size = { width: innerWidth, height: innerHeight };
            };
            const keyDown = (event: KeyboardEvent): void => this.keyDown(event);
            addEventListener("resize", resize);
            addEventListener("keydown", keyDown);
            return () => {
                this.active = false;
                cancelAnimationFrame(this.handOverFrame);
                document.title = before;
                removeEventListener("resize", resize);
                removeEventListener("keydown", keyDown);
            };
        });
        $effect(() => {
            if (!held) this.root?.focus();
        });
        $effect.pre(() => {
            const edited = this.flow?.walk.editedSpaceId;
            if (edited) this.lastEditedSpaceId = edited;
        });
        $effect(() => {
            if (!this.takingOver || !this.root) return;
            const root = this.root;
            const fade = untrack(() => PoseAnimation.play(root, { opacity: 1 }, { opacity: 0 }, this.handOverMotion));
            void fade.finished.then(
                () => {
                    if (this.active) this.completeHandOver();
                },
                () => undefined,
            );
            return () => fade.cancel();
        });
    }

    // #endregion

    // #region Actions - Walking

    /** Presses an offered button when it can be taken. */
    public press(button: SetupOfferedButton): void {
        if (!this.moving && !this.holdsWalk && button.isEnabled) performSetupMove(button.move, this);
    }

    /** Opens the place the core's chip names. */
    public openStep(chip: SetupWalkChip): void {
        if (!this.moving && !this.holdsWalk) void this.send(chip.open);
    }

    /** Opens a draft Space's page. */
    public openSpace(spaceId: string): void {
        if (!this.moving && !this.holdsWalk) void this.send(ShowSetupPlace({ place: SetupSpacePlace({ spaceId }) }));
    }

    /** Presses the core's way on, including when Return acts as the default button. */
    public pressForward(): void {
        const forward = this.flow?.walk.forward;
        if (forward) this.press(forward);
    }

    /** Sends the place change the core offered. */
    public setupGoMove(move: SetupGoMove): void {
        void this.send(move.show);
    }

    /** Finishes Setup and fades its paper room after the browser window draws underneath. */
    public setupFinishMove(move: SetupFinishMove): void {
        this.finishing = true;
        this.error = null;
        void this.takeOver(move);
    }

    /** Closes Setup when the walk offers to leave. */
    public setupLeaveMove(_move: SetupLeaveMove): void {
        this.launcher.close();
    }

    private async takeOver(move: SetupFinishMove): Promise<void> {
        try {
            if (move.importsFirst) this.result = await this.importing.apply();
            if (!this.active) return;
            await this.handOver.finish();
            if (!this.active) return;
            this.handOverFrame = requestAnimationFrame(() => {
                this.handOverFrame = requestAnimationFrame(() => {
                    this.takingOver = true;
                });
            });
        } catch (failure) {
            if (!this.active) return;
            this.error = SetupRefusal.of(failure).message;
            this.finishing = false;
        }
    }

    private completeHandOver(): void {
        this.launcher.close();
        if (this.result) WindowNotices.shared.post({ message: this.result, symbol: "checkmark.circle" });
    }

    private async send(intent: Intent): Promise<boolean> {
        this.moving = true;
        try {
            await this.session.core.send(intent);
            this.error = null;
            return true;
        } catch (failure) {
            this.error = SetupRefusal.of(failure).message;
            return false;
        } finally {
            this.moving = false;
        }
    }

    /** Closes first-run Setup with its host, or dismisses the rerun over Settings. */
    public close(): void {
        if (this.finishing) return;
        if (this.session.setup.current) {
            void this.session.shell?.window("requestClose");
            return;
        }
        this.launcher.close();
    }

    private keyDown(event: KeyboardEvent): void {
        const root = this.root;
        if (root && SurfaceFocus.isFront(root) && KeyboardKey.escape.matches(event) && !event.defaultPrevented) {
            const target = event.target instanceof Element ? event.target : null;
            if (target?.closest('[role="dialog"]') !== root) return;
            event.preventDefault();
            this.close();
            return;
        }
        if (!KeyboardKey.enter.matches(event) || event.defaultPrevented || event.isComposing) return;
        const target = event.target instanceof Element ? event.target : null;
        if (target?.closest("button, select, textarea, [contenteditable]")) return;
        if (target?.closest("[role=dialog]") !== root) return;
        event.preventDefault();
        this.pressForward();
    }

    // #endregion

    // #region Actions - Motion

    /** The translated pose for the preview of Ohm beside the steps. */
    private preview(landing: boolean): readonly number[] {
        const inset = SetupWindowModel.previewInset;
        if (this.takingOver) return [-(this.stepsWidth + inset), -inset, 1];
        if (landing) return [this.size.width - this.stepsWidth, 0, 0];
        return [0, 0, 1];
    }

    /** Moves the preview alongside the paper edge on the same spring. */
    public movePreview(landing: () => boolean): Attachment<HTMLElement> {
        return (element) =>
            this.motion(
                element,
                () => this.preview(landing()),
                ([x, y, opacity]) => ({
                    translate: x + "px " + y + "px",
                    opacity,
                }),
            );
    }

    /** Clips the fixed-width sheet by moving its viewport and counter-moving the paper. */
    public moveSheet(landing: () => boolean, counter = false): Attachment<HTMLElement> {
        return (element) =>
            this.motion(
                element,
                () => {
                    const visibleWidth = this.takingOver ? 0 : landing() ? this.size.width : this.stepsWidth;
                    return [visibleWidth - this.size.width, this.takingOver && !counter ? 0 : 1];
                },
                ([x, opacity]) => ({ translate: (counter ? -x : x) + "px", opacity }),
            );
    }

    private motion(
        element: HTMLElement,
        target: () => readonly number[],
        frame: (pose: readonly number[]) => Keyframe,
    ): () => void {
        const spring = new SpringAnimation(element);
        $effect(() => {
            const timing = this.presentationSpring();
            const pose = target();
            untrack(() =>
                spring.follow(timing, pose, frame, (resting) => {
                    const style = frame(resting);
                    element.style.translate = String(style.translate);
                    element.style.opacity = String(style.opacity);
                }),
            );
        });
        return () => spring.cancel();
    }

    private presentationSpring(): Spring | null {
        if (Timed.reducesMotion()) return null;
        return this.takingOver ? tokens.onboardingHandOver : tokens.onboardingSheet;
    }

    /** Keeps a control in place while the surrounding sheet fades out. */
    public static keepOnSheet(_node: Element, timing: Timing): TransitionConfig {
        const { duration, delay } = Timed.of(timing);
        return { duration, delay };
    }

    // #endregion
}
