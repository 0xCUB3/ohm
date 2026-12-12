import {
    EngineKind,
    type ExtensionAction,
    ExtensionActionMenu,
    HasSidePanel,
    SidePanelScope,
    type SpaceState,
} from "@ohm/contracts";

import type { Session } from "../../Session";
import type { CoreMenuPresenter } from "../ContextMenu/CoreMenuPresenter";

/**
 * The menu of an extension's action, right-clicked on its button, as the
 * core answers it (`ExtensionActionMenu`) after the Mac's
 * `ChromiumExtensionStore.presentMenu`: its settings, pinning it to the
 * sidebar, turning it off or on, managing it, and removing it.
 */
export class ExtensionActionMenus {
    // #region Variables

    private readonly session: Session;
    private readonly menus: CoreMenuPresenter;

    // #endregion

    // #region Constructors

    public constructor(session: Session, menus: CoreMenuPresenter) {
        this.session = session;
        this.menus = menus;
    }

    // #endregion

    // #region Actions - Menus

    /** Shows `action`'s menu in `space` where `event`, a right click, happened. */
    public async open(
        event: MouseEvent,
        space: SpaceState,
        action: ExtensionAction,
        currentPage: () => string | null,
    ): Promise<void> {
        event.preventDefault();
        event.stopPropagation();
        const target = event.currentTarget;
        const point = { clientX: event.clientX, clientY: event.clientY, label: action.name };
        const pageId = currentPage();
        const offersSidePanel = await this.offersSidePanel(pageId, action.id);
        await this.menus.open(
            point,
            ExtensionActionMenu({
                windowId: this.session.windowId,
                spaceId: space.id,
                engine: EngineKind.chromium,
                extensionId: action.id,
                isPinned: action.pinned,
                offersSidePanel,
            }),
            {
                get isCurrent() {
                    return target instanceof Element && target.isConnected && currentPage() === pageId;
                },
            },
        );
    }

    private async offersSidePanel(pageId: string | null, extensionId: string): Promise<boolean> {
        const { core, platform, quick, shell } = this.session;
        if (!pageId || !shell || quick || !platform.supportsExtensionSidePanels) return false;
        const scope = await core.request(HasSidePanel({ pageId, extensionId })).catch(() => SidePanelScope.Unavailable);
        return scope !== SidePanelScope.Unavailable;
    }

    // #endregion
}
