import {
    type FilterList,
    type FilterListGroup,
    type FilterListState,
    SetFilterList,
    SettingsLabel,
} from "@ohm/contracts";
import { CoreRejection } from "@ohm/core-client";

import type { Session } from "../Session";

/**
 * The built-in filter lists by group, as the Mac's
 * BrowserFilterListsSettingsSection presents them.
 */
export class FilterListsModel {
    // #region Variables

    private readonly session: Session;

    /** Subtitle shown under an active list whose last update failed. */
    public readonly failureNote = SettingsLabel.filterListUpdateFailed.text;

    // #endregion

    // #region Constructors

    /** Creates the built-in filter lists model for `session`. */
    public constructor(session: Session) {
        this.session = session;
    }

    // #endregion

    // #region Actions - Reading

    /** The built-in filter lists belonging to `group`, in core order. */
    public statesIn(group: FilterListGroup): readonly FilterListState[] {
        return (this.session.state.filterLists?.lists ?? []).filter((state) => state.list.group === group);
    }

    /** The failure note under `state`, or undefined when it is off or healthy. */
    public noteFor(state: FilterListState): string | undefined {
        return state.isOn && state.isFailing ? this.failureNote : undefined;
    }

    // #endregion

    // #region Actions - Editing

    /** Turns built-in `list` on or off. */
    public toggle(list: FilterList, isOn: boolean): void {
        void this.session.core.send(SetFilterList({ list, isOn })).catch((error: unknown) => {
            if (!(error instanceof CoreRejection)) throw error;
        });
    }

    // #endregion
}
