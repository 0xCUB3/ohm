import {
    AdoptDeviceAppearance,
    AdoptLegacySession,
    AdoptSetupCompletion,
    type AppConfiguration,
    CatchUp,
    type Change,
    DevicePlatform,
    EngineCapability,
    EngineKind,
    FilterListsChanged,
    GetFilterLists,
    GetSiteContentBlocking,
    LaunchEnvironmentStatics,
    LaunchPlan,
    type LaunchWindowPlan,
    LaunchWindows,
    LookTiles,
    NativeView,
    NoteLaunchRelease,
    OpenBorrowedWindow,
    OpenPrivateWindowWorkspace,
    OpenWindow,
    OpenWorkspace,
    PageSpellingAtLaunch,
    RestoreSearchCatalog,
    ShowStartPage,
    SiteContentBlockingChanged,
    StartupBehavior,
    WindowChromeLabel,
    WorkspaceKind,
} from "@ohm/contracts";
import {
    CoreRejection,
    OhmKernel,
    DevSocketTransport,
    type EngineBindingHandler,
    type RegisteredEngine,
    type ShellBlankWindow,
    type ShellHello,
    ShellTransport,
} from "@ohm/core-client";

import { LegacyAppearance } from "./appearance/LegacyAppearance";
import { WindowAppearance } from "./appearance/WindowAppearance.svelte";
import { ComparisonGuests } from "./comparison/ComparisonGuests";
import { AnswerRefreshCheck } from "./core/AnswerRefreshCheck";
import { HeldAnswer } from "./core/HeldAnswer.svelte";
import { OpenedWorkspace } from "./core/OpenedWorkspace";
import { AnswerDelay } from "./dev-engine/AnswerDelay";
import { DevelopmentWorkspace } from "./dev-engine/DevelopmentWorkspace";
import { DevEngine } from "./dev-engine/DevEngine";
import type { ExtensionSnapshotFixture } from "./dev-engine/ExtensionSnapshotFixture";
import { FilterListUpdater } from "./FilterListUpdater";
import { PracticeSession } from "./guide/PracticeSession.svelte";
import { LaunchSessionRejection } from "./LaunchSessionRejection";
import { QuickWindowRequest } from "./quick-window/QuickWindowRequest";
import { StandaloneQuickLaunch } from "./quick-window/StandaloneQuickLaunch";
import { SessionStartupFailure } from "./recovery/SessionStartupFailure";
import { type CoreConnection, type HeldLaunch, Session } from "./Session";
import { SettingsDestinations } from "./settings/SettingsDestinations";
import { QuitPreparation } from "./shell/QuitPreparation";
import { FaviconColorReader } from "./shell/Sidebar/FaviconColorReader";
import { SpacePaints } from "./spaces/SpacePaints.svelte";
import { TouchpadPhases } from "./spaces/TouchpadPhases";
import { SoftwareUpdates } from "./updates/SoftwareUpdates.svelte";
import { WindowClosing } from "./WindowClosing";
import { WindowRole } from "./WindowRole";

/**
 * Starts the core and opens this window onto a workspace. Inside Ohm's
 * Chromium the shell hosts the core and Chromium's binding is the engine;
 * in an ordinary browser the development bridge hosts the core and frames
 * stand in for the engine.
 */
export class BrowserBoot {
    // #region Static Variables

    /** The build and address of the isolated comparison host. */
    private static readonly comparisonMode: string = "comparison";
    /** The comparison host’s internal URL scheme. */
    private static readonly comparisonProtocol: string = "chrome:";
    /** The comparison host’s internal URL host. */
    private static readonly comparisonHost: string = "ohm-comparison";

    /** The empty-session refusal, which has no structural fields or generated visitor. */
    private static readonly noStoredSession = new LaunchSessionRejection();

    /** What Chromium does in Ohm, as the Mac registers it, less what Windows cannot back yet. */
    private static readonly chromiumCapabilities = [
        EngineCapability.pages,
        EngineCapability.navigation,
        EngineCapability.find,
        EngineCapability.zoom,
        EngineCapability.interactionState,
        EngineCapability.pageResidency,
        EngineCapability.workspaceProfiles,
        EngineCapability.workspaceTransfer,
        EngineCapability.profileDeletion,
        EngineCapability.beforeUnload,
        EngineCapability.downloads,
        EngineCapability.permissions,
        EngineCapability.viewportCapture,
        EngineCapability.inspector,
        EngineCapability.internalPages,
        EngineCapability.fullPageCapture,
        EngineCapability.pdf,
        EngineCapability.webArchive,
        EngineCapability.print,
        EngineCapability.localFiles,
        EngineCapability.extensions,
        EngineCapability.popups,
        EngineCapability.featureFlags,
        EngineCapability.audioSpectrum,
        EngineCapability.contentBlocking,
        EngineCapability.reader,
    ];

