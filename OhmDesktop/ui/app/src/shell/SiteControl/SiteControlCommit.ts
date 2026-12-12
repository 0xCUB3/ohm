import {
    performSettingsCommit,
    type SettingsCommit,
    type SettingsCommitPerformer,
    type SettingsConfirmedCommit,
    type SettingsImmediateCommit,
    type SettingsSequenceCommit,
} from "@ohm/contracts";

import type { Session } from "../../Session";
import { SettingsCommits } from "../../settings/SettingsCommits";

/** A Settings control commit whose caller can wait for core acceptance before doing direct page work. */
export class SiteControlCommit implements SettingsCommitPerformer {
    // #region Variables

    private readonly session: Session;
    private readonly settings: SettingsCommits;
    private accepted: Promise<boolean>;

    // #endregion

    // #region Constructors

    /** Takes the window whose core and question sheet handle the commit. */
    public constructor(session: Session) {
        this.session = session;
        this.settings = new SettingsCommits(session);
        this.accepted = Promise.resolve(false);
    }

    // #endregion

    // #region Actions - Committing

    /** Sends the immediate intent the core offered or presents its Settings confirmation. */
    public send(commit: SettingsCommit): Promise<boolean> {
        performSettingsCommit(commit, this);
        return this.accepted;
    }

    /** Answers after the core accepts or refuses. */
    public settingsImmediateCommit(commit: SettingsImmediateCommit): void {
        this.accepted = this.session.core.sendQuietly(commit.intent);
    }

    /** Shows a confirmation on the window's existing question sheet. */
    public settingsConfirmedCommit(commit: SettingsConfirmedCommit): void {
        this.settings.commit(commit);
    }

    /** Runs an ordinary Settings sequence using the same renderer. */
    public settingsSequenceCommit(commit: SettingsSequenceCommit): void {
        this.settings.commit(commit);
    }

    // #endregion
}
