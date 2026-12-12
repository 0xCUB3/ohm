import {
    type Change,
    CloseWorkspace,
    FirstInstallSession,
    type LaunchEnvironment,
    LaunchEnvironmentStatics,
    LaunchWindows,
    OpenWorkspace,
    WorkspaceKind,
} from "@ohm/contracts";
import type { OhmKernel } from "@ohm/core-client";

import { OpenedWorkspace } from "../core/OpenedWorkspace";
import type { HeldLaunch } from "../Session";

/**
 * The workspace a window outside Ohm's Chromium opens, chosen by a flag on
 * the interface's address, as the product chooses its own at launch. Each
 * keeps nothing on disk: the development core has no session file.
 */
export class DevelopmentWorkspace {
    // #region Static Variables

    /**
     * The launch an installed Ohm makes, forced into first-run Setup, as
     * an isolated launch that asks for desktop Setup is.
     */
    private static readonly setupEnvironment: LaunchEnvironment = {
        ...LaunchEnvironmentStatics.installed,
        forcesDesktopSetup: true,
    };

    /**
     * `compare`: the Getting Started practice workspace, which keeps no app
     * preferences, as the Mac's practice reference shows it beside this one.
     */
    public static readonly practice = new DevelopmentWorkspace("compare", false, (core) =>
        core.send(OpenWorkspace({ kind: WorkspaceKind.practice, seed: null })),
    );

    /**
     * `setup`: the session a first install starts with, held for first-run
     * Setup as an installed first launch holds it.
     */
    public static readonly firstInstall = new DevelopmentWorkspace("setup", true, async (core) =>
        core.send(OpenWorkspace({ kind: WorkspaceKind.persistent, seed: await core.query(FirstInstallSession()) })),
    );

    /**
     * Without a flag: the persistent workspace a first install opens, which
     * keeps the app's preferences and may start Setup and Getting Started's
     * practice, seeded with the practice Space and its tabs the development
     * window has always shown.
     */
    public static readonly practiceSpace = new DevelopmentWorkspace(null, false, (core) =>
        DevelopmentWorkspace.seededWithPractice(core),
    );

    public static readonly all: readonly DevelopmentWorkspace[] = [
        DevelopmentWorkspace.practice,
        DevelopmentWorkspace.firstInstall,
        DevelopmentWorkspace.practiceSpace,
    ];

    // #endregion

    // #region Variables

    /** The flag on the interface's address that asks for this workspace, or null for the one opened without a flag. */
    private readonly flag: string | null;

    /** Whether first-run Setup holds the window's launch, as it holds an installed first launch. */
    private readonly holdsSetup: boolean;

    private readonly opening: (core: OhmKernel) => Promise<readonly Change[]>;

    // #endregion

    // #region Constructors

    private constructor(
        flag: string | null,
        holdsSetup: boolean,
        opening: (core: OhmKernel) => Promise<readonly Change[]>,
    ) {
        this.flag = flag;
        this.holdsSetup = holdsSetup;
        this.opening = opening;
    }

    // #endregion

    // #region Actions - Lookup

    /** The workspace the flags of `address`, the interface's query, ask for. */
    public static chosenBy(address: URLSearchParams): DevelopmentWorkspace {
        return (
            DevelopmentWorkspace.all.find((workspace) => workspace.flag !== null && address.has(workspace.flag)) ??
            DevelopmentWorkspace.practiceSpace
        );
    }

    // #endregion

    // #region Actions - Opening

    /** Opens the workspace and answers what the core published, `WorkspaceOpened` among it. It never had to be created. */
    public async open(core: OhmKernel): Promise<{ changes: readonly Change[]; created: boolean }> {
        return { changes: await this.opening(core), created: false };
    }

    /**
     * The launch first-run Setup holds back, as `LaunchWindows` answers it
     * for a launch that forces Setup, or null when Setup holds none.
     */
    public async heldLaunch(core: OhmKernel): Promise<HeldLaunch | null> {
        if (!this.holdsSetup) return null;
        const plan = await core.query(LaunchWindows({ environment: DevelopmentWorkspace.setupEnvironment }));
        return plan.setup ? { entry: plan.setup, plan } : null;
    }

    /**
     * Opens a persistent workspace seeded with the practice Space: the core
     * makes the practice's session in a practice workspace, which closes
     * once its session has seeded the persistent one.
     */
    private static async seededWithPractice(core: OhmKernel): Promise<readonly Change[]> {
        const practice = new OpenedWorkspace().firstIn(
            await core.send(OpenWorkspace({ kind: WorkspaceKind.practice, seed: null })),
        );
        if (!practice) throw new Error("The core opened no practice workspace to seed the development workspace.");
        await core.send(CloseWorkspace({ workspaceId: practice.workspaceId }));
        return core.send(OpenWorkspace({ kind: WorkspaceKind.persistent, seed: practice.session }));
    }

    // #endregion
}
