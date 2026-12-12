import { untrack } from "svelte";

import { CustomizeSetupSpace, type SetupDraftSpace, type SpaceCustomization } from "@ohm/contracts";

import type { Session } from "../Session";
import { SetupRefusal } from "./SetupRefusal";

// #region Types

/** The draft Space a Setup page edits, as `SetupSpaceDraft` holds it. */
export interface SetupSpace {
    readonly space: SetupDraftSpace | null;
    /** The customization the page shows: the person's newest change, or the draft's. */
    readonly customization: SpaceCustomization | null;
    /** The Space with `change` made to its newest customization. */
    customize(change: (current: SpaceCustomization) => SpaceCustomization): void;
    readonly error: string | null;
}

/** Which draft Space a page edits, and the session whose core holds the draft. */
export interface SetupSpaceSource {
    readonly session: Session;
    readonly spaceId: string | null;
}

// #endregion

/**
 * The draft Space a Setup page edits, as the Mac's
 * BrowserManualSetupModel.customize sends it: every change carries the whole
 * customization, name, symbol, accent and look. Changes show at once and
 * reach the core at most once a frame, the newest each time, so a drag on a
 * color wheel or a name typed fast never queues behind itself. Make it during
 * a component's initialization.
 */
export class SetupSpaceDraft implements SetupSpace {
    // #region Variables

    private readonly source: SetupSpaceSource;
    /** The person's newest change, shown until the core's draft holds it. */
    private local: SpaceCustomization | null;
    /** The change waiting for the next frame to go to the core. */
    private latest: SpaceCustomization | null;
    private frame: number | null;
    private sending: number;

    /** The draft Space, as the core last published it. */
    public readonly space: SetupDraftSpace | null;

    /** The customization the page shows: the person's newest change, or the draft's. */
    public readonly customization: SpaceCustomization | null;

    /** Why the core refused the last change, until one goes through. */
    public error: string | null;

    /** The draft itself, as a look editor follows it. */
    public get current(): SetupSpace {
        return this;
    }

    // #endregion

    // #region Constructors

    /** Edits the draft Space `source` names, in its session's core. */
    public constructor(source: SetupSpaceSource) {
        this.source = source;
        this.local = $state.raw<SpaceCustomization | null>(null);
        this.latest = null;
        this.frame = null;
        this.sending = 0;
        this.error = $state<string | null>(null);
        this.space = $derived.by(() => this.draftSpace());
        this.customization = $derived(this.local ?? this.space?.customization ?? null);
        // Another Space's page starts from that Space, once what is pending for
        // the last one has gone to it.
        $effect(() => this.follow(this.source.spaceId));
    }

    // #endregion

    // #region Actions - Editing

    /** The Space with `change` made to its newest customization. */
    public customize(change: (current: SpaceCustomization) => SpaceCustomization): void {
        const base = this.latest ?? this.local ?? this.space?.customization;
        if (!base) return;
        const next = change(base);
        this.latest = next;
        this.local = next;
        const id = this.source.spaceId;
        if (this.frame === null) this.frame = requestAnimationFrame(() => this.send(id));
    }

    private draftSpace(): SetupDraftSpace | null {
        const { session } = this.source;
        void session.coreVersion;
        const id = this.source.spaceId;
        return session.core.state.setupDraft?.spaces.find((each) => each.spaceId === id) ?? null;
    }

    /** Starts afresh for the Space `id`, answering what sends what is still pending for it when the page moves on. */
    private follow(id: string | null): () => void {
        untrack(() => {
            this.latest = null;
            this.local = null;
        });
        return (): void => this.leave(id);
    }

    private leave(id: string | null): void {
        if (this.frame === null) return;
        cancelAnimationFrame(this.frame);
        this.send(id);
    }

    /** Sends the newest change to the core for the Space `id`. */
    private send(id: string | null): void {
        this.frame = null;
        const customization = this.latest;
        if (!customization || !id) return;
        const ticket = ++this.sending;
        this.source.session.core.send(CustomizeSetupSpace({ spaceId: id, customization })).then(
            () => this.sent(ticket),
            (failure: unknown) => {
                this.error = SetupRefusal.of(failure).message;
            },
        );
    }

    /** The core's draft holds the change now, unless the person changed it again since. */
    private sent(ticket: number): void {
        this.error = null;
        if (ticket === this.sending && this.frame === null) {
            this.latest = null;
            this.local = null;
        }
    }

    // #endregion
}
