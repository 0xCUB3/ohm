import { untrack } from "svelte";

import {
    EnginePresentationResponder,
    ExtensionSidePanelStep,
    HasSidePanel,
    type OpenExtensionSidePanel,
    PageExtensions,
    PagePhase,
    type PageState,
    SharesExtensionSidePanel,
    SidebarChromeLabel,
    SidePanelRequest,
    type SidePanelRequested,
    TextFormat,
} from "@ohm/contracts";
import type { ShellSidePanel } from "@ohm/core-client";

import type { Session } from "../../Session";
import { SpaceAccess } from "../../spaces/SpaceAccess";
import { WindowNotices } from "../../WindowNotices";
import type { WindowContents } from "../WindowContents.svelte";
import { SidePanelWidth } from "./SidePanelWidth.svelte";

// #region Types

interface ShownPanel {
    readonly focusedPageId: string;
    readonly surface: ShellSidePanel;
}

// #endregion

/** Presents the engine's panels for this window, as BrowserExtensionSidePanelHost does. */
export class WindowExtensionPanels extends EnginePresentationResponder {
    // #region Static Variables

    private static readonly enablementRetryDelays = [100, 250, 600];

    // #endregion

    // #region Variables

    private readonly session: Session;
    private readonly contents: WindowContents;
    public readonly width = new SidePanelWidth();
    private revision = $state(0);
    private shown = $state.raw<ShownPanel | null>(null);
    private pending = Promise.resolve();

    private get focusedPage(): PageState | null {
        const { page, space } = this.contents;
        return space && page?.phase === PagePhase.live && !SpaceAccess.shared.isLocked(this.session.core, space)
            ? page
            : null;
    }

    public get panel(): ShellSidePanel | null {
        const shown = this.shown;
        return shown && shown.focusedPageId === this.focusedPage?.id ? shown.surface : null;
    }

    public get label(): string {
        return TextFormat.shared.format(SidebarChromeLabel.extensionSidePanel.text, [this.panel?.title ?? ""]);
    }

    // #endregion

    // #region Constructors

    public constructor(session: Session, contents: WindowContents) {
        super();
        this.session = session;
        this.contents = contents;
        $effect(() => {
            const { shell, platform } = session;
            if (!shell || !platform.supportsExtensionSidePanels) return;
            shell.onSidePanelsChanged = () => (this.revision += 1);
            return () => {
                shell.onSidePanelsChanged = undefined;
            };
        });
        $effect(() => {
            if (!session.shell || !session.platform.supportsExtensionSidePanels) return;
            const pageId = this.focusedPage?.id;
            this.revision;
            if (!pageId) return;

            let current = true;
            untrack(() => {
                void this.panelFor(pageId)
                    .then((surface) => {
                        if (current && this.focusedPage?.id === pageId)
                            this.shown = surface ? { focusedPageId: pageId, surface } : null;
                    })
                    .catch(() => undefined);
            });
            return () => {
                current = false;
            };
        });
    }

    // #endregion

    // #region Actions - Requests

    public open(action: OpenExtensionSidePanel): void {
        const page = this.focusedPage;
        if (page?.spaceId === action.spaceId) this.enqueue(page.id, action.extensionId, SidePanelRequest.Open);
    }

    public override sidePanelRequested(report: SidePanelRequested): void {
        this.enqueue(report.pageId, report.extensionId, report.request);
    }

    public close(panel: ShellSidePanel): void {
        this.pending = this.pending
            .then(async () => this.session.shell?.closeSidePanel(panel.pageId, panel.extensionId))
            .catch(() => undefined);
    }

    private enqueue(pageId: string, extensionId: string, request: SidePanelRequest): void {
        if (!this.session.platform.supportsExtensionSidePanels) return;
        this.pending = this.pending.then(() => this.take(pageId, extensionId, request)).catch(() => undefined);
    }

    private async take(pageId: string, extensionId: string, request: SidePanelRequest): Promise<void> {
        const { shell, core } = this.session;
        if (!shell || !this.hosts(pageId)) return;
        const previous = await this.panelFor(pageId);
        const step = await core.query(
            ExtensionSidePanelStep({ request, isShowing: previous?.extensionId === extensionId }),
        );
        if (step.closes && previous) await shell.closeSidePanel(previous.pageId, previous.extensionId);
        if (step.opens) await this.present(pageId, extensionId);
    }

    private async present(pageId: string, extensionId: string): Promise<void> {
        const { shell } = this.session;
        if (!shell) return;
        for (const delay of [0, ...WindowExtensionPanels.enablementRetryDelays]) {
            if (delay) await new Promise<void>((resolve) => setTimeout(resolve, delay));
            if (!this.hosts(pageId)) return;
            if (await shell.openSidePanel(pageId, extensionId)) return;
        }
        if (this.focusedPage?.id === pageId) {
            WindowNotices.shared.post({
                message: SidebarChromeLabel.sidePanelUnavailable.text,
                symbol: "sidebar.right",
            });
        }
    }

    // #endregion

    // #region Actions - Focus

    private async panelFor(pageId: string): Promise<ShellSidePanel | null> {
        const { shell, core } = this.session;
        if (!shell || !this.hosts(pageId)) return null;
        const carried = this.focusedPage?.id === pageId ? this.shown?.surface : null;
        const own = await shell.sidePanelForPage(pageId);
        if (own || !carried || !this.hosts(carried.pageId)) return own;
        if (carried.pageId === pageId) return null;

        const openingProfileId = this.profileOf(carried.pageId);
        const focusedProfileId = this.profileOf(pageId);
        if (openingProfileId !== focusedProfileId) return null;
        const [previous, openingScope, focusedScope] = await Promise.all([
            shell.sidePanelForPage(carried.pageId),
            core.request(HasSidePanel({ pageId: carried.pageId, extensionId: carried.extensionId })),
            core.request(HasSidePanel({ pageId, extensionId: carried.extensionId })),
        ]);
        if (previous?.extensionId !== carried.extensionId) return null;
        const follows = await core.query(
            SharesExtensionSidePanel({ openingProfileId, focusedProfileId, openingScope, focusedScope }),
        );
        return follows ? previous : null;
    }

    private profileOf(pageId: string): string | null {
        const page = this.session.state.pages.get(pageId);
        return this.contents.spaces.find((space) => space.id === page?.spaceId)?.profileId ?? null;
    }

    private hosts(pageId: string): boolean {
        const page = this.session.state.pages.get(pageId);
        const space = this.contents.spaces.find((candidate) => candidate.id === page?.spaceId);
        return (
            !!page?.tabId &&
            page.workspaceId === this.session.workspaceId &&
            !!space &&
            !SpaceAccess.shared.isLocked(this.session.core, space)
        );
    }

    /** The action artwork that shares the panel's extension profile. */
    public async icon(panel: ShellSidePanel): Promise<Uint8Array | null> {
        const { actions } = await this.session.core.request(PageExtensions({ pageId: panel.pageId }));
        return actions.find((action) => action.id === panel.extensionId)?.icon ?? null;
    }

    // #endregion
}
