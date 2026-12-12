/**
 * One button of a question the sheet lays out from a list, as a button of
 * the Mac's alert: its title, the fuller name assistive technologies read
 * where it has one, whether it is the default, which Return presses and the
 * sheet draws in the accent, whether Escape presses it, whether it is drawn
 * as destructive, and what pressing it does, which each kind says for itself.
 */
export abstract class QuestionButton {
    // #region Variables

    public readonly title: string;
    public readonly accessibilityTitle: string | null;
    public readonly isDefault: boolean;
    public readonly answersEscape: boolean;
    public readonly isDestructive: boolean;

    // #endregion

    // #region Constructors

    protected constructor(
        title: string,
        accessibilityTitle: string | null,
        isDefault: boolean,
        answersEscape: boolean,
        isDestructive: boolean,
    ) {
        this.title = title;
        this.accessibilityTitle = accessibilityTitle;
        this.isDefault = isDefault;
        this.answersEscape = answersEscape;
        this.isDestructive = isDestructive;
    }

    // #endregion

    // #region Abstract Methods

    /** Does what the button says, once the sheet has begun to go. */
    public abstract press(): void;

    // #endregion
}
