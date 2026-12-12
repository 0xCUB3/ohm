import { SetupLabel, type SpaceCustomization, SpaceIconStyle } from "@ohm/contracts";

import type { Session } from "../../Session";
import type { EditedFill } from "../../settings/SpaceAppearance/EditedFill";
import { SetupLookEditor } from "../../settings/SpaceAppearance/SetupLookEditor.svelte";
import { SetupSpaceDraft } from "../SetupSpaceDraft.svelte";

// #region Types

/** What a Space's page is given: the session, the Space it edits, and the heading it shows in place of the name. */
export interface SetupSpacePageProps {
    readonly session: Session;
    readonly spaceId: string | null;
    readonly title: string | null;
}

/** The color well whose popover shows, where it stands, and the key that remakes the popover for another. */
export interface ShownWell {
    readonly fill: EditedFill;
    readonly anchor: DOMRect;
    readonly element: HTMLElement;
    readonly key: string;
}

// #endregion

/**
 * BrowserSetupSpacePage: a draft Space's name, its two colors and the
 * palettes, and its icon. Your Space edits the first Space; a Space's own
 * page under Spaces edits that one, titled with its name as it is typed.
 * Make it during the page's initialization.
 */
export class SetupSpacePageModel {
    // #region Variables

    private readonly props: SetupSpacePageProps;

    /** The draft Space the page edits. */
    public readonly draft: SetupSpaceDraft;

    /** The draft's look, which the wells, palettes and icon picker edit. */
    public readonly editor: SetupLookEditor;

    /** Hands what a color popover holds back to its well at once, before the popover goes. */
    public readonly flush: { current: (() => void) | null };

    /** The well whose color popover shows, or null. */
    public well: ShownWell | null;

    /** The customization the page edits, or null when its Space has gone and it has nothing to edit. */
    public get editing(): SpaceCustomization | null {
        return this.draft.space ? this.draft.customization : null;
    }

    /** The page's heading: the one it was given, or the name as it is typed, or the Mac's word for no name. */
    public get heading(): string {
        return this.props.title ?? (this.draft.customization?.name.trim() || SetupLabel.untitledSpace.text);
    }

    /** The shown well, as the one-or-none list the page keys its popover by. */
    public get shownWells(): readonly ShownWell[] {
        return this.well ? [this.well] : [];
    }

    // #endregion

    // #region Constructors

    /** Edits the draft Space `props` names. */
    public constructor(props: SetupSpacePageProps) {
        this.props = props;
        this.draft = new SetupSpaceDraft(props);
        this.editor = new SetupLookEditor(props.session, this.draft);
        this.flush = { current: null };
        this.well = $state.raw<ShownWell | null>(null);
    }

    // #endregion

    // #region Actions - Editing

    /** Names the Space `name`, as it is typed. */
    public rename(name: string): void {
        this.draft.customize((current) => ({ ...current, name }));
    }

    /** Gives the Space `symbol` for its icon: a symbol and the icon style it needs go in one change, which the core takes whole. */
    public wear(symbol: string): void {
        this.draft.customize((current) => ({
            ...current,
            symbol,
            branding:
                current.branding.iconStyle === SpaceIconStyle.simpleSymbol
                    ? current.branding
                    : {
                          ...current.branding,
                          iconStyle: SpaceIconStyle.simpleSymbol,
                          hasCustomAppearance: true,
                      },
        }));
    }

    // #endregion

    // #region Actions - Wells

    /** Opens the color popover of `fill`'s well at `element`, or closes it when that well's already shows. */
    public toggle(fill: EditedFill, element: HTMLElement): void {
        if (this.well?.element === element) {
            this.closeWell();
            return;
        }
        if (this.well) this.closeWell();
        const anchor = element.getBoundingClientRect();
        this.well = { fill, anchor, element, key: `${fill.title}-${anchor.x}-${anchor.y}` };
    }

    /** Closes the color popover, handing its well what it holds first. */
    public closeWell(): void {
        this.flush.current?.();
        this.well = null;
    }

    // #endregion
}
