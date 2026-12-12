import {
    type Intent,
    performSettingsCommit,
    SetSettingsNumber,
    type SettingsCommit,
    type SettingsCommitPerformer,
    type SettingsConfirmedCommit,
    type SettingsImmediateCommit,
    type SettingsNumberTarget,
    type SettingsSequenceCommit,
} from "@ohm/contracts";

import type { Session } from "../Session";
import { IntentQuestion } from "../shell/questions/IntentQuestion";
import { WindowQuestions } from "../shell/questions/WindowQuestions.svelte";

/**
 * What changing a row of a Settings page the core describes does
 * (`SettingsCommit`): an immediate commit sends its intent as the core wrote
 * it, a confirmed one asks first, on the window's question sheet in the
 * words the core chose, as the Mac's confirmation dialogs do, and sends it
 * once the person confirms, and a sequence, as a group's Reset is, does each
 * of its commits in order. A refused intent changes nothing, so the row
 * keeps showing the core's value.
 */
export class SettingsCommits implements SettingsCommitPerformer {
    // #region Variables

    private readonly session: Session;

    // #endregion

    // #region Constructors

    public constructor(session: Session) {
        this.session = session;
    }

    // #endregion

    // #region Actions - Committing

    /** Does what changing a row commits. */
    public commit(change: SettingsCommit): void {
        performSettingsCommit(change, this);
    }

    public settingsImmediateCommit(change: SettingsImmediateCommit): void {
        this.send(change.intent);
    }

    public settingsConfirmedCommit(change: SettingsConfirmedCommit): void {
        WindowQuestions.of(this.session)?.ask(new IntentQuestion(this.session, change, change.intent));
    }

    public settingsSequenceCommit(change: SettingsSequenceCommit): void {
        for (const each of change.commits) this.commit(each);
    }

    /**
     * Sends what a slider sets (`SetSettingsNumber`), the target as the core
     * named it and the number the person picked, and answers whether the
     * core took it.
     */
    public async setNumber(target: SettingsNumberTarget, value: number): Promise<boolean> {
        try {
            await this.session.core.send(SetSettingsNumber({ target, value }));
            return true;
        } catch {
            return false;
        }
    }

    private send(intent: Intent): void {
        void this.session.core.send(intent).catch(() => undefined);
    }

    // #endregion
}
