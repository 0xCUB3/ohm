import { type CommandContext, PerformCommand, ReaderModeState, ShortcutCommand } from "@ohm/contracts";

import type { Session } from "../../Session";
import { WindowReaderMode } from "./WindowReaderMode.svelte";

// #region Types

interface PageCommandContext {
    forPage(pageId: string): CommandContext;
}

// #endregion

/** Binds the core's Reader command and its state to one displayed address or Site Controls panel. */
export class ReaderModeControl {
    // #region Variables

    private readonly session: Session;
    private readonly context: PageCommandContext;
    private readonly pageId: string;

    public get state(): ReaderModeState {
        return WindowReaderMode.of(this.session)?.state(this.pageId) ?? ReaderModeState.unavailable;
    }

    // #endregion

    // #region Constructors

    public constructor(session: Session, context: PageCommandContext, pageId: string) {
        this.session = session;
        this.context = context;
        this.pageId = pageId;
    }

    // #endregion

    // #region Actions - Commands

    public toggle(): void {
        void this.session.core.sendQuietly(
            PerformCommand({
                command: ShortcutCommand.toggleReaderMode,
                context: this.context.forPage(this.pageId),
            }),
        );
    }

    // #endregion
}
