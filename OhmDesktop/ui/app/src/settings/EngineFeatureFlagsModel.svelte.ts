import { untrack } from "svelte";

import {
    EngineCapability,
    LoadAddress,
    OpenPage,
    PagePhase,
    ReleasePage,
    SettingsLabel,
    type SpaceState,
    TransientPresentation,
} from "@ohm/contracts";
import { CoreRejection } from "@ohm/core-client";

import type { Session } from "../Session";
import { SpaceAccess } from "../spaces/SpaceAccess";

/**
 * The embedded Chromium feature flags surface (`ohm://flags/`), as the Mac's
 * BrowserChromiumFeatureFlagSettingsPane hosts it inside Settings
 * (`SettingsSurface.engineFeatureFlags`). The transient page belongs to the
 * Settings tab's Space and profile and releases when either changes or
 * Settings leaves the page.
 */
export class EngineFeatureFlagsModel {
    // #region Static Variables

    /** The engine owns the flags page at this internal address. */
    private static readonly flagsUrl = "ohm://flags/";

    // #endregion

    // #region Variables

    /** The window whose core owns the transient page. */
    private readonly session: Session;

    /** Reads the Settings tab's current Space. */
    private readonly spaceOf: () => SpaceState;

    /** Serializes a replacement behind its predecessor's release. */
    private pageWork = Promise.resolve();

    /** The current page after the core accepts its opening. */
    private pageId = $state<string | null>(null);

    /** The shell's content identifier for the current live page. */
    private content = $state<string | null>(null);

    /** Whether opening, loading or embedding the current page failed. */
    private failed = $state(false);

    /** The current host identity, independent of other Space changes. */
    private readonly spaceId = $derived.by(() => this.spaceOf().id);

    /** The profile the engine opens the page in. */
    private readonly profileId = $derived.by(() => this.spaceOf().profileId);

    /** Whether the current Space and engine can host the flags page. */
    private readonly isAvailable = $derived.by(
        () =>
            Boolean(this.session.shell) &&
            Boolean(
                this.session.state.engines?.engines.some(
                    (engine) => engine.isDefault && engine.capabilities.includes(EngineCapability.featureFlags),
                ),
            ) &&
            !SpaceAccess.shared.isLocked(this.session.core, this.spaceOf()),
    );

    /** The page identity once live, stable across engine reports about that page. */
    private readonly livePageId = $derived.by(() => {
        const id = this.pageId;
        if (!id || this.failed) return null;
        const page = this.session.state.pages.get(id);
        return page?.phase === PagePhase.live && !page.live.failure ? id : null;
    });

    /** Notice shown when feature flags cannot be displayed. */
    public readonly unavailableText = SettingsLabel.featureFlagsUnavailable.text;

    /** Accessibility title for the embedded Chromium surface. */
    public readonly embedTitle = SettingsLabel.chromiumFeatureFlags.text;

    /** The embed content identifier while the flags page is live, or null when unavailable or loading. */
    public get contentId(): string | null {
        if (!this.isAvailable || this.failed || !this.livePageId) return null;
        return this.content;
    }

    // #endregion

    // #region Constructors

    /** Creates the feature flags surface model for `session` in `spaceOf`, managing the transient page lifecycle. */
    public constructor(session: Session, spaceOf: () => SpaceState) {
        this.session = session;
        this.spaceOf = spaceOf;
        this.bindLifecycle();
    }

    // #endregion

    // #region Actions - Lifecycle

    /** Opens on a changed host or grant, and embeds only when that page comes live. */
    private bindLifecycle(): void {
        $effect(() => {
            const spaceId = this.spaceId;
            void this.profileId;
            const allowed = this.isAvailable;
            return untrack(() => this.openTransientPage(spaceId, allowed));
        });
        $effect(() => {
            const liveId = this.livePageId;
            if (liveId) return untrack(() => this.resolveContent(liveId));
        });
    }

    /** Defers creation to a frame and releases the page when this activation ends. */
    private openTransientPage(spaceId: string, allowed: boolean): (() => void) | undefined {
        this.pageId = null;
        this.content = null;
        this.failed = false;
        if (!allowed) return undefined;

        const id = crypto.randomUUID();
        let disposed = false;
        let opened = false;
        const release = async (): Promise<void> => {
            if (!opened) return;
            opened = false;
            await this.release(id);
        };
        const frame = requestAnimationFrame(() => {
            this.pageWork = this.pageWork.then(async () => {
                if (disposed) return;
                try {
                    await this.open(id, spaceId);
                    opened = true;
                    if (disposed) return;
                    this.pageId = id;
                    await this.session.core.send(LoadAddress({ pageId: id, url: EngineFeatureFlagsModel.flagsUrl }));
                } catch (error: unknown) {
                    if (!(error instanceof CoreRejection)) throw error;
                    if (!disposed) this.failed = true;
                    await release();
                }
            });
        });
        return () => {
            disposed = true;
            cancelAnimationFrame(frame);
            this.pageWork = this.pageWork.then(release);
        };
    }

    /** Opens a tabless page in the current Space's profile. */
    private async open(pageId: string, spaceId: string): Promise<void> {
        await this.session.core.send(
            OpenPage({
                pageId,
                workspaceId: this.session.workspaceId,
                spaceId,
                tabId: null,
                windowId: this.session.windowId,
                transient: TransientPresentation.settings,
                openerPageId: null,
                openerTabId: null,
            }),
        );
    }

    /** Releases the transient page even if another owner already removed it. */
    private async release(pageId: string): Promise<void> {
        await this.session.core.send(ReleasePage({ pageId, keepsState: false })).catch((error: unknown) => {
            if (!(error instanceof CoreRejection)) throw error;
        });
    }

    /** Resolves the shell surface once for the current live page. */
    private resolveContent(pageId: string): () => void {
        const shell = this.session.shell;
        if (!shell) {
            this.failed = true;
            return () => undefined;
        }
        let current = true;
        void shell
            .embed(pageId)
            .then((value) => {
                if (!current) return;
                this.content = value;
                this.failed = !value;
            })
            .catch((error: unknown) => {
                if (!(error instanceof CoreRejection)) throw error;
                if (current) this.failed = true;
            });
        return () => {
            current = false;
        };
    }

    // #endregion
}
