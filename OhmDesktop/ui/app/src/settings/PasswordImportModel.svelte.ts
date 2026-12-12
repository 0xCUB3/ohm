import type { ShellPasswordImportAccount, ShellPasswordImportPreview } from "@ohm/core-client";

/** The choices and search of BrowserCredentialImportReview, backed by a redacted native review. */
export class PasswordImportModel {
    // #region Static Variables

    public static readonly keep = 0;
    public static readonly skip = -1;

    // #endregion

    // #region Variables

    private selections = $state.raw<ReadonlyMap<ShellPasswordImportAccount, number>>(new Map());
    public search = $state("");

    public readonly accounts = $derived.by(() => {
        const query = this.search.trim().toLocaleLowerCase();
        return this.preview.accounts.filter((account) =>
            [account.website, account.username, ...account.candidates.map((candidate) => candidate.name)].some(
                (label) => label?.toLocaleLowerCase().includes(query),
            ),
        );
    });
    public readonly conflicts = $derived.by(
        () => this.preview.accounts.filter((account) => account.requiresChoice).length,
    );
    public readonly rows = $derived([...this.selections.values()].filter((row) => row > 0));
    public readonly accepted = $derived.by(
        () =>
            this.preview.accounts.filter((account) =>
                account.candidates.some(
                    (candidate) => candidate.row === this.selection(account) && candidate.changesPassword,
                ),
            ).length,
    );
    public readonly skipped = $derived.by(() => this.preview.validRows - this.accepted);
    public readonly keep = PasswordImportModel.keep;
    public readonly skip = PasswordImportModel.skip;

    // #endregion

    // #region Constructors

    public constructor(
        public readonly id: string,
        public readonly preview: ShellPasswordImportPreview,
    ) {
        this.selections = new Map(
            preview.accounts.map((account) => [
                account,
                account.suggestedRow ?? (account.hasSavedPassword ? this.keep : this.skip),
            ]),
        );
    }

    // #endregion

    // #region Actions - Choices

    public selection(account: ShellPasswordImportAccount): number {
        return this.selections.get(account) ?? this.skip;
    }

    public select(account: ShellPasswordImportAccount, value: string): void {
        const selections = new Map(this.selections);
        selections.set(account, Number(value));
        this.selections = selections;
    }

    // #endregion
}
