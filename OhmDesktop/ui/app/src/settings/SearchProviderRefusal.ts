import {
    type InvalidSearchEngine,
    messageOfRejection,
    type Rejection,
    RejectionResponder,
    SearchEngineFlaw,
} from "@ohm/contracts";

/**
 * What the search provider editor says when the core refuses a provider, as
 * the Mac's `BrowserCustomSearchProviderError` words it: the flaw the core
 * found in the provider, or the rejection's own message.
 */
export class SearchProviderRefusal extends RejectionResponder<void, string> {
    // #region Static Variables

    public static readonly shared = new SearchProviderRefusal();

    // #endregion

    // #region Actions - Wording

    /** The line the editor shows for `rejection`. */
    public message(rejection: Rejection): string {
        return this.respond(rejection) ?? messageOfRejection(rejection) ?? SearchEngineFlaw.invalidTemplate.message;
    }

    /** A provider with a flaw names the flaw. */
    public override invalidSearchEngine(rejection: InvalidSearchEngine): string {
        return rejection.flaw.message;
    }

    // #endregion
}
