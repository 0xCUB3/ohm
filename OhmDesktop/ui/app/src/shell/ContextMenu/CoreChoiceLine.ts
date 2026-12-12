import type { MenuChoice } from "@ohm/contracts";

import type { CoreMenuPresenter, MenuChoiceScope } from "./CoreMenuPresenter";
import { MenuLine } from "./MenuLine";
import type { MenuView } from "./MenuView";

/**
 * A row of a menu the core answered that the person can choose: choosing it
 * hands its choice back to the presenter that asked, which tells the core.
 * What the choice does is the core's to know.
 */
export class CoreChoiceLine extends MenuLine {
    // #region Variables

    private readonly presenter: CoreMenuPresenter;
    private readonly choice: MenuChoice;

    /** The context that must still be current when this row is chosen. */
    private readonly scope: MenuChoiceScope | undefined;

    // #endregion

    // #region Constructors

    public constructor(
        view: MenuView,
        title: string,
        isEnabled: boolean,
        showsCheck: boolean,
        presenter: CoreMenuPresenter,
        choice: MenuChoice,
        scope?: MenuChoiceScope,
    ) {
        super(view, title, isEnabled, showsCheck);
        this.presenter = presenter;
        this.choice = choice;
        this.scope = scope;
    }

    // #endregion

    // #region Actions - Choosing

    public perform(): void {
        if (this.scope && !this.scope.isCurrent) return;
        this.presenter.choose(this.choice);
        this.scope?.didChoose?.(this.choice);
    }

    // #endregion
}
