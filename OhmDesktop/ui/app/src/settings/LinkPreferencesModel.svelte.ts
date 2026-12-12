import { untrack } from "svelte";

import { AdoptLinkPreferences, type LinkBehavior, type LinkPreferences, SetLinkBehavior } from "@ohm/contracts";

import type { Session } from "../Session";
import { SettingsIntent } from "./SettingsIntent";

// #region Types

interface LinkPreferencesConnection {
    readonly session: Session;
}

// #endregion

/** The session's device link preferences, which the core publishes once asked. */
export class LinkPreferencesModel {
    // #region Variables

    private readonly connection: LinkPreferencesConnection;

    /** The preferences currently published by the core. */
    public readonly current: LinkPreferences | null;

    // #endregion

    // #region Constructors

    /** Follows the preferences in the connection's current session. */
    public constructor(connection: LinkPreferencesConnection) {
        this.connection = connection;
        this.current = $derived(connection.session.state.links);
        $effect(() => this.adopt(this.current));
    }

    // #endregion

    // #region Actions - Preferences

    /** Changes whether one of the core's link behaviors is enabled. */
    public setBehavior(behavior: LinkBehavior, isOn: boolean): void {
        new SettingsIntent(this.connection.session).send(SetLinkBehavior({ behavior, isOn }));
    }

    private adopt(current: LinkPreferences | null): void {
        if (!current) {
            untrack(() =>
                new SettingsIntent(this.connection.session).send(AdoptLinkPreferences({ preferences: null })),
            );
        }
    }

    // #endregion
}
