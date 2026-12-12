import { untrack } from "svelte";

import {
    CreateSpace,
    MenuLabel,
    ReorderSpaces,
    SettingsDestination,
    SettingsLabel,
    SetupLabel,
    SidebarLabel,
    type SpaceState,
    UpdateLabel,
} from "@ohm/contracts";

import type { Session, SessionCatalogs } from "../Session";
import type { CoreMenuPresenter } from "../shell/ContextMenu/CoreMenuPresenter";
import { SettingsScrollPosition } from "./controls/SettingsScrollPosition";
import { SettingsEngineCredit } from "./SettingsEngineCredit.svelte";
import { SettingsGlyphTint } from "./SettingsGlyphTint";
import { SettingsIntent } from "./SettingsIntent";
import { SettingsNavigation } from "./SettingsNavigation.svelte";
import { SettingsPageModel, type SettingsPageQuestion } from "./SettingsPageModel.svelte";
import { SettingsSearch } from "./SettingsSearch";
import { SettingsTabMemory, type SettingsTabState } from "./SettingsTabMemory";
import { WindowSettings } from "./WindowSettings";

// #region Types

/** The Settings tab, its window, and the Spaces the window keeps. */
export interface SettingsViewSource {
    readonly session: Session;
    readonly menus: CoreMenuPresenter;
    readonly tabId: string;
    readonly spaces: readonly SpaceState[];
    readonly shownSpace: SpaceState;
    readonly acceptsPasswordActions: boolean;
}

// #endregion

/** The Mac's BrowserSettingsView: the current page, sidebar search, and Space arrangement in one Settings tab. */
export class SettingsViewModel {
    // #region Variables

    /** The state supplied by the window that draws this Settings tab. */
    public readonly source: SettingsViewSource;

    /** This window's remembered Settings tabs. */
    private readonly memory: SettingsTabMemory;

    /** The place and scroll positions remembered for the tab. */
    private readonly kept: SettingsTabState;

    /** The Settings catalog held since the window opened. */
    private readonly destinations: SessionCatalogs["settings"];

    /** The Settings tab's prepared navigation. */
    public readonly navigation: SettingsNavigation;

    /** The engine build credited below the app build. */
    public readonly credit: SettingsEngineCredit;

    /** The text in the sidebar search field. */
    public search = $state("");

    /** Whether the buttons to reorder Spaces are showing. */
    public arranging = $state(false);

    /** The current sidebar filter. */
    private readonly query = $derived(new SettingsSearch(this.search));

    /** The catalog pages shown above the Spaces. */
    public readonly leading = $derived.by(() =>
        this.destinations.leading(this.query).filter((destination) => this.offers(destination)),
    );

    /** The catalog pages shown below the Spaces. */
    public readonly trailing = $derived.by(() => this.destinations.trailing(this.query));

    /** The Spaces whose name the search finds. */
    public readonly listedSpaces = $derived.by(() =>
        this.source.spaces.filter((space) => this.query.findsSpace(space.settings.name)),
    );

    /** Whether the sidebar offers commands that change the list. */
    public readonly offersSpaceActions = $derived(this.query.isEmpty);

    /** Whether the Space rows show reorder controls. */
    public readonly showsOrder = $derived(this.arranging && this.offersSpaceActions);

    /** A top-level Settings page or subpage currently shown. */
    public readonly destination = $derived.by(() => {
        const selection = this.navigation.selection;
        return "destination" in selection ? selection.destination : null;
    });

    /** The development session draws the redacted Autofill surface supplied by its native host. */
    public readonly showsPasswords = $derived.by(
        () =>
            this.destination === SettingsDestination.passwords &&
            this.source.session.shell?.supportsPasswordManagement === true,
    );

    /** The Space whose own Settings page is selected, if it is still present. */
    public readonly selectedSpace = $derived.by(() => {
        const selection = this.navigation.selection;
        return "spaceId" in selection ? this.source.spaces.find((space) => space.id === selection.spaceId) : undefined;
    });

    /** The remembered scroll on the selected catalog page. */
    public readonly pageScroll: ReturnType<typeof SettingsScrollPosition.binding> | undefined = $derived.by(() =>
        this.destination ? SettingsScrollPosition.binding(this.kept.scrolls, this.destination.name) : undefined,
    );

    /** The query for the catalog page currently shown. */
    public readonly question: SettingsPageQuestion | null = $derived.by(() =>
        this.destination && this.destination !== SettingsDestination.passwords
            ? SettingsPageModel.destinationQuestion(this.source.session, this.destination)
            : null,
    );

    /** Labels shared with the core's Settings surfaces. */
    public readonly labels = SettingsLabel;

    /** The accessible title of the sidebar. */
    public readonly settingsTitle = MenuLabel.settings.text;

    /** The heading above the list of Spaces. */
    public readonly spacesTitle = SidebarLabel.spaces.text;

    /** The app's build version as printed below its name. */
    public get version(): string {
        return UpdateLabel.version.text.replace("%@", () => this.source.session.buildVersion);
    }

    /** Position and identity for each Space page's scroll. */
    public get scrolls(): Map<string, number> {
        return this.kept.scrolls;
    }

    /** The Space tabs the core offers. */
    public get tabs(): SessionCatalogs["settings"]["spaceTabs"] {
        return this.destinations.spaceTabs;
    }

