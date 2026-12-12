/** The sort choices from BrowserPasswordSettingsPane. The core orders the records. */
export class PasswordSort {
    // #region Static Variables

    public static readonly name = new PasswordSort("name", "Name");
    public static readonly all = [
        PasswordSort.name,
        new PasswordSort("site", "Website"),
        new PasswordSort("lastUsed", "Last Used"),
        new PasswordSort("changed", "Last Changed"),
    ];

    // #endregion

    // #region Variables

    public readonly id: string;
    public readonly title: string;

    // #endregion

    // #region Constructors

    private constructor(id: string, title: string) {
        this.id = id;
        this.title = title;
    }

    // #endregion

    // #region Actions - Lookup

    public static named(id: string): PasswordSort {
        return PasswordSort.all.find((sort) => sort.id === id) ?? PasswordSort.name;
    }

    // #endregion
}
