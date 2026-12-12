import {
    AddCustomFilterList,
    CheckCustomFilterList,
    type CustomFilterListCheckVisitor,
    type CustomFilterListRejected,
    type CustomFilterListState,
    type Intent,
    RemoveCustomFilterList,
    SetCustomFilterList,
    SettingsLabel,
    TextFormat,
    visitCustomFilterListCheck,
} from "@ohm/contracts";
import { CoreRejection } from "@ohm/core-client";

import { KeyboardKey } from "../core/KeyboardKey";
import type { Session } from "../Session";

/**
 * The filter lists the person subscribes to by address, and the field that
 * adds another, as the Mac's BrowserCustomFilterListsSettingsSection presents
 * them (`SettingsSurface.customFilterLists`).
 */
export class CustomFilterListsModel implements CustomFilterListCheckVisitor<boolean> {
    // #region Static Variables

    private static readonly textFormat = TextFormat.shared;

    // #endregion

    // #region Variables

    private readonly session: Session;

    /** Example URL placeholder shown in the empty address input. */
    public readonly placeholder = "https://example.com/list.txt";

    /** Accessibility label for the custom filter list address input. */
    public readonly addressLabel = SettingsLabel.filterListAddress.text;

    /** Button title for subscribing to the entered address. */
    public readonly addTitle = SettingsLabel.addFilterList.text;

    /** Current address typed into the add-list input. */
    public address = $state("");

    /** Validation error shown beneath the input, or null when clear. */
    public addError = $state<string | null>(null);

    /** Subscribed custom filter lists in the order added. */
    public get lists(): readonly CustomFilterListState[] {
        return this.session.state.filterLists?.customLists ?? [];
    }

    /** Whether the current address input contains a non-blank string. */
    public get canAdd(): boolean {
        return this.address.trim().length > 0;
    }

    // #endregion

    // #region Constructors

    /** Creates the custom filter lists model for `session`. */
    public constructor(session: Session) {
        this.session = session;
    }

    // #endregion

    // #region Actions - Reading

    /** The status note shown under `state` when it is on and too large or failing, else null. */
    public noteFor(state: CustomFilterListState): string | null {
        if (state.list.isOn && state.isTooLarge) return SettingsLabel.filterListTooLarge.text;
        if (state.list.isOn && state.isFailing) return SettingsLabel.filterListUpdateFailed.text;
        return null;
    }

    /** Accessibility label and tooltip for removing `state`. */
    public removeLabel(state: CustomFilterListState): string {
        return CustomFilterListsModel.textFormat.format(SettingsLabel.removeFilterList.text, [state.title]);
    }

    // #endregion

    // #region Actions - Editing

    /** Updates the draft address typed in the input. */
    public setAddress(value: string): void {
        this.address = value;
    }

    /** Submits the address when the person presses Enter. */
    public onKeyDown(event: KeyboardEvent): void {
        if (KeyboardKey.enter.matches(event)) void this.add();
    }

    /** Validates and subscribes to the entered custom filter list address. */
    public async add(): Promise<void> {
        const url = this.address.trim();
        if (!url) return;
        const check = await this.session.core.query(CheckCustomFilterList({ url }));
        if (!visitCustomFilterListCheck(check, this)) return;
        try {
            await this.session.core.send(AddCustomFilterList({ id: crypto.randomUUID(), url }));
            this.address = "";
            this.addError = null;
        } catch (error: unknown) {
            if (!(error instanceof CoreRejection)) throw error;
            this.addError = SettingsLabel.enterHttpsAddress.text;
        }
    }

    /** Turns subscribed custom list `state` on or off. */
    public toggle(state: CustomFilterListState): void {
        this.send(SetCustomFilterList({ id: state.list.id, isOn: !state.list.isOn }));
    }

    /** Unsubscribes from custom list `state`. */
    public remove(state: CustomFilterListState): void {
        this.send(RemoveCustomFilterList({ id: state.list.id }));
    }

    public customFilterListReady(): boolean {
        return true;
    }

    public customFilterListRejected(rejected: CustomFilterListRejected): boolean {
        this.addError = rejected.message;
        return false;
    }

    private send(intent: Intent): void {
        void this.session.core.send(intent).catch((error: unknown) => {
            if (!(error instanceof CoreRejection)) throw error;
        });
    }

    // #endregion
}
