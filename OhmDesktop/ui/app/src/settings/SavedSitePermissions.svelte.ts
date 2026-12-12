import {
    AdoptSitePermissions,
    SettingsLabel,
    SitePermissionRecordMenu,
    type SitePermissionRecordState,
    type SpaceState,
    TextFormat,
} from "@ohm/contracts";

import type { Session } from "../Session";
import type { CoreMenuPresenter } from "../shell/ContextMenu/CoreMenuPresenter";

/**
 * The choices a Space saved for sites (`SettingsSurface.savedSitePermissions`),
 * as the Mac's BrowserSavedSitePermissionSection lists them: each record with
 * what it covers, in the core's words, and the core's menu that allows,
 * blocks or forgets it, or that the Space saved none. The records reach the
 * read model once a window asks the core to publish them, which the first
 * page of Settings does.
 */
export class SavedSitePermissions {
    // #region Static Variables

    private static readonly textFormat = TextFormat.shared;

    /** Whether a window of this session asked the core to publish the saved choices, which it then keeps doing. */
    private static asked = false;

    // #endregion

    // #region Variables

    private readonly session: Session;
    private readonly menus: CoreMenuPresenter;
    private readonly spaceOf: () => SpaceState;

    /** What shows where the Space saved no choice. */
    public readonly emptyNotice = SettingsLabel.noSavedPermissions.text;

    /** The choices the Space saved, as the core publishes them, in the core's order. */
    public get records(): readonly SitePermissionRecordState[] {
        return this.session.state.sitePermissions.get(this.spaceOf().id) ?? [];
    }

    // #endregion

    // #region Constructors

    /** The saved choices of the Space `spaceOf` answers, whose menus open on the window's `menus`. */
    public constructor(session: Session, menus: CoreMenuPresenter, spaceOf: () => SpaceState) {
        this.session = session;
        this.menus = menus;
        this.spaceOf = spaceOf;
        this.adopt();
    }

    // #endregion

    // #region Actions - Records

    /** What `record` covers: its capability, and the one way of it the record names, where it names one. */
    public coverage(record: SitePermissionRecordState): string {
        return record.detail
            ? SavedSitePermissions.textFormat.format(SettingsLabel.permissionWithDetail.text, [
                  record.permission.title,
                  record.detail,
              ])
            : record.permission.title;
    }

    /** The accessible name of `record`'s menu, naming what it covers and the site. */
    public menuName(record: SitePermissionRecordState): string {
        return SavedSitePermissions.textFormat.format(SettingsLabel.permissionForSite.text, [
            this.coverage(record),
            record.siteName,
        ]);
    }

    /** Opens the core's menu of `record` below `button`. */
    public openMenu(record: SitePermissionRecordState, button: HTMLElement): void {
        this.menus.openBelow(button, SitePermissionRecordMenu({ spaceId: record.spaceId, recordId: record.id }));
    }

    /** Asks the core, once in this session, to publish every Space's saved choices; a refused request is asked again. */
    private adopt(): void {
        if (SavedSitePermissions.asked) return;
        SavedSitePermissions.asked = true;
        void this.session.core.send(AdoptSitePermissions({ records: null })).catch(() => {
            SavedSitePermissions.asked = false;
        });
    }

    // #endregion
}
