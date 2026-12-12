import { EngineKind, MovePinnedExtension, type SpaceState } from "@ohm/contracts";

import type { Session } from "../../Session";

// #region Types

interface PinStripContext {
    readonly space: SpaceState;
    readonly live: boolean;
}

interface PinDrag {
    readonly pointer: number;
    readonly spaceId: string;
    readonly profileId: string;
    readonly origin: number;
    readonly source: number;
    readonly slots: readonly string[];
    readonly stride: number;
}

// #endregion

/** Moves a tile along its Space's pin strip, as the Mac's BrowserPinnedExtensionActionList does. */
export class PinnedExtensionDrag {
    // #region Static Variables

    private static readonly travel = 4;

    // #endregion

    // #region Variables

    private readonly session: Session;
    private readonly context: PinStripContext;
    private drag = $state.raw<PinDrag | null>(null);
    private offset = $state(0);
    private moved = $state(false);
    private suppressClick = false;

    private get landing(): number {
        const drag = this.drag;
        if (!drag) return 0;
        return Math.min(drag.slots.length - 1, Math.max(0, drag.source + Math.round(this.offset / drag.stride)));
    }

    // #endregion

    // #region Constructors

    public constructor(session: Session, context: PinStripContext) {
        this.session = session;
        this.context = context;
    }

    // #endregion

    // #region Actions - Presenting

    public carries(extensionId: string): boolean {
        const drag = this.drag;
        return this.moved && !!drag && drag.slots[drag.source] === extensionId;
    }

    /** The carried tile follows the pointer, and the intervening tiles make room for it. */
    public position(extensionId: string): string | undefined {
        const drag = this.drag;
        if (!drag || !this.moved) return undefined;
        const index = drag.slots.indexOf(extensionId);
        const landing = this.landing;
        if (index === drag.source) return `${this.offset}px`;
        if (index > drag.source && index <= landing) return `${-drag.stride}px`;
        if (index < drag.source && index >= landing) return `${drag.stride}px`;
        return undefined;
    }

    // #endregion

    // #region Actions - Dragging

    public begin(event: PointerEvent & { currentTarget: HTMLButtonElement }): void {
        if (!event.isPrimary || event.button !== 0 || !this.context.live) return;
        this.suppressClick = false;
        const button = event.currentTarget;
        const tiles = Array.from(
            button.parentElement?.querySelectorAll<HTMLButtonElement>("[data-extension-pin]") ?? [],
        );
        const [first, second] = tiles;
        const source = tiles.indexOf(button);
        if (!first || !second || source < 0) return;
        const stride = second.offsetLeft - first.offsetLeft;
        if (stride <= 0) return;
        const { id: spaceId, profileId } = this.context.space;
        this.drag = {
            pointer: event.pointerId,
            spaceId,
            profileId,
            origin: event.clientX,
            source,
            slots: tiles.map((tile) => tile.dataset.extensionPin ?? ""),
            stride,
        };
        this.offset = 0;
        this.moved = false;
        button.setPointerCapture(event.pointerId);
    }

    public move(event: PointerEvent): void {
        if (this.drag?.pointer !== event.pointerId) return;
        this.offset = event.clientX - this.drag.origin;
        if (Math.abs(this.offset) >= PinnedExtensionDrag.travel) this.moved = true;
    }

    public finish(event: PointerEvent): void {
        const drag = this.drag;
        if (drag?.pointer !== event.pointerId) return;
        this.move(event);
        const landing = this.landing;
        const { id: spaceId, profileId } = this.context.space;
        this.suppressClick = this.moved;
        this.drag = null;
        if (
            !this.moved ||
            landing === drag.source ||
            !this.context.live ||
            drag.spaceId !== spaceId ||
            drag.profileId !== profileId
        )
            return;
        const extensionId = drag.slots[drag.source];
        if (!extensionId) return;
        const remaining = drag.slots.filter((id) => id !== extensionId);
        void this.session.core
            .sendQuietly(
                MovePinnedExtension({
                    spaceId,
                    engine: EngineKind.chromium,
                    extensionId,
                    beforeExtensionId: remaining[landing] ?? null,
                }),
            )
            .catch(() => undefined);
    }

    public cancel(event: PointerEvent): void {
        if (this.drag?.pointer !== event.pointerId) return;
        this.suppressClick = this.moved;
        this.drag = null;
    }

    /** A release that settled a tile must not run it. Keyboard activation still does. */
    public activates(event: MouseEvent): boolean {
        return event.detail === 0 || !this.suppressClick;
    }

    // #endregion
}
