import { type FilterLists, type SearchCatalogChanged, type SearchProvider, SetDefaultSearch } from "@ohm/contracts";

import type { Session } from "../../Session";

/**
 * BrowserSetupHomePage: what makes Ohm home, each choice taking effect at
 * once, as in Settings: the default browser, the search engine and the level
 * ad blocking blocks at.
 */
export class SetupHomePageModel {
    // #region Variables

    private readonly session: Session;

    /** The search providers, as the core last published them, or null before it has. */
    public readonly catalog: SearchCatalogChanged | null;

    /** The filter lists, as the core last published them, or null before it has. */
    public readonly lists: FilterLists | null;

    /** The providers the person may make the default, as the core offers them. */
    public readonly choices: readonly SearchProvider[];

    // #endregion

    // #region Constructors

    /** Reads and changes `session`'s search and ad blocking. */
    public constructor(session: Session) {
        this.session = session;
        this.catalog = $derived.by(() => (session.coreVersion, session.core.state.search));
        this.lists = $derived.by(() => (session.coreVersion, session.core.state.filterLists));
        this.choices = $derived(this.catalog?.defaultChoices ?? []);
    }

    // #endregion

    // #region Actions - Search

    /** Makes the provider named `name` the default, when it is one the person may choose. */
    public chooseSearch(name: string): void {
        const provider = this.choices.find((each) => each.name === name);
        if (provider) void this.session.core.send(SetDefaultSearch({ provider })).catch(() => undefined);
    }

    // #endregion
}
