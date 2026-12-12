import {
    FilterListGroup,
    SettingsSurface,
    type SettingsSurfaceVisitor,
    type SpaceState,
    visitSettingsSurface,
} from "@ohm/contracts";

import type { Session } from "../Session";
import type { CoreMenuPresenter } from "../shell/ContextMenu/CoreMenuPresenter";
import { ReleasePages } from "../updates/ReleasePages";
import { AddressBarPlacementCards } from "./AddressBarPlacementCards";
import { AppearanceAccent } from "./AppearanceAccent";
import AppearanceAccentSurface from "./AppearanceAccentSurface.svelte";
import AppearanceCardsSurface from "./AppearanceCardsSurface.svelte";
import AppIdentitySurface from "./AppIdentitySurface.svelte";
import BlockingSitesSurface from "./BlockingSitesSurface.svelte";
import ClearBrowsingDataSurface from "./ClearBrowsingDataSurface.svelte";
import CustomFilterListsSurface from "./CustomFilterListsSurface.svelte";
import CustomFiltersSurface from "./CustomFiltersSurface.svelte";
import { DataPortabilityModel } from "./DataPortabilityModel.svelte";
import DataPortabilitySurface from "./DataPortabilitySurface.svelte";
import { DefaultBrowserCheck } from "./DefaultBrowserCheck.svelte";
import { DefaultBrowserFootnote } from "./DefaultBrowserFootnote";
import DefaultBrowserSurface from "./DefaultBrowserSurface.svelte";
import DownloadLocationSurface from "./DownloadLocationSurface.svelte";
import EngineFeatureFlagsSurface from "./EngineFeatureFlagsSurface.svelte";
import ExtensionsTab from "./ExtensionsTab.svelte";
import FilterListGroupSurface from "./FilterListGroupSurface.svelte";
import { FilterListsModel } from "./FilterListsModel";
import FilterListUpdatesSurface from "./FilterListUpdatesSurface.svelte";
import { LinkRoutes } from "./LinkRoutes";
import LinkRoutesSurface from "./LinkRoutesSurface.svelte";
import { LookAndFeelPreview } from "./LookAndFeelPreview.svelte";
import LookAndFeelPreviewSurface from "./LookAndFeelPreviewSurface.svelte";
import { PaletteSections } from "./PaletteSections";
import PaletteSectionsSurface from "./PaletteSectionsSurface.svelte";
import ReleaseNotesSurface from "./ReleaseNotesSurface.svelte";
import { SavedSitePermissions } from "./SavedSitePermissions.svelte";
import SavedSitePermissionsSurface from "./SavedSitePermissionsSurface.svelte";
import { SearchProviderList } from "./SearchProviderList.svelte";
import SearchProvidersSurface from "./SearchProvidersSurface.svelte";
import type { SettingsCommits } from "./SettingsCommits";
import { SettingsControlView } from "./SettingsControlView";
import type { SettingsPageModel } from "./SettingsPageModel.svelte";
import ShortcutsSurface from "./ShortcutsSurface.svelte";
import { SoftwareUpdatesFootnote } from "./SoftwareUpdatesFootnote";
import SoftwareUpdatesSurface from "./SoftwareUpdatesSurface.svelte";
import { SpaceDownloadFolder } from "./SpaceDownloadFolder";
import { SpaceIconDisplayCards } from "./SpaceIconDisplayCards";
import SpaceLockSurface from "./SpaceLockSurface.svelte";
import { SpaceLockSwitch } from "./SpaceLockSwitch.svelte";
import WebsiteDataSurface from "./WebsiteDataSurface.svelte";

/**
 * Chooses the component that draws each row the core leaves to the platform
 * (`SettingsSurface`) through the core's `SettingsSurfaceVisitor`: what
 * Windows draws for it, or, for a surface the core never offers Windows, a
 * clear failure, since arriving means a rule changed underneath the page. It
 * keeps what a surface reads while its page shows, such as the default
 * browser check, the link routes, the palette's sections, built-in filter
 * lists, Appearance's cards and accent, and a Space's lock, saved site
 * choices and download folder.
 */
export class SettingsSurfaceViews implements SettingsSurfaceVisitor<SettingsControlView> {
    // #region Variables

