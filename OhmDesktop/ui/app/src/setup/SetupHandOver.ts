import { FinishSetup, ShowSpace } from "@ohm/contracts";

import { BrowserBoot } from "../BrowserBoot";
import { GettingStartedGuide } from "../guide/GettingStartedGuide.svelte";
import type { Session } from "../Session";
import type { SetupLauncher } from "./SetupLauncher.svelte";

/** The move from Setup into the browser window, as the Mac's BrowserSetupFinish opens Ohm. */
export class SetupHandOver {
    // #region Variables

    private readonly session: Session;
    private readonly launcher: SetupLauncher;

    // #endregion

    // #region Constructors

    /** Finishes the setup showing in this window. */
    public constructor(session: Session, launcher: SetupLauncher) {
        this.session = session;
        this.launcher = launcher;
    }

    // #endregion

    // #region Actions - Finishing

    /** Opens or reveals the browser window, with Getting Started in the Space the core names. */
    public async finish(): Promise<void> {
        const { core, windowId } = this.session;
        const presentation = this.launcher.shown;
        const previous = core.state.setupFinished;
        await core.send(FinishSetup({ windowId }));
        const finished = core.state.setupFinished;
        const guideSpaceId =
            finished !== previous && finished?.workspaceId === this.session.workspaceId ? finished.guideSpaceId : null;
        const held = presentation?.held;
        if (held) await BrowserBoot.openHeldLaunch(this.session, guideSpaceId);
        if (!held && guideSpaceId)
            await core.send(ShowSpace({ windowId, spaceId: guideSpaceId })).catch(() => undefined);
        if (guideSpaceId) await GettingStartedGuide.open(this.session, guideSpaceId);
        this.launcher.handOver(presentation);
    }

    // #endregion
}
