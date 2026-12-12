import { ChooseSpaceIconDisplay, SpaceIconDisplay } from "@ohm/contracts";

import type { Session } from "../Session";
import { type AppearanceCard, AppearanceCards } from "./AppearanceCards";

/** How the Space switcher shows Spaces, as the Mac's `BrowserSpaceIconsAppearanceGroup` draws its cards. */
export class SpaceIconDisplayCards extends AppearanceCards {
    // #region Variables

    public readonly cropsToSwitcher = true;

    /** One card for each way, the one the switcher shows now chosen. */
    public get cards(): readonly AppearanceCard[] {
        const shown = this.session.appearance.current.shownSpaceIcons;
        return SpaceIconDisplay.all.map((display) => ({
            title: display.title,
            isChosen: display === shown,
            showsBarAbovePage: false,
            showsDots: display.showsDots,
            choosing: ChooseSpaceIconDisplay({ display }),
        }));
    }

    // #endregion

    // #region Constructors

    public constructor(session: Session) {
        super(session);
    }

    // #endregion
}
