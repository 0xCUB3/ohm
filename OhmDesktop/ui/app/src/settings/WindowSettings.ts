import {
    CloseTab,
    NativeView,
    OpenTab,
    SettingsDestination as SettingsPageDestination,
    SettingsSpaceTab,
    ShowTab,
    type SpaceState,
    TabPlacement,
} from "@ohm/contracts";

import type { Session } from "../Session";
import type { WindowContents } from "../shell/WindowContents.svelte";
import { type SettingsDestination, SettingsRequests } from "./SettingsRequests.svelte";
import { SpaceRename } from "./SpaceRename.svelte";

// #region Types

interface SettingsOpening {
    readonly tabId: string;
    opensPaymentCards: boolean;
}

// #endregion

/**
 * A window's Settings, as the Mac's Settings presentation: a tab of a Space,
 * one to a Space. Ctrl+, shows the shown Space's Settings tab, or opens one
 * beside the shown tab; a page of Settings, or a Space's own page there, is
 * asked of the tab as it shows. Windows edits a Space's name, icon and
 * profile on its page, as the Mac's Edit Space… opens its editor, and
 * Rename edits the name there in place.
 */
export class WindowSettings {
    // #region Static Variables

    /** Each window's Settings, by the session it is open over: each window is its own document. */
    private static readonly windows = new WeakMap<Session, WindowSettings>();

    // #endregion

    // #region Variables

    private readonly session: Session;
    private readonly contents: WindowContents;

    /** The Space whose page is asked to edit its name. */
    public readonly rename = new SpaceRename();

    /**
     * The Settings tab being opened in each Space, until the core has it, so
     * a second request in the same turn, as New Space asks for its
     * appearance and its name together, shows that tab rather than another.
     */
    private readonly opening = new Map<string, SettingsOpening>();

    // #endregion

    // #region Constructors

    public constructor(session: Session, contents: WindowContents) {
        this.session = session;
        this.contents = contents;
        WindowSettings.windows.set(session, this);
    }

    // #endregion

    // #region Actions - Lookup

    /** The Settings of the window open over `session`, once it has drawn. */
    public static of(session: Session): WindowSettings | undefined {
        return WindowSettings.windows.get(session);
    }

    // #endregion

    // #region Actions - Showing

    /** Shows the shown Space's Settings tab, or opens one. */
    public open(): void {
        const space = this.contents.space;
        if (space) this.show(space, null);
    }

    /**
     * Shows Settings on the page the palette's Settings Pages named: a page
     * whose subject a Space holds opens on the tab of the shown Space's page
     * that holds it (`SettingsSpaceTab.destination`), as the Mac's do.
     */
    public openPage(destination: SettingsPageDestination): void {
        const space = this.contents.space;
        if (!space) return;
        const spaceTab = SettingsSpaceTab.all.find((tab) => tab.destination === destination);
        this.show(
            space,
            spaceTab ? { kind: "space", spaceId: space.id, tab: spaceTab.name } : { kind: "page", destination },
        );
    }

    /** Opens Autofill in the Space that offered its Passwords command. */
    public openPasswords(spaceId: string): void {
        if (!this.session.shell?.supportsPasswordManagement) return;
        const space = this.session.core.state.space(this.session.workspaceId, spaceId);
        if (space) this.show(space, { kind: "page", destination: SettingsPageDestination.passwords });
    }

    /** Opens Autofill and its protected Payment Cards panel. */
    public openPaymentCards(): void {
        if (!this.session.shell?.supportsPaymentCards) return;
        const space = this.contents.space;
        if (space) this.show(space, { kind: "page", destination: SettingsPageDestination.passwords }, true);
    }

    /** Leaves the page already here, or dismisses a tab opened just for the engine's manager. */
    public async replaceEngineAutofillPage(pageId: string, empty: boolean): Promise<void> {
        const page = this.session.core.state.pages.get(pageId);
        if (page?.windowId !== this.session.windowId || page.workspaceId !== this.session.workspaceId) return;
        if (empty && page.tabId) {
            await this.session.core.sendQuietly(
                CloseTab({
                    workspaceId: page.workspaceId,
                    windowId: this.session.windowId,
                    spaceId: page.spaceId,
                    tabId: page.tabId,
                    returnTabId: null,
                }),
            );
        }
        this.openPasswords(page.spaceId);
    }

    /** Shows a Space's own page of Settings on its appearance, in that Space. */
    public openSpaceAppearance(spaceId: string): void {
        const space = this.session.core.state.workspaces.get(this.session.workspaceId)?.spaces.get(spaceId);
        if (space) this.show(space, { kind: "space", spaceId, tab: "appearance" });
    }

    /** Shows a Space's own page of Settings, on the tab it shows, with its name ready to edit. */
    public renameSpace(spaceId: string): void {
        const space = this.session.core.state.workspaces.get(this.session.workspaceId)?.spaces.get(spaceId);
        if (!space) return;
        this.show(space, { kind: "space", spaceId });
        this.rename.request(spaceId);
    }

    /** Shows the shown Space's extensions in Settings. */
    public openExtensions(): void {
        const space = this.contents.space;
        if (space) this.show(space, { kind: "space", spaceId: space.id, tab: "extensions" });
    }

    /** Shows `space`'s Settings tab, opening one there when it has none, and asks it for `selection`. */
    private show(space: SpaceState, selection: SettingsDestination | null, opensPaymentCards = false): void {
        if (!this.session.readyCatalogs) {
            void this.session.catalogs.then(
                () => this.show(space, selection, opensPaymentCards),
                () => undefined,
            );
            return;
        }
        const existing = space.tabs.find((candidate) => candidate.nativeView === NativeView.settings);
        const opening = this.opening.get(space.id);
        const tabId = opening?.tabId ?? existing?.id ?? crypto.randomUUID();
        if (selection) SettingsRequests.shared.request(tabId, selection);
        const { windowId, workspaceId } = this.session;
        if (opening) {
            opening.opensPaymentCards ||= opensPaymentCards;
            return;
        }
        if (existing) {
            this.observeOpening(
                this.session.core.send(ShowTab({ windowId, spaceId: space.id, tabId })),
                tabId,
                () => opensPaymentCards,
            );
            return;
        }
        const shownSpace = this.contents.space;
        const pending = { tabId, opensPaymentCards };
        this.opening.set(space.id, pending);
        const opened = this.session.core.send(
            OpenTab({
                workspaceId,
                windowId,
                spaceId: space.id,
                tabId,
                content: { address: null, view: NativeView.settings, title: null },
                placement: TabPlacement.current,
                afterTabId: space.id === shownSpace?.id ? this.contents.tabId : null,
                shows: true,
                placesAsNewTab: false,
                savesInSavedFolder: false,
            }),
        );
        this.observeOpening(
            opened.finally(() => this.opening.delete(space.id)),
            tabId,
            () => pending.opensPaymentCards,
        );
    }

    private observeOpening(opened: Promise<unknown>, tabId: string, opensPaymentCards: () => boolean): void {
        void opened
            .then(() => {
                if (opensPaymentCards() && this.contents.tabId === tabId) {
                    return this.session.shell?.managePaymentCards();
                }
            })
            .catch(() => undefined);
    }

    // #endregion
}
