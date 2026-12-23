import {
    type ContentBlockKind,
    type FilterKindState,
    type FilterList,
    FilterListGroup,
    type FilterListState,
    type Intent,
    SetContentBlocking,
    SetFilterKind,
    SetFilterList,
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

    /** What each kind's switch shows. */
    public get kinds(): readonly FilterKindState[] {
        return this.session.state.filterLists?.kinds ?? [];
    }

    /** The groups that hold a built-in list, in the core's order. */
    public get groups(): readonly FilterListGroup[] {
        return FilterListGroup.all.filter((group) => this.statesIn(group).length > 0);
    }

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

    /** What the settings say under `state`, or undefined when it is off or current. */
    public noteFor(state: FilterListState): string | undefined {
        return state.isOn ? (state.health.note ?? undefined) : undefined;
    }

    // #endregion

    // #region Actions - Editing

    /** Turns blocking on or off everywhere. */
    public setBlocking(isOn: boolean): void {
        this.send(SetContentBlocking({ isOn }));
    }

    /** Turns what `kind`'s switch covers on or off. */
    public toggleKind(kind: ContentBlockKind, isOn: boolean): void {
        this.send(SetFilterKind({ kind, isOn }));
    }

    /** Turns built-in `list` on or off. */
    public toggle(list: FilterList, isOn: boolean): void {
        this.send(SetFilterList({ list, isOn }));
    }

    private send(intent: Intent): void {
        void this.session.core.send(intent).catch((error: unknown) => {
            if (!(error instanceof CoreRejection)) throw error;
        });
    }

    // #endregion
}