    /** The accessible name of the Space arrangement toggle. */
    public get arrangeLabel(): string {
        return (this.arranging ? SettingsLabel.doneArrangingSpaces : SettingsLabel.arrangeSpaces).text;
    }

    /** The symbol of the Space arrangement toggle. */
    public get arrangeSymbol(): string {
        return this.arranging ? "checkmark" : "pencil";
    }

    // #endregion

    // #region Constructors

    /** Creates navigation over the current tab's remembered place and follows tab lifetime. */
    public constructor(source: SettingsViewSource) {
        this.source = source;
        this.memory = SettingsTabMemory.shared;
        this.kept = this.memory.place(source.tabId);
        this.destinations = source.session.presentedCatalogs.settings;
        this.navigation = new SettingsNavigation(source.session, source.tabId, this.kept);
        this.credit = new SettingsEngineCredit(navigator);
        $effect(() => this.memory.markResident(this.source.tabId));
        $effect(() => this.memory.forgetClosed(this.source.spaces));
        $effect(() => this.leaveMissingSpace());
    }

    // #endregion

    // #region Actions - Sidebar navigation

    /** Autofill also needs the native vault in this window. */
    private offers(destination: SettingsDestination): boolean {
        return (
            destination !== SettingsDestination.passwords ||
            this.source.session.shell?.supportsPasswordManagement === true
        );
    }

    /** Whether the sidebar row represents the current catalog page or its parent. */
    public selectsPage(destination: SettingsDestination): boolean {
        return this.destination === destination || this.destination?.parent === destination;
    }

    /** The colour of a page's sidebar symbol in the window's appearance. */
    public tint(destination: SettingsDestination): string {
        return SettingsGlyphTint.of(destination.color, this.source.session.appearance.readsDark);
    }

    /** Returns the sidebar search to the full catalog. */
    public clearSearch(): void {
        this.search = "";
    }

    /** The accessible title for a subpage's back button. */
    public backLabel(parent: SettingsDestination): string {
        return SettingsLabel.backToPage.text.replace("%@", () => parent.title);
    }

    /** Opens a Space on the tab last used in this Settings tab. */
    public showSpace(spaceId: string): void {
        this.navigation.showSpace(spaceId, this.navigation.spaceTab);
    }

    /** Returns to General when the selected Space closes. */
    private leaveMissingSpace(): void {
        if ("spaceId" in this.navigation.selection && !this.selectedSpace)
            untrack(() => this.navigation.showPage(SettingsDestination.general));
    }

    // #endregion

    // #region Actions - Spaces

    /** The name shown in a Space's sidebar row. */
    public spaceName(space: SpaceState): string {
        return space.settings.name || SetupLabel.untitledSpace.text;
    }

    /** Whether the row is indented as a Sub-Space. */
    public isSubSpace(space: SpaceState): boolean {
        const primaryId = space.membership?.primaryId;
        return Boolean(primaryId && primaryId !== space.id);
    }

    /** Starts or finishes arranging Spaces. */
    public toggleArrangement(): void {
        this.arranging = !this.arranging;
    }

    /** Adds a Space and opens its Appearance page if the core grants it. */
    public async addSpace(): Promise<void> {
        const session = this.source.session;
        const spaceId = crypto.randomUUID();
        try {
            await session.core.send(
                CreateSpace({ workspaceId: session.workspaceId, windowId: session.windowId, spaceId }),
            );
            WindowSettings.of(session)?.openSpaceAppearance(spaceId);
        } catch {
            /* The core can refuse a Space in this window. */
        }
    }

    /** Names the action that moves the Space one position earlier. */
    public moveUpLabel(space: SpaceState): string {
        return SettingsLabel.moveSpaceUp.text.replace("%@", () => space.settings.name);
    }

    /** Names the action that moves the Space one position later. */
    public moveDownLabel(space: SpaceState): string {
        return SettingsLabel.moveSpaceDown.text.replace("%@", () => space.settings.name);
    }

    /** Whether the Space can move one position in the given direction. */
    public canMoveSpace(spaceId: string, step: number): boolean {
        return this.movedOrder(spaceId, step) !== null;
    }

    /** Sends the order that moves a Space or its group, where that move can be made. */
    public moveSpace(spaceId: string, step: number): void {
        const order = this.movedOrder(spaceId, step);
        const session = this.source.session;
        if (order)
            new SettingsIntent(session).send(ReorderSpaces({ workspaceId: session.workspaceId, spaceIds: order }));
    }

    /** Moves a group among groups or a Sub-Space within its group, as BrowserSpaceOrderActions does. */
    private movedOrder(spaceId: string, step: number): string[] | null {
        const groups: string[][] = [];
        for (const candidate of this.source.spaces) {
            const primaryId = candidate.membership?.primaryId;
            const group =
                primaryId && primaryId !== candidate.id
                    ? groups.find((members) => members[0] === primaryId)
                    : undefined;
            if (group) group.push(candidate.id);
            else groups.push([candidate.id]);
        }
        const group = groups.findIndex((members) => members.includes(spaceId));
        if (group < 0) return null;
        const member = groups[group].indexOf(spaceId);
        if (member > 0) {
            const target = member + step;
            if (target <= 0 || target >= groups[group].length) return null;
            [groups[group][member], groups[group][target]] = [groups[group][target], groups[group][member]];
        } else {
            const target = group + step;
            if (target < 0 || target >= groups.length) return null;
            [groups[group], groups[target]] = [groups[target], groups[group]];
        }
        return groups.flat();
    }

    // #endregion
}