    private readonly page: SettingsPageModel;
    private readonly session: Session;
    private readonly menus: CoreMenuPresenter;
    private readonly commits: SettingsCommits;
    private readonly spaceOf: () => SpaceState;
    private readonly defaultBrowserCheck: DefaultBrowserCheck;
    private readonly routes: LinkRoutes;
    private readonly paletteSectionList: PaletteSections;
    private readonly filterLists: FilterListsModel;
    private readonly addressBarCards: AddressBarPlacementCards;
    private readonly spaceIconCards: SpaceIconDisplayCards;
    private readonly accent: AppearanceAccent;
    private readonly lock: SpaceLockSwitch;
    private readonly permissions: SavedSitePermissions;
    private readonly downloadFolder: SpaceDownloadFolder;
    private readonly searchProviderList: SearchProviderList;
    private readonly lookAndFeel: LookAndFeelPreview;
    private readonly files: DataPortabilityModel;
    private readonly releasePages: ReleasePages;

    // #endregion

    // #region Constructors

    /** The surfaces of `page`, whose rows drawn by hand keep its frame and commit through it. */
    public constructor(
        page: SettingsPageModel,
        session: Session,
        menus: CoreMenuPresenter,
        commits: SettingsCommits,
        spaceOf: () => SpaceState,
    ) {
        this.page = page;
        this.session = session;
        this.menus = menus;
        this.commits = commits;
        this.spaceOf = spaceOf;
        this.defaultBrowserCheck = DefaultBrowserCheck.of(session);
        this.routes = new LinkRoutes(session);
        this.paletteSectionList = new PaletteSections(session);
        this.filterLists = new FilterListsModel(session);
        this.addressBarCards = new AddressBarPlacementCards(session);
        this.spaceIconCards = new SpaceIconDisplayCards(session);
        this.accent = new AppearanceAccent(session, spaceOf);
        this.lock = new SpaceLockSwitch(session, menus, spaceOf);
        this.permissions = new SavedSitePermissions(session, menus, spaceOf);
        this.downloadFolder = new SpaceDownloadFolder(session, spaceOf);
        this.searchProviderList = new SearchProviderList(session);
        this.lookAndFeel = new LookAndFeelPreview(session, spaceOf);
        this.files = new DataPortabilityModel(session);
        this.releasePages = new ReleasePages(session);
    }

    // #endregion

    // #region Actions - Surfaces

    /** The component that draws `surface`'s row, with its props. */
    public of(surface: SettingsSurface): SettingsControlView {
        return visitSettingsSurface(surface, this);
    }

    public defaultBrowser(): SettingsControlView {
        const check = this.defaultBrowserCheck;
        return SettingsControlView.row(DefaultBrowserSurface, { check }, new DefaultBrowserFootnote(check));
    }

    public translationLanguages(): SettingsControlView {
        return this.neverOffered(SettingsSurface.translationLanguages);
    }

    public pictureInPicturePreview(): SettingsControlView {
        return this.neverOffered(SettingsSurface.pictureInPicturePreview);
    }

    public tabTidying(): SettingsControlView {
        return this.neverOffered(SettingsSurface.tabTidying);
    }

    public sidebarWidgets(): SettingsControlView {
        return this.neverOffered(SettingsSurface.sidebarWidgets);
    }

    public linkRoutes(): SettingsControlView {
        return SettingsControlView.row(LinkRoutesSurface, { routes: this.routes });
    }

    public appIdentity(): SettingsControlView {
        return SettingsControlView.row(AppIdentitySurface, { version: this.session.buildVersion });
    }

    public softwareUpdates(): SettingsControlView {
        return SettingsControlView.row(
            SoftwareUpdatesSurface,
            { releasePages: this.releasePages },
            new SoftwareUpdatesFootnote(),
        );
    }

    public releaseNotes(): SettingsControlView {
        return SettingsControlView.row(ReleaseNotesSurface, { releasePages: this.releasePages });
    }

    public dataPortability(): SettingsControlView {
        return SettingsControlView.row(DataPortabilitySurface, { files: this.files });
    }

    public paletteSections(): SettingsControlView {
        return SettingsControlView.row(PaletteSectionsSurface, { sections: this.paletteSectionList });
    }