    // #endregion

    // #region Variables

    /** The development bridge named by the page. */
    private readonly bridgeUrl: string;
    private readonly closing = { current: false };
    private startupPrivateCore: OhmKernel | null = null;
    private startupBorrowedCore: Promise<OhmKernel> | null = null;

    /** The interface runs on Windows, whose keys and rules the core keeps apart from the Mac's. */
    private readonly configuration: AppConfiguration = {
        storageDirectory: null,
        platform: DevicePlatform.windows,
        importNames: null,
        languages: [navigator.language],
        filterResourcesUrl: null,
    };

    /** Whether this interface was built for the comparison host. */
    private get isComparisonBuild(): boolean {
        return import.meta.env.MODE === BrowserBoot.comparisonMode;
    }

    // #endregion

    // #region Constructors

    /** Prepares the window to start over the native shell or the development bridge. */
    public constructor(bridgeUrl: string) {
        this.bridgeUrl = bridgeUrl;
    }

    // #endregion

    // #region Actions - Starting

    /** Opens the core, the workspace, and the window’s first presentation. */
    public async start(): Promise<Session | null> {
        const guests =
            this.isComparisonBuild &&
            location.protocol === BrowserBoot.comparisonProtocol &&
            location.host === BrowserBoot.comparisonHost
                ? new ComparisonGuests()
                : null;
        const shell = !guests && ShellTransport.available() ? new ShellTransport() : null;
        const hello = (await shell?.hello()) ?? null;
        const quick = QuickWindowRequest.read(hello?.quick ?? null);
        if (shell && hello && !hello.kind.isInWindowStack)
            shell.onCloseRequested = () => void this.closeTransientFrame(shell, hello);
        try {
            return await this.startSession(guests, shell, hello, quick);
        } catch (error) {
            if (hello?.defersBrowser) await shell?.showDeferredBrowser().catch(() => undefined);
            const recovering = error instanceof SessionStartupFailure;
            if (shell && hello && !hello.kind.isInWindowStack) {
                const retriesInPlace = recovering && WindowRole.of(hello.kind).workspaceKind.isPrivate;
                if (!retriesInPlace) await this.closeTransientFrame(shell, hello);
            }
            if (shell && recovering) shell.onCloseRequested = () => void shell.close();
            throw error;
        }
    }

    private async closeTransientFrame(shell: ShellTransport, hello: ShellHello): Promise<void> {
        if (this.closing.current) return;
        this.closing.current = true;
        const windowId = hello.window.toLowerCase();
        if (this.startupBorrowedCore) {
            const core = await this.startupBorrowedCore.catch(() => null);
            await WindowClosing.endBorrowedBrowsing(shell, core, windowId);
            return;
        }
        await WindowClosing.endPrivateBrowsing(shell, this.startupPrivateCore, windowId);
    }

