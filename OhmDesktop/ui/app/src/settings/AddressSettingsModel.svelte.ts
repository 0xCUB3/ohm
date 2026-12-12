import type { Session } from "../Session";

/** Opens BrowserAddressSettingsPane's native counterpart from Autofill Settings. */
export class AddressSettingsModel {
    // #region Variables

    private readonly session: Session;
    public readonly title = "Addresses";
    public readonly caption = "Shared with all Spaces.";
    public readonly symbol = "house.fill";
    public readonly available = $derived.by(() => this.session.shell?.supportsAddresses === true);

    // #endregion

    // #region Constructors

    public constructor(session: Session) {
        this.session = session;
    }

    // #endregion

    // #region Actions - Addresses

    public open(): void {
        void this.session.shell?.manageAddresses().catch(() => false);
    }

    // #endregion
}
