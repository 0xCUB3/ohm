import { PromptLabel, SettingsLabel, SpaceMenuAction, SpaceMenuChoice, type SpaceState } from "@ohm/contracts";

import type { Session } from "../Session";
import type { CoreMenuPresenter } from "../shell/ContextMenu/CoreMenuPresenter";
import { SpaceAccess } from "../spaces/SpaceAccess";

/**
 * The lock on a Space, as the Mac's BrowserSpaceAccessPolicySection draws it
 * (`SettingsSurface.spaceLock`): one switch, named for the way this device
 * asks its owner. The core sends the Windows verification request before
 * protection is applied, and the switch reflects only the core’s policy.
 */
export class SpaceLockSwitch {
    // #region Variables

    private readonly session: Session;
    private readonly menus: CoreMenuPresenter;
    private readonly spaceOf: () => SpaceState;

    /** What the switch says. */
    public readonly title = SettingsLabel.requireWindowsHello.text;

    /** What the line under the switch says while the lock changes. */
    public readonly updatingText = SettingsLabel.updatingSpaceProtection.text;

    /** What cancels Ohm’s wait for verification. */
    public readonly cancelText = PromptLabel.cancel.text;

    /** Why this device cannot protect a Space, when verification is unavailable. */
    public get unavailableText(): string | null {
        return this.isOn ? null : SpaceAccess.shared.useProtectionUnavailable(this.session);
    }

    /** Whether the Space asks its owner before it shows. */
    public get isOn(): boolean {
        return this.space.settings.requiresAuthentication;
    }

    /** Whether this Space is waiting for verification. */
    public get isUpdating(): boolean {
        return SpaceAccess.shared.useIsVerifying(this.session, this.space.id);
    }

    /** Whether the window can start another change to the lock. */
    public get isDisabled(): boolean {
        return this.unavailableText !== null || SpaceAccess.shared.useIsVerifying(this.session);
    }

    /** The Space as the core holds it now. */
    private get space(): SpaceState {
        const shown = this.spaceOf();
        return this.session.state.space(this.session.workspaceId, shown.id) ?? shown;
    }

    // #endregion

    // #region Constructors

    /** The lock of the Space `spaceOf` answers, changed through the window's `menus`. */
    public constructor(session: Session, menus: CoreMenuPresenter, spaceOf: () => SpaceState) {
        this.session = session;
        this.menus = menus;
        this.spaceOf = spaceOf;
    }

    // #endregion

    // #region Actions - Locking

    /** Turns the lock the other way, as the Space's menu does. */
    public toggle(): void {
        if (this.isDisabled) return;
        const action = this.isOn ? SpaceMenuAction.turnLockOff : SpaceMenuAction.turnLockOn;
        this.menus.choose(SpaceMenuChoice({ workspaceId: this.session.workspaceId, spaceId: this.space.id, action }));
    }

    /** Cancels Ohm’s wait and keeps the Space’s current policy. */
    public cancel(): void {
        SpaceAccess.shared.cancelVerification(this.session);
    }

    // #endregion
}