    private async startSession(
        guests: ComparisonGuests | null,
        shell: ShellTransport | null,
        hello: ShellHello | null,
        quick: QuickWindowRequest | null,
    ): Promise<Session | null> {
        let core: OhmKernel;
        let bridge: DevSocketTransport | null = null;
        let engine: DevEngine | null = null;
        let registeredEngine: RegisteredEngine | null = null;
        let development: DevelopmentWorkspace | null = null;
        let windowId: string;
        let workspaceKind = WorkspaceKind.practice;
        let launches = false;
        let role = WindowRole.browser;
        let blank: ShellBlankWindow | null = null;
        let shellWindowId: string;
        if (shell && hello) {
            windowId = hello.window.toLowerCase();
            shellWindowId = windowId;
            role = WindowRole.of(hello.kind);
            launches = role.isInWindowStack && (hello.launch ?? false);
            blank = hello.blank;
            // A Quick Window opens its pages as the browser window it opens beside.
            if (!role.opensCoreWindow) {
                if (!quick) throw new Error("The shell opened a Quick Window with nothing to show.");
                windowId = quick.windowId ?? shellWindowId;
            }
            // A touchpad's swipes between Spaces follow its own phases where the engine sends them.
            if (hello.wheelPhases) {
                TouchpadPhases.shared.available = true;
                shell.onWheel = (wheel) => TouchpadPhases.shared.emit(wheel);
            }
            // The core keeps the session in the engine's own profile folder, apart
            // from Chromium's profiles. A session it can't open stops the launch
            // at the recovery view, as the Mac's does.
            const configuration = { ...this.configuration, storageDirectory: `${hello.userData}\\Ohm` };
            try {
                const starting = OhmKernel.start(shell, configuration);
                if (blank) this.startupBorrowedCore = starting;
                core = await starting;
            } catch (error: unknown) {
                throw SessionStartupFailure.of(error, shell, configuration);
            }
            await core.registerNativeEngine({
                kind: EngineKind.chromium,
                capabilities: BrowserBoot.chromiumCapabilities,
                isDefault: true,
            });
            this.requireOpenFrame();
            workspaceKind = role.workspaceKind;
            if (workspaceKind.isPrivate) this.startupPrivateCore = core;
        } else {
            windowId = crypto.randomUUID();
            shellWindowId = windowId;
            bridge = new DevSocketTransport(this.bridgeUrl);
            let binding: EngineBindingHandler = guests ?? (engine = new DevEngine());
            const address = new URLSearchParams(location.search);
            development = engine && DevelopmentWorkspace.chosenBy(address);
            if (engine && address.has("peekSnapshotFixture")) {
                const { PeekSnapshotFixture } = await import("./dev-engine/PeekSnapshotFixture");
                engine.peekSnapshot = PeekSnapshotFixture.install();
            }
            if (engine && address.has("shortcutSnapshotFixture")) {
                const { ShortcutSnapshotFixture } = await import("./dev-engine/ShortcutSnapshotFixture");
                engine.shortcutSnapshot = ShortcutSnapshotFixture.install();
            }
            // Only the snapshot harness loads the stand-in that raises engine prompts.
            if (engine && address.has("promptSnapshotFixture")) {
                const { PromptSnapshotFixture } = await import("./dev-engine/PromptSnapshotFixture");
                binding = PromptSnapshotFixture.install(engine);
                if (address.has("promptSnapshotPrivate")) {
                    development = null;
                    workspaceKind = WorkspaceKind.private;
                }
            }
            // Only the snapshot harness loads the website data a Space's Privacy lists.
            if (engine && address.has("websiteDataSnapshotFixture")) {
                const { WebsiteDataSnapshotFixture } = await import("./dev-engine/WebsiteDataSnapshotFixture");
                engine.websiteDataSnapshot = WebsiteDataSnapshotFixture.install();
            }
            if (engine && address.has("siteControlsSnapshotFixture")) {
                const { SiteControlsSnapshotFixture } = await import("./dev-engine/SiteControlsSnapshotFixture");
                engine.siteControlsSnapshot = new SiteControlsSnapshotFixture(engine);
            }
            let extensionSnapshot: ExtensionSnapshotFixture | undefined;
            if (engine && address.has("extensionSnapshotFixture")) {
                const { ExtensionSnapshotFixture } = await import("./dev-engine/ExtensionSnapshotFixture");
                extensionSnapshot = new ExtensionSnapshotFixture(engine, address);
                binding = extensionSnapshot;
            }
            // Only the snapshot harness loads the stand-in for the shell's readings.
            if (engine && address.has("shellSnapshotFixture")) {
                const { ShellSnapshotFixture } = await import("./dev-engine/ShellSnapshotFixture");
                ShellSnapshotFixture.install(engine);
            }
            // The development engine answers what the interface asks its pages
            // directly, opens the workspace the address asks for, and holds back
            // what the core sends by the delay the address asks for; the
            // comparison's guests do none of these.
            const delay = AnswerDelay.chosenBy(address);
            const transport = engine?.carrying(bridge, delay) ?? bridge;
            core = await OhmKernel.start(extensionSnapshot?.carrying(transport) ?? transport, this.configuration);
            registeredEngine = await core.registerEngine(
                {
                    kind: EngineKind.chromium,
                    capabilities: [
                        ...(engine?.capabilities ?? []),
                        ...(engine && address.has("pageLifecycleSnapshotFixture")
                            ? [EngineCapability.featureFlags, EngineCapability.internalPages]
                            : []),
                        EngineCapability.pages,
                        EngineCapability.navigation,
                        EngineCapability.workspaceProfiles,
                        EngineCapability.profileDeletion,
                        EngineCapability.contentBlocking,
                    ],
                    isDefault: true,
                },
                binding,
            );
        }
        const privateWorkspaceId = quick?.isPrivate ? quick.workspaceId : null;
        const privateQuick = privateWorkspaceId ? await core.query(CatchUp({ privateWorkspaceId })) : null;
        const { changes: opened, created } = await (privateQuick
            ? Promise.resolve({ changes: privateQuick.changes, created: false })
            : this.startupPrivateCore
              ? core.send(OpenPrivateWindowWorkspace({ windowId })).then((changes) => ({ changes, created: false }))
              : (development?.open(core) ?? this.openWorkspace(core, workspaceKind)));
        const workspace = new OpenedWorkspace().firstIn(opened);
        if (!workspace) throw new Error(WindowChromeLabel.workspaceNotOpened.text);
        if (shell) await shell.configurePageSpelling(await core.query(PageSpellingAtLaunch()));
        const installedBuild =
            shell && (launches || role.isInWindowStack) ? await shell.updateSettings().catch(() => null) : null;
        // Only a session this launch had to create meets first-run Setup: Windows
        // had no Setup before, so a session it already kept counts as set up. The
        // core adopts this once for the device, and keeps what Setup decides after.
        if (shell && launches) {
            await core.send(AdoptSetupCompletion({ completed: !created }));
            void core
                .sendQuietly(NoteLaunchRelease({ version: installedBuild?.version ?? __OHM_VERSION__ }))
                .catch(() => false);
        }
        // Carry any legacy desktop appearance keys once and receive the device's appearance from the core.
        await core.send(AdoptDeviceAppearance({ legacy: new LegacyAppearance(localStorage).read() }));
        const appearance = new WindowAppearance(core);
        const faviconColors = new FaviconColorReader(core);
        // A launch restores the search catalog for the person's language and
        // region once the session that keeps the device's preferences is open, as
        // the Mac's launch does before any window shows.
        if (!shell || launches) {
            const locale = new Intl.Locale(navigator.language);
            await core.send(RestoreSearchCatalog({ language: locale.language, region: locale.region ?? null }));
        }
        // Read again after the startup intents. Apply catch-up as soon as it
        // answers so a later change can take effect while the other reads finish.
        const [, lists, sites] = await Promise.all([
            core.query(CatchUp({ privateWorkspaceId })).then(({ changes }) => core.state.apply(changes)),
            core.query(GetFilterLists()),
            core.query(GetSiteContentBlocking()),
        ]);
        core.state.apply([FilterListsChanged({ lists }), SiteContentBlockingChanged({ sites })]);
        if (shell && hello?.defersBrowser) {
            if (await new StandaloneQuickLaunch(shell, core, workspace.workspaceId).open()) return null;
            await shell.showDeferredBrowser();
        }
        // Settings and Setup each present their catalogs whole. An ordinary
        // browsing window has no use for these answers until one of them opens.
        const settings = new SettingsDestinations(core, shell === null);
        const looks = HeldAnswer.ask(core, LookTiles(), new AnswerRefreshCheck(core, shell === null));
        const catalogs = Promise.all([settings.ready, looks]).then(([, lookTiles]) => ({ settings, looks: lookTiles }));
        // A restored surface awaits these in boot. Otherwise the mounted
        // window reports a preparation failure when it takes over the session.
        void catalogs.catch(() => undefined);
        const setup: { current: HeldLaunch | null } = { current: null };
        if (shell && launches) {
            const plan = await core.query(LaunchWindows({ environment: LaunchEnvironmentStatics.installed }));
            windowId = await this.adoptLaunchWindows(shell, plan);
            // First-run Setup holds the launch's windows back, as the Mac opens only
            // Setup's: this window shows Setup, and the windows open once it finishes.
            if (plan.setup) setup.current = { entry: plan.setup, plan };
            else await BrowserBoot.reopenLaunchWindows(shell, plan);
        }
        // A development window asked to start in first-run Setup is held for it as
        // the launch's window is, under the identity the core gives that window.
        const held = development ? await development.heldLaunch(core) : null;
        if (held) {
            windowId = held.plan.startupWindowId;
            setup.current = held;
        }
        if (shell && role.opensCoreWindow)
            await QuitPreparation.cancelInterrupted(core, shell, windowId).catch(() => undefined);
        this.requireOpenFrame();
        // A Quick Window browses the workspace of the page it came from.
        const workspaceId = blank
            ? await this.openBorrowedWindow(core, windowId, workspace.workspaceId, blank)
            : (quick?.workspaceId ?? workspace.workspaceId);
        if (!setup.current && role.opensCoreWindow && !role.borrowsSpace) {
            // Ohm's own browser windows are saved windows, which the next launch
            // reopens as they were; the private window and a development window
            // start afresh and are never remembered.
            const saved = shell !== null && role.savesWindow;
            await core.send(
                OpenWindow({
                    windowId,
                    workspaceId,
                    saved,
                    copyingWindowId: null,
                    showingSpaceId: null,
                    showingTabs: [],
                    restoresTabs: saved,
                }),
            );
            const comparison =
                !shell &&
                (import.meta.env.DEV || this.isComparisonBuild) &&
                new URLSearchParams(location.search).has("compare");
            if (shell && launches) await this.presentLaunchChoice(core, workspaceId, windowId);
            // Private browsing opens on a Start Page, as the Mac's private window does.
            if (
                shell &&
                role.startsOnStartPage &&
                !core.state.windows.get(windowId)?.shownTabs.some((tab) => tab.tabId)
            )
                await this.showStartPage(core, workspaceId, windowId);
            if (comparison) {
                const practice = core.state.workspaces.get(workspaceId);
                const first = practice?.order[0];
                if (first) PracticeSession.registerTabs(practice?.spaces.get(first));
                await this.showStartPage(core, workspaceId, windowId);
            }
        }
        this.requireOpenFrame();
        // A standalone Quick Window can be the process's only browsing surface.
        if (shell && (role.isInWindowStack || quick?.windowId === null)) FilterListUpdater.start(core, shell);
        if (shell && role.isInWindowStack) {
            // An installed Ohm updates itself; the launch's window checks on schedule.
            void SoftwareUpdates.shared.start(shell, core, launches, installedBuild);
        }
        // A snapshot session's stand-in reports an installed build, whose updates it answers.
        const standIn = engine?.shellStandIn;
        if (standIn) void SoftwareUpdates.shared.start(standIn, standIn.coreForUpdates(core), false);
        // A window that dims Space colors in the dark draws its first frame with the dimmed paints in.
        const paints = new SpacePaints({ core, shell, appearance, workspaceId });
        await paints.whenReady();
        if (guests) bridge?.comparisonReady();
        const address = new URLSearchParams(location.search);
        const snapshotShell =
            engine && address.has("windowSnapshotShell")
                ? (await import("./dev-engine/WindowSnapshotShell")).WindowSnapshotShell.install(
                      address.has("pageLifecycleSnapshotFixture"),
                  )
                : null;
        this.requireOpenFrame();
        const session = new Session({
            core,
            installedBuild,
            platform: this.configuration.platform,
            appearance,
            faviconColors,
            paints,
            engine,
            guests,
            get shell(): ShellTransport | null {
                return shell ?? (setup.current ? null : (snapshotShell?.transport ?? null));
            },
            workspaceId,
            windowId,
            role,
            shellWindowId,
            quick,
            closing: this.closing,
            setup,
            catalogs,
        });
        if (shell) role.hearClose(new WindowClosing(session, shell));
        if (setup.current || this.restoresSettings(session)) await session.catalogs;
        if (engine && address.has("sessionSnapshotFixture")) {
            const { SessionSnapshotFixture } = await import("./dev-engine/SessionSnapshotFixture");
            SessionSnapshotFixture.install(session);
        }
        if (engine && registeredEngine && address.has("enginePageSnapshotFixture")) {
            const { EnginePageSnapshotFixture } = await import("./dev-engine/EnginePageSnapshotFixture");
            EnginePageSnapshotFixture.install(registeredEngine, session);
        }
        if (engine && registeredEngine && address.has("pageLifecycleSnapshotFixture")) {
            const { PageLifecycleSnapshotFixture } = await import("./dev-engine/PageLifecycleSnapshotFixture");
            engine.pageLifecycleSnapshot = PageLifecycleSnapshotFixture.install(session, registeredEngine);
        }
        return session;
    }

