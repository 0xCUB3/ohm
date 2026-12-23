import { DeleteFolderAndContents, type FolderState, SelectionPreview } from "@ohm/contracts";

import type { Session } from "../Session";
import { IntentQuestion } from "./questions/IntentQuestion";
import type { WindowQuestions } from "./questions/WindowQuestions.svelte";

/**
 * Asks before a folder is deleted with what it holds, told what goes, as the
 * Mac asks. It asks the core what the folder holds first, so the question
 * appears whole.
 */
export class FolderDeletion extends IntentQuestion {
    // #region Constructors

    private constructor(session: Session, spaceId: string, folder: FolderState, message: string) {
        super(
            session,
            { title: `Delete ${folder.title}?`, message, confirmTitle: "Delete Folder", isDestructive: true },
            DeleteFolderAndContents({
                workspaceId: session.workspaceId,
                windowId: session.windowId,
                spaceId,
                folderId: folder.id,
                clearId: null,
            }),
        );
    }

    // #endregion

    // #region Actions - Asking

    /** Asks, on the window's `questions` sheet, before `folder` of the Space `spaceId` is deleted. */
    public static async ask(
        session: Session,
        questions: WindowQuestions,
        spaceId: string,
        folder: FolderState,
    ): Promise<void> {
        const message = await session.core
            .query(
                SelectionPreview({
                    workspaceId: session.workspaceId,
                    spaceId,
                    tabIds: [],
                    folderIds: [folder.id],
                }),
            )
            .then(
                (preview) => FolderDeletion.contents(preview.members.length, Math.max(0, preview.folderIds.length - 1)),
                () => "",
            );
        questions.ask(new FolderDeletion(session, spaceId, folder, message));
    }

    /** What deleting a folder of `tabs` tabs and `folders` folders also deletes. */
    private static contents(tabs: number, folders: number): string {
        const tabCount = `${tabs} ${tabs === 1 ? "tab" : "tabs"}`;
        const folderCount = `${folders} ${folders === 1 ? "folder" : "folders"}`;
        if (tabs === 0 && folders === 0) return "The folder is empty.";
        if (folders === 0) return `This also deletes the ${tabCount} inside it. Deleted tabs go to the Archive.`;
        if (tabs === 0)
            return `This also deletes the ${folders} empty ${folders === 1 ? "folder" : "folders"} inside it.`;
        return `This also deletes everything inside it: ${tabCount} and ${folderCount}. Deleted tabs go to the Archive.`;
    }

    // #endregion
}
