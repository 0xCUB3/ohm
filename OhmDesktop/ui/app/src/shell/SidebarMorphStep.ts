import { motion as tokens, type Spring } from "@ohm/design";

import { SidebarPresentation } from "./SidebarPresentation";

/** The sidebar phases of BrowserRootModel, with the page reservation changed at a phase boundary. */
export class SidebarMorphStep {
    // #region Static Variables

    public static readonly attach = new SidebarMorphStep(
        SidebarPresentation.docked,
        tokens.sidebarDockAttachment,
        true,
    );

    public static readonly approach = new SidebarMorphStep(
        SidebarPresentation.floating,
        tokens.sidebarDockApproach,
        true,
        tokens.sidebarDockApproach,
        SidebarMorphStep.attach,
    );

    public static readonly openToDock = new SidebarMorphStep(
        SidebarPresentation.floating,
        tokens.sidebarReveal,
        null,
        tokens.sidebarDockApproach,
        SidebarMorphStep.attach,
    );

    public static readonly undock = new SidebarMorphStep(
        SidebarPresentation.floating,
        tokens.sidebarDrawer,
        null,
        tokens.sidebarDrawer,
    );

    public static readonly reveal = new SidebarMorphStep(SidebarPresentation.floating, tokens.sidebarReveal);
    public static readonly retreat = new SidebarMorphStep(SidebarPresentation.collapsed, tokens.sidebarRetreat);

    // #endregion

    // #region Variables

    /** Whether the current toggle intends to dock, even while the card is still floating. */
    public get docks(): boolean {
        return this.presentation.isDocked || this.next !== null;
    }

    /** Whether the sidebar is changing its seat, rather than revealing or retreating. */
    public get morphsDock(): boolean {
        return this.docks || this.handoff !== null;
    }

    // #endregion

    // #region Constructors

    private constructor(
        public readonly presentation: SidebarPresentation,
        public readonly spring: Spring,
        public readonly reservesPage: boolean | null = null,
        public readonly handoff: Spring | null = null,
        public readonly next: SidebarMorphStep | null = null,
    ) {}

    // #endregion
}
