import {
    BrowsingDataCategory,
    BrowsingDataClearing as ClearingQuestion,
    BrowsingDataRange,
    type Intent,
    SettingsClearingOutcome,
    SettingsLabel,
    type SpaceState,
} from "@ohm/contracts";
import { CoreRejection } from "@ohm/core-client";

import type { Session } from "../Session";
import type { MenuLayer } from "../shell/ContextMenu/MenuLayer.svelte";
import { WindowQuestions } from "../shell/questions/WindowQuestions.svelte";
import { SiteDataAnswers } from "../shell/SiteDataAnswers";
import { ClearingRangeLine } from "./ClearingRangeLine";
import { type SettingsRequest, SettingsRequestQuestion } from "./SettingsRequestQuestion";

/**
 * Clearing what a Space browsed (`SettingsSurface.clearBrowsingData`), as the
 * Mac's BrowserClearBrowsingDataSection does: the time range, chosen from a
 * menu on the window's menu layer, and the categories, chosen with switches;
 * Clear, which asks the core for its question and what confirming does
 * (`BrowsingDataClearing`) and asks it on the window's question sheet; and
 * how the last clearing went, which the core words (`SettingsClearingOutcome`)
 * and which goes once the choices change. Other Spaces, passwords,
 * extensions, downloads and permissions stay.
 */
export class BrowsingDataClearing implements SettingsRequest {
    // #region Static Variables

    /** How far under the button the range's menu opens, as a Settings row's menu does. */
    private static readonly gap = 4;

    // #endregion

    // #region Variables

    private readonly session: Session;
    private readonly layer: MenuLayer;
    private readonly spaceOf: () => SpaceState;
    private categories = $state.raw<ReadonlySet<BrowsingDataCategory>>(new Set(BrowsingDataCategory.all));
    private clearing = $state(false);
    private menuShown = $state(false);
    private outcomeShown = $state.raw<SettingsClearingOutcome | null>(null);

    /** The request Clear asked the core about last, which confirming it sends. */
    private asked = "";

    /** The time range to clear. */
    public range = $state.raw(BrowsingDataRange.lastHour);

    public readonly rangeTitle = SettingsLabel.timeRange.text;
    public readonly clearTitle = SettingsLabel.clearEllipsis.text;

    /** Every range, in the order the menu offers them. */
    public readonly ranges = BrowsingDataRange.all;

    /** Every category, in the Mac's order. */
    public readonly allCategories = BrowsingDataCategory.all;

    /** The categories chosen, in the Mac's order. */
    public readonly chosen = $derived(BrowsingDataCategory.all.filter((category) => this.categories.has(category)));

    /** Whether Clear can be pressed: something is chosen and no clearing runs. */
    public get canClear(): boolean {
        return this.chosen.length > 0 && !this.clearing;
    }

    /** Whether the range's menu shows. */
    public get isMenuOpen(): boolean {
        return this.menuShown;
    }

    /** Whether the line saying how the last clearing went shows: not before one, nor once the choices change. */
    public get showsOutcome(): boolean {
        return this.outcomeShown !== null;
    }

    /** How the last clearing went; before one, the words the line keeps its place with while hidden, as the Mac's does. */
    public get outcome(): SettingsClearingOutcome {
        return this.outcomeShown ?? SettingsClearingOutcome.cleared;
    }

    // #endregion

    // #region Constructors

    /** Clearing for the Space `spaceOf` answers, whose range menu opens on the window's `layer`. */
    public constructor(session: Session, layer: MenuLayer, spaceOf: () => SpaceState) {
        this.session = session;
        this.layer = layer;
        this.spaceOf = spaceOf;
    }

    // #endregion

    // #region Actions - Choosing

    /** Opens the menu of ranges below `button`, ending at its trailing edge, the chosen range checked. */
    public async presentRanges(button: HTMLElement): Promise<void> {
        const bounds = button.getBoundingClientRect();
        this.menuShown = true;
        try {
            await this.layer.present(
                { clientX: bounds.right, clientY: bounds.bottom + BrowsingDataClearing.gap, endsAtPoint: true },
                this.ranges.map((range) => new ClearingRangeLine(this, range)),
                this.ranges.indexOf(this.range),
            );
        } finally {
            this.menuShown = false;
        }
    }

    public chooseRange(range: BrowsingDataRange): void {
        this.range = range;
        this.outcomeShown = null;
    }

    /** Whether `category` is chosen. */
    public includes(category: BrowsingDataCategory): boolean {
        return this.categories.has(category);
    }

    /** Chooses `category`, or leaves it out. */
    public include(category: BrowsingDataCategory, on: boolean): void {
        const next = new Set(this.categories);
        if (on) next.add(category);
        else next.delete(category);
        this.categories = next;
        this.outcomeShown = null;
    }

    // #endregion

    // #region Actions - Clearing

    /** Asks the core what clearing the choices asks first, and asks it on the window's question sheet. */
    public async ask(): Promise<void> {
        const requestId = crypto.randomUUID();
        const question = ClearingQuestion({
            workspaceId: this.session.workspaceId,
            spaceId: this.spaceOf().id,
            requestId,
            range: this.range,
            categories: this.chosen,
        });
        const commit = await this.session.core.query(question).catch((error: unknown) => {
            if (error instanceof CoreRejection) return null;
            throw error;
        });
        if (!commit) return;
        this.asked = requestId;
        WindowQuestions.of(this.session)?.ask(new SettingsRequestQuestion(commit, this));
    }

    /** Sends the clearing the question confirmed, and says how it went once every engine has answered. */
    public send(intent: Intent): void {
        if (this.clearing) return;
        const requestId = this.asked;
        this.clearing = true;
        void this.session.core
            .send(intent)
            .then(
                () => new SiteDataAnswers(this.session.core).deletion(requestId),
                () => false,
            )
            .then((cleared) => {
                this.outcomeShown =
                    SettingsClearingOutcome.all.find((outcome) => outcome.isComplete === cleared) ?? null;
                this.clearing = false;
            });
    }

    // #endregion
}
