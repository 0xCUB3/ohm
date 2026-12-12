import { AddressBarPlacement, ChooseAddressBarPlacement } from "@ohm/contracts";

import type { Session } from "../Session";
import { type AppearanceCard, AppearanceCards } from "./AppearanceCards";

/** Where the windows show a page's address, as the Mac's `BrowserPlatformAddressBarSettingsSection` draws its cards. */
export class AddressBarPlacementCards extends AppearanceCards {
    // #region Variables

    public readonly cropsToSwitcher = false;

    /** One card for each place, each window wearing the Space icons as the device shows them now. */
    public get cards(): readonly AppearanceCard[] {
        const appearance = this.session.appearance.current;
        return AddressBarPlacement.all.map((placement) => ({
            title: placement.title,
            isChosen: placement === appearance.addressBarPlacement,
            showsBarAbovePage: placement.showsBarInPageCards,
            showsDots: appearance.shownSpaceIcons.showsDots,
            choosing: ChooseAddressBarPlacement({ placement }),
        }));
    }

    // #endregion

    // #region Constructors

    public constructor(session: Session) {
        super(session);
    }

    // #endregion
}
