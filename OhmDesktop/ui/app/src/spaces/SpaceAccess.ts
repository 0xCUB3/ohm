import { createSubscriber } from "svelte/reactivity";

import {
    BeginUnlockingSpace,
    FinishUnlockingSpace,
    LockSpace,
    SpaceAccessLabel,
    SpaceQuestionLabel,
    type SpaceState,
    TextFormat,
    type VerifySpaceProtection,
} from "@ohm/contracts";
import { CoreRejection, type OhmKernel, type ShellTransport } from "@ohm/core-client";

import { KeyboardKey } from "../core/KeyboardKey";
import type { Session } from "../Session";
import { WindowNotices } from "../WindowNotices";
import { SpaceInactivityLock } from "./SpaceInactivityLock";
import { SpaceUnlockRejection } from "./SpaceUnlockRejection";
import { SpaceVerification } from "./SpaceVerification";

/** Coordinates device authentication with the core's Space grants, as BrowserSpaceAccessController does. */
export class SpaceAccess {
    // #region Static Variables

    private static readonly busyRejection = new SpaceUnlockRejection();

    /** The access ledger shared by this window's Space surfaces. */
    public static readonly shared = new SpaceAccess(TextFormat.shared);

    // #endregion

    // #region Variables

    private readonly format: TextFormat;
    private readonly listeners = new Set<() => void>();
    private readonly trackPresentation: () => void;

    /** The last unsuccessful attempt's message and the Space it belongs to. */
    private failure: { readonly spaceId: string; readonly reason: SpaceAccessLabel } | null = null;

    /** The one owner prompt this window is waiting for, until it answers or is canceled. */
    private pending: { readonly session: Session; readonly spaceId: string; readonly cancel: AbortController } | null =
        null;

    /** Shells that answered unavailable while trying to protect a Space. */
    private readonly unavailable = new WeakSet<Pick<ShellTransport, "verifyOwner">>();

    // #endregion

    // #region Constructors

    /** Follows presentation changes to the last unlock attempt and formats its lock prompts. */
    public constructor(format: TextFormat) {
        this.format = format;
        this.trackPresentation = createSubscriber((update) => {
            this.listeners.add(update);
            return () => {
                this.listeners.delete(update);
            };
        });
    }

    // #endregion

    // #region Actions - Grants

    /** Whether the Space requires a grant the core has not published for it. */
    public isLocked(core: OhmKernel, space: SpaceState): boolean {
        return space.settings.requiresAuthentication && core.state.spaceAccess.get(space.id)?.isUnlocked !== true;
    }

    /** Whether the core is waiting for owner verification, optionally for this Space. */
    public isAuthenticating(core: OhmKernel, spaceId?: string): boolean {
        if (spaceId) return core.state.spaceAccess.get(spaceId)?.isAuthenticating === true;
        return [...core.state.spaceAccess.values()].some((access) => access.isAuthenticating);
    }

    /** The last unsuccessful unlock's message, or the setup instructions where the window has no shell. */
    public useAccessFailure(session: Session, spaceId: string): string | null {
        this.trackPresentation();
        if (!this.verifier(session)) return SpaceAccessLabel.setUpWindowsHello.text;
        return this.failure?.spaceId === spaceId ? this.failure.reason.text : null;
    }

    /** Whether this window is waiting for verification, optionally for one Space. */
    public useIsVerifying(session: Session, spaceId?: string): boolean {
        this.trackPresentation();
        return this.pending?.session === session && (spaceId === undefined || this.pending.spaceId === spaceId);
    }

    /** Why this window cannot offer to protect a Space. */
    public useProtectionUnavailable(session: Session): string | null {
        this.trackPresentation();
        const verifier = this.verifier(session);
        return !verifier || this.unavailable.has(verifier) ? SpaceAccessLabel.setUpWindowsHello.text : null;
    }

    /** Cancels this window's wait even if the system prompt has yet to answer. */
    public cancelVerification(session: Session): boolean {
        if (this.pending?.session !== session || this.pending.cancel.signal.aborted) return false;
        this.pending.cancel.abort();
        return true;
    }

    /** Escape cancels the owner prompt's wait when Ohm has keyboard focus. */
    public verificationKey(session: Session, event: KeyboardEvent): void {
        if (!KeyboardKey.escape.matches(event) || event.isComposing || !this.cancelVerification(session)) return;
        event.preventDefault();
        event.stopPropagation();
    }