    public searchProviders(): SettingsControlView {
        return SettingsControlView.unframed(SearchProvidersSurface, { providers: this.searchProviderList });
    }

    public adsAndTrackersFilterLists(): SettingsControlView {
        return SettingsControlView.row(FilterListGroupSurface, {
            lists: this.filterLists,
            group: FilterListGroup.ads,
        });
    }

    public regionalFilterLists(): SettingsControlView {
        return SettingsControlView.row(FilterListGroupSurface, {
            lists: this.filterLists,
            group: FilterListGroup.regional,
        });
    }

    public annoyancesFilterLists(): SettingsControlView {
        return SettingsControlView.row(FilterListGroupSurface, {
            lists: this.filterLists,
            group: FilterListGroup.annoyances,
        });
    }

    public filterListUpdates(): SettingsControlView {
        return SettingsControlView.row(FilterListUpdatesSurface, { session: this.session });
    }

    public customFilterLists(): SettingsControlView {
        return SettingsControlView.row(CustomFilterListsSurface, { session: this.session });
    }

    public customFilters(): SettingsControlView {
        return SettingsControlView.row(CustomFiltersSurface, { session: this.session });
    }

    public blockingSites(): SettingsControlView {
        return SettingsControlView.row(BlockingSitesSurface, { session: this.session });
    }

    public shortcuts(): SettingsControlView {
        return SettingsControlView.unframed(ShortcutsSurface, {
            session: this.session,
            menus: this.menus,
            commits: this.commits,
        });
    }

    public engineFeatureFlags(): SettingsControlView {
        return SettingsControlView.unframed(EngineFeatureFlagsSurface, {
            session: this.session,
            spaceOf: this.spaceOf,
        });
    }

    public lookAndFeelPreview(): SettingsControlView {
        return SettingsControlView.unframed(LookAndFeelPreviewSurface, { preview: this.lookAndFeel });
    }

    public addressBarPlacement(): SettingsControlView {
        return SettingsControlView.row(AppearanceCardsSurface, { cards: this.addressBarCards });
    }

    public spaceIconDisplay(): SettingsControlView {
        return SettingsControlView.row(AppearanceCardsSurface, { cards: this.spaceIconCards });
    }

    public appearanceAccent(): SettingsControlView {
        return SettingsControlView.row(AppearanceAccentSurface, { page: this.page, accent: this.accent });
    }

    public appIcon(): SettingsControlView {
        return this.neverOffered(SettingsSurface.appIcon);
    }

    public downloadLocation(): SettingsControlView {
        return SettingsControlView.row(DownloadLocationSurface, { location: this.downloadFolder });
    }

    public spaceLock(): SettingsControlView {
        return SettingsControlView.row(SpaceLockSurface, { lock: this.lock });
    }

    public systemPermissions(): SettingsControlView {
        return this.neverOffered(SettingsSurface.systemPermissions);
    }

    public chosenSpacePrivacy(): SettingsControlView {
        return this.neverOffered(SettingsSurface.chosenSpacePrivacy);
    }

    /** The live registry for the Space whose Extensions tab was prepared. */
    public spaceExtensions(): SettingsControlView {
        return SettingsControlView.unframed(ExtensionsTab, { session: this.session, space: this.spaceOf() });
    }

    public savedSitePermissions(): SettingsControlView {
        return SettingsControlView.row(SavedSitePermissionsSurface, { permissions: this.permissions });
    }

    public websiteData(): SettingsControlView {
        return SettingsControlView.row(WebsiteDataSurface, {
            session: this.session,
            menus: this.menus,
            spaceOf: this.spaceOf,
        });
    }

    public clearBrowsingData(): SettingsControlView {
        return SettingsControlView.row(ClearBrowsingDataSurface, {
            session: this.session,
            layer: this.menus.layer,
            spaceOf: this.spaceOf,
        });
    }

    /** A surface the core never offers Windows, which arriving means a rule changed underneath the page. */
    private neverOffered(surface: SettingsSurface): never {
        throw new Error(
            `The core never offers the ${surface.name} Settings row on Windows, yet a page asked to draw it.`,
        );
    }

    // #endregion
}
