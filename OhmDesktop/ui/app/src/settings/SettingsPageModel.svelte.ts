import {
    type OperatingSystemFeature,
    type SettingsCommit,
    SettingsDestination,
    SettingsPageContent,
    type SettingsPageContentAnswer,
    SettingsSpaceTab,
    SettingsSpaceTabContent,
    type SpaceState,
} from "@ohm/contracts";

import { CoreAnswer } from "../core/CoreAnswer.svelte";
import { PreparedAnswer } from "../core/PreparedAnswer";
import type { Session } from "../Session";
import type { CoreMenuPresenter } from "../shell/ContextMenu/CoreMenuPresenter";
import type { MenuLayer } from "../shell/ContextMenu/MenuLayer.svelte";
import { ExtensionRegistry } from "./ExtensionRegistry";
import { LinkPreferencesAdoption } from "./LinkPreferencesAdoption.svelte";
import { SettingsCommits } from "./SettingsCommits";
import { SettingsControlViews } from "./SettingsControlViews";
import type { SettingsPageNavigator } from "./SettingsNavigation.svelte";
import { SettingsSurfaceViews } from "./SettingsSurfaceViews";

// #region Types

/** What the core is asked for a page: a destination's (`SettingsPageContent`) or a tab of a Space's page (`SettingsSpaceTabContent`). */
export type SettingsPageQuestion = SettingsPageContent | SettingsSpaceTabContent;

// #endregion

/**
 * One Settings page the core describes, as its `SettingsPageContent` answers
 * it for this window's workspace, or a tab of a Space's page as its
 * `SettingsSpaceTabContent` answers it for that Space: its groups and rows as
 * this device offers them now, which it asks again whenever the core
 * publishes a change the query declares, and what changing a row commits.
 * Settings asks the core for the page before it shows it (`prepare`), so the
 * page is whole from its first frame. It never decides which row shows or
 * what it says; the core does.
 */
export class SettingsPageModel {
    // #region Static Variables

    /** The pages the core describes; every other page of Settings is still drawn by hand. */
    private static readonly described: readonly SettingsDestination[] = [
        SettingsDestination.general,
        SettingsDestination.tabs,
        SettingsDestination.links,
        SettingsDestination.search,
        SettingsDestination.shortcuts,
        SettingsDestination.adBlocking,
        SettingsDestination.advanced,
        SettingsDestination.featureFlags,
        SettingsDestination.about,
        SettingsDestination.lookAndFeel,
        SettingsDestination.moreCustomization,
        SettingsDestination.privacy,
    ];

    /** The tabs of a Space's page the core describes; Appearance is still drawn by hand. */
    private static readonly describedTabs: readonly SettingsSpaceTab[] = [
        SettingsSpaceTab.browsing,
        SettingsSpaceTab.privacy,
        SettingsSpaceTab.extensions,
    ];

    /** The features an operating system offers only from a version of its own that Windows has: none of them. */
    private static readonly systemFeatures: readonly OperatingSystemFeature[] = [];

    // #endregion

    // #region Variables

    private readonly answer: CoreAnswer<SettingsPageQuestion>;
    private readonly links: LinkPreferencesAdoption;
    private readonly navigation: SettingsPageNavigator;

    /** What changing a row commits, and the question a confirmed commit asks. */
    public readonly commits: SettingsCommits;

    /** The window's menus, which a row's menu of options opens on. */
    public readonly menus: MenuLayer;

    /** The component each row's control is drawn with. */
    public readonly controls: SettingsControlViews;

    /** The component each row the platform draws by hand is drawn with. */
    public readonly surfaces: SettingsSurfaceViews;

    /** The page as the core answered it last, or null before its first answer. */
    public get content(): SettingsPageContentAnswer | null {
        return this.answer.current;
    }

    // #endregion

    // #region Constructors

    /**
     * The page `question` asks for, starting from `prepared`, the answer
     * Settings asked for before showing it, whose menus open on the window's
     * `menus` and whose surfaces draw for the Space `spaceOf` answers.
     */
    public constructor(
        session: Session,
        question: SettingsPageQuestion,
        menus: CoreMenuPresenter,
        navigation: SettingsPageNavigator,
        spaceOf: () => SpaceState,
        prepared: PreparedAnswer<SettingsPageQuestion> | null,
    ) {
        this.links = new LinkPreferencesAdoption(session);
        this.navigation = navigation;
        this.commits = new SettingsCommits(session);
        this.menus = menus.layer;
        this.surfaces = new SettingsSurfaceViews(this, session, menus, this.commits, spaceOf);
        this.controls = new SettingsControlViews(this);
        this.answer = new CoreAnswer(session, () => (this.links.isAdopted ? question : null), prepared);
    }

    // #endregion

    // #region Actions - Pages

    /** Whether the core describes `destination`'s page, which this object then holds. */
    public static describes(destination: SettingsDestination): boolean {
        return SettingsPageModel.described.includes(destination);
    }

    /** Whether the core describes `tab` of a Space's page, which this object then holds. */
    public static describesTab(tab: SettingsSpaceTab): boolean {
        return SettingsPageModel.describedTabs.includes(tab);
    }

    /** Asks the core what `question` asks, as Settings does before it shows the page; the link preferences are adopted. */
    public static async prepare(
        session: Session,
        question: SettingsPageQuestion,
    ): Promise<PreparedAnswer<SettingsPageQuestion>> {
        const answer = PreparedAnswer.ask(session.core, question);
        if ("tab" in question && question.tab === SettingsSpaceTab.extensions) {
            const space = session.core.state.space(session.workspaceId, question.spaceId);
            if (space) {
                const [prepared] = await Promise.all([answer, ExtensionRegistry.of(session).prepare(space)]);
                return prepared;
            }
        }
        return answer;
    }

    /** What the core is asked for `destination`'s page in this window's workspace. */
    public static destinationQuestion(session: Session, destination: SettingsDestination): SettingsPageContent {
        const systemFeatures = SettingsPageModel.systemFeatures;
        return SettingsPageContent({ destination, workspaceId: session.workspaceId, systemFeatures, windowId: null });
    }

    /** What the core is asked for `tab` of the page of the Space `spaceId` in this window's workspace. */
    public static spaceTabQuestion(session: Session, tab: SettingsSpaceTab, spaceId: string): SettingsSpaceTabContent {
        const systemFeatures = SettingsPageModel.systemFeatures;
        return SettingsSpaceTabContent({ tab, workspaceId: session.workspaceId, spaceId, systemFeatures });
    }

    /** Does what changing a row commits. */
    public commit(change: SettingsCommit): void {
        this.commits.commit(change);
    }

    /** Opens another page of Settings, as a navigation row leads to one. */
    public open(destination: SettingsDestination): void {
        this.navigation.showPage(destination);
    }

    /** Opens `tab` of the page of the Space `spaceId`, as a row of a Space leads to it. */
    public openSpace(spaceId: string, tab: SettingsSpaceTab): void {
        this.navigation.showSpace(spaceId, tab);
    }

    // #endregion
}