    /** Verifies first, then sends the protection choice for the same profile the prompt named. */
    public async protectSpace(session: Session, action: VerifySpaceProtection): Promise<void> {
        if (this.pending || this.isAuthenticating(session.core)) return;
        const verifier = this.verifier(session);
        if (!verifier || this.unavailable.has(verifier)) {
            WindowNotices.shared.postFailure(SpaceAccessLabel.setUpWindowsHello.text);
            return;
        }
        const cancel = this.beginVerification(session, action.spaceId);
        try {
            const result = await this.verify(verifier, action.reason, cancel.signal);
            if (cancel.signal.aborted) return;
            if (result.failure) {
                if (result === SpaceVerification.unavailable) this.unavailable.add(verifier);
                WindowNotices.shared.postFailure(result.failure.text);
                return;
            }
            const space = session.core.state.space(session.workspaceId, action.spaceId);
            if (space?.profileId !== action.profileId) {
                WindowNotices.shared.postFailure(action.failureMessage);
                return;
            }
            if (space.settings.requiresAuthentication) return;
            await session.core.send(action.intent);
            await session.core.send(LockSpace({ spaceId: action.spaceId }));
        } catch {
            WindowNotices.shared.postFailure(action.failureMessage);
        } finally {
            this.endVerification();
        }
    }

    /** Asks the platform to verify the owner, and lets the core decide whether to grant access. */
    public async unlockSpace(
        session: Session,
        space: SpaceState,
        reason?: string,
        relockedMessage?: string,
    ): Promise<boolean> {
        const { core } = session;
        if (!this.isLocked(core, space)) return true;
        if (this.pending) return false;
        const verifier = this.verifier(session);
        if (!verifier) {
            this.setFailure(space.id, SpaceAccessLabel.setUpWindowsHello);
            return false;
        }
        const cancel = this.beginVerification(session, space.id);
        try {
            return await this.unlock(session, space, verifier, cancel.signal, reason, relockedMessage);
        } finally {
            this.endVerification();
        }
    }

    private async unlock(
        session: Session,
        space: SpaceState,
        verifier: Pick<ShellTransport, "verifyOwner">,
        signal: AbortSignal,
        reason?: string,
        relockedMessage?: string,
    ): Promise<boolean> {
        const { core } = session;
        const requestId = crypto.randomUUID();
        try {
            await core.send(BeginUnlockingSpace({ workspaceId: session.workspaceId, spaceId: space.id, requestId }));
        } catch (error) {
            // This rejection carries only its wire tag and has no generated visitor.
            if (error instanceof CoreRejection && SpaceAccess.busyRejection.respond(error.rejection)) return false;
            this.setFailure(space.id, SpaceAccessLabel.authenticationUnavailable);
            return false;
        }
        if (!this.isAuthenticating(core, space.id)) return core.state.spaceAccess.get(space.id)?.isUnlocked === true;
        const result = await this.verify(
            verifier,
            reason ?? this.format.format(SpaceQuestionLabel.unlockReason.text, [space.settings.name]),
            signal,
            { spaceId: space.id, requestId },
        );
        const authenticated = !signal.aborted && result.authenticated;
        try {
            await core.send(FinishUnlockingSpace({ spaceId: space.id, requestId, authenticated }));
        } catch {
            if (authenticated) {
                const message =
                    relockedMessage ?? this.format.format(SpaceQuestionLabel.spaceRelocked.text, [space.settings.name]);
                WindowNotices.shared.postFailure(message);
            }
            return false;
        }
        if (signal.aborted) return authenticated;
        if (authenticated) this.unavailable.delete(verifier);
        if (result === SpaceVerification.unavailable) this.unavailable.add(verifier);
        this.setFailure(
            space.id,
            result === SpaceVerification.unavailable ? SpaceAccessLabel.setUpWindowsHello : result.failure,
        );
        return authenticated;
    }

    // #endregion

    // #region Actions - Verification

    private verifier(session: Session): Pick<ShellTransport, "verifyOwner"> | null {
        return session.shell ?? session.engine?.shellStandIn ?? null;
    }

    private beginVerification(session: Session, spaceId: string): AbortController {
        const cancel = new AbortController();
        this.pending = { session, spaceId, cancel };
        this.failure = null;
        this.publishPresentation();
        return cancel;
    }

    private endVerification(): void {
        this.pending = null;
        this.publishPresentation();
    }

    private async verify(
        verifier: Pick<ShellTransport, "verifyOwner">,
        reason: string,
        signal: AbortSignal,
        unlock?: { readonly spaceId: string; readonly requestId: string },
    ): Promise<SpaceVerification> {
        if (signal.aborted) return SpaceVerification.canceled;
        try {
            const outcome = await verifier.verifyOwner(reason, signal, unlock);
            return SpaceVerification.named(outcome);
        } catch {
            return signal.aborted ? SpaceVerification.canceled : SpaceVerification.unavailable;
        }
    }

    private setFailure(spaceId: string, reason: SpaceAccessLabel | null): void {
        this.failure = reason === null ? null : { spaceId, reason };
        this.publishPresentation();
    }

    private publishPresentation(): void {
        for (const listener of this.listeners) listener();
    }

    // #endregion

    // #region Actions - Activity

    /** Locks protected Spaces when the app goes inactive and returns the listener's cleanup. */
    public lockWhenOhmInactive(session: Session): () => void {
        const shell = session.shell;
        if (!shell || typeof BroadcastChannel === "undefined") return () => {};
        return new SpaceInactivityLock(session.core, shell, new BroadcastChannel("ohm-window-activity")).listen();
    }

    // #endregion
}
