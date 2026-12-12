import { OpenDueReleaseNotes, ReleaseNotesPage, TextFormat, UpdateLabel } from "@ohm/contracts";

import { Browsing } from "../core/Browsing";
import type { Session } from "../Session";
import { SoftwareUpdates } from "./SoftwareUpdates.svelte";

/** Opens Ohm's release pages in this window, as the Mac's BrowserReleasePage and update status do. */
export class ReleasePages {
    // #region Variables

    private readonly session: Session;
    private readonly browsing: Browsing;
    private readonly updates = SoftwareUpdates.shared;

    public get aboutTitle(): string {
        return TextFormat.shared.format(UpdateLabel.thisReleaseNotes.text, [this.session.buildVersion]);
    }

    public get hasOfferedRelease(): boolean {
        return this.updates.phase.release !== null;
    }

    private get packagedChannel(): string | null {
        return this.session.installedBuild?.channel ?? null;
    }

    // #endregion

    // #region Constructors

    public constructor(session: Session) {
        this.session = session;
        this.browsing = new Browsing(session);
    }

    // #endregion

    // #region Actions - Release Notes

    /** Opens this build's notes in a new tab beside Settings. */
    public async openCurrent(): Promise<void> {
        await this.openLink(this.session.buildVersion, this.packagedChannel);
    }

    /** Opens the notes of the update named in the status row. */
    public async openOffered(): Promise<void> {
        const release = this.updates.phase.release;
        if (release) await this.openLink(release.version, this.updates.channel?.name ?? null);
    }

    /** The first saved window to arrive after an update opens its notes in the Space it shows. */
    public async showDue(): Promise<void> {
        if (this.session.closing.current) return;
        await this.session.core
            .sendQuietly(OpenDueReleaseNotes({ windowId: this.session.windowId, channel: this.packagedChannel }))
            .catch(() => false);
    }

    private async openLink(version: string, channel: string | null): Promise<void> {
        const spaceId = this.browsing.shownSpaceId;
        const address = await this.address(version, channel);
        if (address && !this.session.closing.current && spaceId === this.browsing.shownSpaceId)
            this.browsing.openLink(address);
    }

    private address(version: string, channel: string | null): Promise<string | null> {
        return this.session.core
            .query(ReleaseNotesPage({ platform: this.session.platform, version, channel }))
            .catch(() => null);
    }

    // #endregion
}