    private requireOpenFrame(): void {
        if (this.closing.current) throw new Error("The window closed during startup.");
    }

    private restoresSettings(session: Session): boolean {
        const { core, workspaceId, windowId } = session;
        const window = core.state.windows.get(windowId);
        if (!window) return false;
        const workspace = core.state.workspaces.get(workspaceId);
        return (
            window.cards.some((cards) =>
                workspace?.spaces
                    .get(cards.spaceId)
                    ?.tabs.some((tab) => tab.nativeView === NativeView.settings && cards.tabIds.includes(tab.id)),
            ) ||
            window.shownTabs.some((shown) =>
                workspace?.spaces
                    .get(shown.spaceId)
                    ?.tabs.some((tab) => tab.id === shown.tabId && tab.nativeView === NativeView.settings),
            )
        );
    }

    // #endregion

    // #region Actions - Window launch

    /**
     * Opens the windows a launch held for Setup once Setup has finished: this
     * window, on the Space Setup finished on, and the others behind it, as the
     * Mac opens the held launch on Setup's frame, not on the startup choice.
     */
    public static async openHeldLaunch(session: Session, showingSpaceId: string | null): Promise<void> {
        const held = session.setup.current;
        if (!held) return;
        // Ohm's own window is a saved window; a development window, whose
        // workspace keeps nothing, starts afresh as it does without Setup.
        await session.core.send(
            OpenWindow({
                windowId: session.windowId,
                workspaceId: session.workspaceId,
                saved: session.shell !== null,
                copyingWindowId: null,
                showingSpaceId,
                showingTabs: [],
                restoresTabs: true,
            }),
        );
        if (session.shell) await BrowserBoot.reopenLaunchWindows(session.shell, held.plan);
        session.setup.current = null;
    }

