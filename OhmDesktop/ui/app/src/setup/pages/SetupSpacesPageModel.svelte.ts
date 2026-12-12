import {
    AddSetupSpace,
    type Intent,
    type SetupDraft,
    type SetupDraftSpace,
    SetupLabel,
    SetupSpaceMenu,
    TextFormat,
} from "@ohm/contracts";

import type { Session } from "../../Session";
import type { CoreMenuPresenter } from "../../shell/ContextMenu/CoreMenuPresenter";
import { SetupRefusal } from "../SetupRefusal";
import type { SetupWindowModel } from "../SetupWindowModel.svelte";

/**
 * BrowserSetupSpacesPage: the Spaces Setup will make, each followed by its
 * Sub-Spaces and an Add Sub-Space, then New Space. A row opens its Space's
 * page; its menu, the core's (`SetupSpaceMenu`), moves a Space up or down,
 * or removes one Setup added.
 */
export class SetupSpacesPageModel {
    // #region Static Variables

    private static readonly textFormat = TextFormat.shared;

    // #endregion

    // #region Variables

    private readonly session: Session;
    private readonly menus: CoreMenuPresenter;
    private readonly walk: SetupWindowModel;
    /** Whether a Space is being added: one adds at a time, so each opens the Space it made. */
    private adding: boolean;

    /** Why the core refused the last change, until one goes through. */
    public error: string | null;

    /** The draft, as the core last published it, or null while there is none. */
    public readonly draft: SetupDraft | null;

    /** The Spaces that are no other's Sub-Space, in order. */
    public readonly primaries: readonly SetupDraftSpace[];

    // #endregion

    // #region Constructors

    /** The Spaces of `session`'s draft, whose menus `menus` opens and whose pages `walk` opens. */
    public constructor(session: Session, menus: CoreMenuPresenter, walk: SetupWindowModel) {
        this.session = session;
        this.menus = menus;
        this.walk = walk;
        this.adding = false;
        this.error = $state<string | null>(null);
        this.draft = $derived.by(() => (session.coreVersion, session.core.state.setupDraft));
        this.primaries = $derived(this.draft?.spaces.filter((space) => space.primaryId === null) ?? []);
    }

    // #endregion

    // #region Actions - Rows

    /** The Sub-Spaces of `primary`, in order. */
    public subSpacesOf(primary: SetupDraftSpace): readonly SetupDraftSpace[] {
        return this.draft?.spaces.filter((space) => space.primaryId === primary.spaceId) ?? [];
    }

    /** What assistive technologies call `space`'s row: its name, and that it is a Sub-Space when it is one. */
    public rowLabel(space: SetupDraftSpace, sub: boolean): string {
        return sub
            ? SetupSpacesPageModel.textFormat.format(SetupLabel.subSpaceRow.text, [space.shownName])
            : space.shownName;
    }

    /** What assistive technologies call the button that adds a Sub-Space to `primary`. */
    public addSubSpaceLabel(primary: SetupDraftSpace): string {
        return SetupSpacesPageModel.textFormat.format(SetupLabel.addSubSpaceTo.text, [primary.shownName]);
    }

    /** Opens `space`'s page. */
    public open(space: SetupDraftSpace): void {
        this.walk.openSpace(space.spaceId);
    }

    /** Opens the core's menu for `space` where the person asked for it. */
    public openMenu(event: MouseEvent, space: SetupDraftSpace): void {
        this.menus.openAt(event, SetupSpaceMenu({ workspaceId: this.session.workspaceId, spaceId: space.spaceId }));
    }

    // #endregion

    // #region Actions - Adding

    /**
     * Adds a Space, or a Sub-Space to the Space `fromSpaceId`, and opens its
     * page, as the Mac's does. One adds at a time, so each opens the Space it made.
     */
    public async add(fromSpaceId: string | null): Promise<void> {
        if (this.adding) return;
        this.adding = true;
        try {
            const before = new Set(this.draft?.spaces.map((space) => space.spaceId));
            if (!(await this.run(AddSetupSpace({ fromSpaceId })))) return;
            const added = this.session.core.state.setupDraft?.spaces.find((space) => !before.has(space.spaceId));
            if (added) this.walk.openSpace(added.spaceId);
        } finally {
            this.adding = false;
        }
    }

    /** Sends `intent`, answering whether the core took it, and keeps why it did not. */
    private async run(intent: Intent): Promise<boolean> {
        try {
            await this.session.core.send(intent);
            this.error = null;
            return true;
        } catch (failure) {
            this.error = SetupRefusal.of(failure).message;
            return false;
        }
    }

    // #endregion
}
