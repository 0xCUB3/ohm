import { SettingsDestination } from "@ohm/contracts";

/**
 * What the person typed in Settings' search field, as the Mac's
 * matchesSearchQuery finds a page by it: in any of the page's title, its
 * navigation title, its subtitle or its search terms, ignoring case and
 * accents. It stays in the interface because the core holds no translations
 * to search in.
 */
export class SettingsSearch {
    // #region Variables

    private readonly wanted: string;

    /** Whether nothing is typed, which finds everything. */
    public get isEmpty(): boolean {
        return this.wanted.length === 0;
    }

    // #endregion

    // #region Constructors

    public constructor(text: string) {
        this.wanted = SettingsSearch.folded(text.trim());
    }

    // #endregion

    // #region Actions - Finding

    /** Whether the search finds `destination` by any of its words. */
    public finds(destination: SettingsDestination): boolean {
        return (
            this.isEmpty ||
            [destination.title, destination.navigationTitle, destination.subtitle, destination.searchTerms].some(
                (text) => this.contains(text),
            )
        );
    }

    /** Whether the search finds a Space named `name`: by its name, or as Spaces' own page. */
    public findsSpace(name: string): boolean {
        return this.finds(SettingsDestination.spaces) || this.contains(name);
    }

    private contains(text: string): boolean {
        return SettingsSearch.folded(text).includes(this.wanted);
    }

    /** `text` as search compares it: without accents, in lower case. */
    private static folded(text: string): string {
        return text
            .normalize("NFD")
            .replace(/\p{Diacritic}/gu, "")
            .toLowerCase();
    }

    // #endregion
}