    /**
     * The launch's frontmost window opens as the person chose: on a Start Page,
     * which the core chooses or opens in the Space the window shows without
     * making it the tab the session remembers, or on the tab it left. Every other
     * window opens on the tab it left, as on the Mac.
     */
    private async presentLaunchChoice(core: OhmKernel, workspaceId: string, windowId: string): Promise<void> {
        const plan = await core.query(
            LaunchPlan({
                workspaceId,
                platform: DevicePlatform.windows,
                environment: LaunchEnvironmentStatics.installed,
            }),
        );
        if (plan.startup === StartupBehavior.showStartPage) await this.showStartPage(core, workspaceId, windowId);
    }

    /** Opens the window’s Start Page if the core permits it. */
    private async showStartPage(core: OhmKernel, workspaceId: string, windowId: string): Promise<void> {
        const spaceId = core.state.windows.get(windowId)?.shownSpaceId;
        if (!spaceId) return;
        await core
            .send(
                ShowStartPage({
                    workspaceId,
                    windowId,
                    spaceId,
                    tabId: crypto.randomUUID(),
                    outsideSplits: false,
                    placesAsNewTab: false,
                }),
            )
            .catch((error: unknown) => {
                if (!(error instanceof CoreRejection)) throw error;
            });
    }

    /**
     * This window takes the identity the core saved the launch's frontmost
     * window by. Answers that identity.
     */
    private async adoptLaunchWindows(shell: ShellTransport, plan: LaunchWindowPlan): Promise<string> {
        await shell.adoptWindow(plan.startupWindowId);
        return plan.startupWindowId;
    }

