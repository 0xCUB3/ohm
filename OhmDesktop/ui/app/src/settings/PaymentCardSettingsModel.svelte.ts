import type { Session } from "../Session";

/** Opens BrowserCardSettingsPane's protected native counterpart from Autofill Settings. */
export class PaymentCardSettingsModel {
    // #region Variables

    private readonly session: Session;
    public readonly title = "Payment Cards";
    public readonly symbol = "creditcard";
    public readonly available = $derived.by(() => this.session.shell?.supportsPaymentCards === true);

    // #endregion

    // #region Constructors

    public constructor(session: Session) {
        this.session = session;
    }

    // #endregion

    // #region Actions - Payment cards

    public open(): void {
        void this.session.shell?.managePaymentCards().catch(() => false);
    }

    // #endregion
}
