import {
    SetSpaceDownloadFolder,
    SettingsLabel,
    type SpaceDownloadPreferences,
    type SpaceState,
} from "@ohm/contracts";

import { DownloadFolderPath } from "../DownloadFolderPath";
import type { Session } from "../Session";
import { SettingsIntent } from "./SettingsIntent";

/**
 * Where a Space's downloads land (`SettingsSurface.downloadLocation`), as the
 * Mac's BrowserSpaceDownloadSettingsModel shows it: the folder's name, or
 * Downloads while the Space keeps the device's own, Choose Folder…, which
 * opens the system's folder dialog in the folder it uses now, and Use
 * Downloads, which goes back. Both keep whether the Space asks where to save.
 */
export class SpaceDownloadFolder {
    // #region Variables

    private readonly session: Session;
    private readonly spaceOf: () => SpaceState;
    private readonly intents: SettingsIntent;

    /** What the button that chooses a folder says. */
    public readonly chooseTitle = SettingsLabel.chooseFolder.text;

    /** What the button that goes back to the Downloads folder says. */
    public readonly resetTitle = SettingsLabel.useDownloads.text;

    /** The name of the folder the Space's downloads land in. */
    public get folderName(): string {
        return this.preferences.folder?.name ?? SettingsLabel.downloadsFolder.text;
    }

    /** Whether the Space chose a folder of its own, which Use Downloads lets go of. */
    public get usesOwnFolder(): boolean {
        return this.preferences.folder !== null;
    }

    /** Whether the window has a shell whose dialog can choose a folder. */
    public get canChoose(): boolean {
        return this.session.shell !== null;
    }

    /** The Space's download preferences, or the standard ones it keeps while it has none. */
    private get preferences(): SpaceDownloadPreferences {
        const spaceId = this.spaceOf().id;
        const kept = this.session.state.downloadPreferences.find((preferences) => preferences.spaceId === spaceId);
        return kept ?? { spaceId, asksWhereToSave: false, folder: null };
    }

    // #endregion

    // #region Constructors

    /** The download folder of the Space `spaceOf` answers. */
    public constructor(session: Session, spaceOf: () => SpaceState) {
        this.session = session;
        this.spaceOf = spaceOf;
        this.intents = new SettingsIntent(session);
    }

    // #endregion

    // #region Actions - Choosing

    /** Asks for a folder in the system's dialog, starting in the one the Space uses now, and keeps the one chosen. */
    public async choose(): Promise<void> {
        const shell = this.session.shell;
        if (!shell) return;
        const preferences = this.preferences;
        const title = SettingsLabel.chooseDownloadFolderFor.text.replace("%@", () => this.spaceOf().settings.name);
        const path = await shell.chooseFolder(title, DownloadFolderPath.of(preferences.folder)?.path ?? null);
        if (path) {
            this.intents.send(
                SetSpaceDownloadFolder({ spaceId: preferences.spaceId, folder: new DownloadFolderPath(path).folder }),
            );
        }
    }

    /** Sends the Space's downloads back to the Downloads folder. */
    public useDownloads(): void {
        this.intents.send(SetSpaceDownloadFolder({ spaceId: this.spaceOf().id, folder: null }));
    }

    // #endregion
}
