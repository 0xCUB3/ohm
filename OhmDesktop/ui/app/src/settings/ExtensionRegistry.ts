import {
    EngineKind,
    ExtensionIcons,
    type InstalledExtension,
    ListExtensions,
    messageOfRejection,
    type SpaceState,
    ToastNotice,
} from "@ohm/contracts";
import { CoreRejection } from "@ohm/core-client";

import type { Session } from "../Session";

/** A profile's artwork and the refusal, if any, read before Extensions is presented. */
interface PreparedRegistry {
    readonly icons: ReadonlyMap<string, Uint8Array>;
    readonly refusal: string | null;
}

/** Requests the live registry through the core and keeps the artwork for its initial frame. */
export class ExtensionRegistry {
    // #region Static Variables

    private static readonly windows = new WeakMap<Session, ExtensionRegistry>();

    // #endregion

    // #region Variables

    private readonly session: Session;
    private readonly prepared: Map<string, PreparedRegistry>;

    // #endregion

    // #region Constructors

    private constructor(session: Session) {
        this.session = session;
        this.prepared = new Map();
    }

    // #endregion

    // #region Actions - Preparation

    /** The registry reads for this window. */
    public static of(session: Session): ExtensionRegistry {
        const existing = this.windows.get(session);
        if (existing) return existing;
        const registry = new ExtensionRegistry(session);
        this.windows.set(session, registry);
        return registry;
    }

    /** Makes the installed list and its artwork available before the tab replaces its predecessor. */
    public async prepare(space: SpaceState): Promise<void> {
        try {
            await this.list(space);
        } catch (error: unknown) {
            if (!(error instanceof CoreRejection)) throw error;
            const refusal = messageOfRejection(error.rejection) ?? ToastNotice.unavailable.text;
            this.prepared.set(space.id, { icons: new Map(), refusal });
            return;
        }
        this.prepared.set(space.id, { icons: await this.readIcons(space), refusal: null });
    }

    /** The opening artwork for a Space whose tab was prepared. */
    public iconsFor(space: SpaceState): ReadonlyMap<string, Uint8Array> {
        return this.prepared.get(space.id)?.icons ?? new Map();
    }

    /** The core's refusal from asking for this Space's registry. */
    public refusalFor(space: SpaceState): string | null {
        return this.prepared.get(space.id)?.refusal ?? null;
    }

    /** Requests artwork from the profile's engine. */
    public async readIcons(space: SpaceState): Promise<ReadonlyMap<string, Uint8Array>> {
        const answer = await this.session.core.request(ExtensionIcons({ profileId: space.profileId }));
        const icons = new Map<string, Uint8Array>();
        for (const icon of answer.icons) {
            if (icon.image?.length) icons.set(icon.extensionId, icon.image);
        }
        return icons;
    }

    /** Asks the engine to list this Space, and waits for its first registry report. */
    public async list(space: SpaceState): Promise<readonly InstalledExtension[]> {
        const state = this.session.core.state;
        let stop: (() => void) | undefined;
        const reported = new Promise<readonly InstalledExtension[]>((resolve) => {
            const accept = (): void => {
                const installed = state.installedExtensions.get(space.profileId);
                if (installed) resolve(installed);
            };
            stop = state.subscribe(accept);
            accept();
        });
        try {
            await this.session.core.send(ListExtensions({ spaceId: space.id, engine: EngineKind.chromium }));
            return await reported;
        } finally {
            stop?.();
        }
    }

    // #endregion
}