    /** Brings back the other windows the last launch left open, behind this one, each under the identity the core saved it by. */
    private static async reopenLaunchWindows(shell: ShellTransport, plan: LaunchWindowPlan): Promise<void> {
        for (const id of plan.windowIds) {
            if (id !== plan.startupWindowId) await shell.reopenWindow(id);
        }
    }

    // #endregion

    // #region Actions - Workspaces

    private async openBorrowedWindow(
        core: OhmKernel,
        windowId: string,
        workspaceId: string,
        blank: ShellBlankWindow,
    ): Promise<string> {
        const opened = await core.send(OpenBorrowedWindow({ windowId, workspaceId, ...blank }));
        const borrowed = new OpenedWorkspace().firstIn(opened);
        if (!borrowed) throw new Error(WindowChromeLabel.workspaceNotOpened.text);
        return borrowed.workspaceId;
    }

    /**
     * Opens the workspace a window shows. The session the core keeps in its file
     * opens as it was saved; a file that holds none yet, on a first launch, first
     * takes the session a first install starts with, as the Mac's first launch
     * does when it has no earlier release to carry over. Says whether it had to.
     */
    private async openWorkspace(
        core: OhmKernel,
        kind: WorkspaceKind,
    ): Promise<{ changes: readonly Change[]; created: boolean }> {
        try {
            return { changes: await core.send(OpenWorkspace({ kind, seed: null })), created: false };
        } catch (error) {
            if (!(error instanceof CoreRejection) || !BrowserBoot.noStoredSession.respond(error.rejection)) throw error;
            await core.send(
                AdoptLegacySession({
                    installed: { core: null, wholeGraph: null, history: [], journal: null },
                    seed: null,
                }),
            );
            return { changes: await core.send(OpenWorkspace({ kind, seed: null })), created: true };
        }
    }

    // #endregion
}
