import { AcknowledgeDownloads, type DownloadState, type Intent } from "@ohm/contracts";

import { DownloadedFile } from "./DownloadedFile";
import { DownloadFolderPath } from "./DownloadFolderPath";
import type { Session } from "./Session";
import type { DestinationQuestion } from "./shell/prompts/PromptPlaces";
import type { WindowPrompts } from "./shell/prompts/WindowPrompts.svelte";

/**
 * What a person does with downloads and how destination prompts are answered,
 * matching the Mac's `BrowserDownloadCenter` and `BrowserDownloadPrompts`: a
 * finished file goes where the core asks the window to take it (`OpenDownloadFile`,
 * `RevealDownloadInFolder`) through the shell, and a destination question
 * the window's prompts hand it goes to the shell's chooser.
 */
export class Downloads {
    // #region Variables

    private readonly session: Session;

    // #endregion

    // #region Constructors

    public constructor(session: Session) {
        this.session = session;
    }

    // #endregion

    // #region Actions - Queries

    /** A profile's downloads, newest first. */
    public of(profileId: string): readonly DownloadState[] {
        return this.session.core.state.downloads.filter((download) => download.profileId === profileId);
    }

    // #endregion

    // #region Actions - Intents

    /** Opens the finished file of the download `downloadId`. */
    public openFile(downloadId: string): void {
        this.file(downloadId)?.open();
    }

    /** Shows the finished file of the download `downloadId` in Explorer. */
    public revealFile(downloadId: string): void {
        this.file(downloadId)?.reveal();
    }

    /** Shares a finished download, as the Mac shares the saved file. */
    public shareFile(downloadId: string): void {
        const download = this.session.core.state.downloads.find((candidate) => candidate.id === downloadId);
        if (download) this.file(downloadId)?.share(download.filename);
    }

    /** The saved file of the download `downloadId`, once it has one and the shell is here to take it. */
    private file(downloadId: string): DownloadedFile | null {
        const shell = this.session.shell;
        const path = this.session.core.state.downloads.find((candidate) => candidate.id === downloadId)?.destination;
        return shell && path ? new DownloadedFile(shell, path) : null;
    }

    /** The person saw a profile's downloads, so its badge clears. */
    public acknowledge(profileId: string): void {
        void this.send(AcknowledgeDownloads({ profileId }));
    }

    private send(intent: Intent): Promise<unknown> {
        // A refused intent changes nothing: the download moved on meanwhile.
        return this.session.core.send(intent).catch(() => undefined);
    }

    // #endregion

    // #region Actions - Destination prompts

    /**
     * Asks the shell where the file `question` asks about goes, as the Mac's
     * `BrowserDownloadPrompts` asks the save panel or resolves the Space's
     * folder (`DownloadPrompts.swift:55-68`): the shell claims the question
     * for this window, then shows its Save dialog in the Space's folder when
     * the question asks where to save, or names a free file in that folder,
     * the Downloads folder unless the Space chose another. Its reply
     * goes back to the window's `prompts` for the core to check, even if the
     * window has changed Spaces. Without a shell the question keeps waiting.
     */
    public chooseDestination(prompts: WindowPrompts, question: DestinationQuestion): void {
        const shell = this.session.shell;
        if (!shell) return;
        const { promptId, surface } = question;
        const folder = this.folderFor(promptId)?.path ?? null;
        void shell
            .downloadDestination(promptId, surface.suggestedFilename, surface.asksWhereToSave, folder)
            .then((answer) => {
                if ("taken" in answer) return;
                prompts.destinationChosen(promptId, answer.path);
            });
    }

    /**
     * The folder the Space whose download the prompt `promptId` asks about
     * chose, as the Mac's `BrowserPlatformDownloadDirectory` resolves it, or
     * null for the Downloads folder.
     */
    private folderFor(promptId: string): DownloadFolderPath | null {
        const { state } = this.session.core;
        const spaceId = state.downloadDestinationPrompts.get(promptId)?.spaceId;
        const preferences = state.downloadPreferences.find((candidate) => candidate.spaceId === spaceId);
        return DownloadFolderPath.of(preferences?.folder);
    }

    // #endregion
}
