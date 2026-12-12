import { ContentBlockingLevel, SetContentBlockingLevel } from "@ohm/contracts";

import type { CoreConnection } from "../../Session";
import { SettingsIntent } from "../SettingsIntent";

/** BrowserAdBlockingLevelSection's choice of level, which applies the core's corresponding list defaults. */
export class AdBlockingLevel {
    // #region Static Variables

    /** The levels the core offers, in display order. */
    public static readonly choices = ContentBlockingLevel.all.map((level) => ({ value: level, label: level.title }));

    // #endregion

    // #region Variables

    private readonly intents: SettingsIntent;

    // #endregion

    // #region Constructors

    /** Edits the ad blocking level in this session. */
    public constructor(connection: CoreConnection) {
        this.intents = new SettingsIntent(connection);
    }

    // #endregion

    // #region Actions - Level

    /** Applies the list defaults for the selected level. */
    public choose(level: ContentBlockingLevel): void {
        this.intents.send(SetContentBlockingLevel({ level }));
    }

    // #endregion
}
