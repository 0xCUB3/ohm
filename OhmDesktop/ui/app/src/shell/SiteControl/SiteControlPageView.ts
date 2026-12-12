import type { Snippet } from "svelte";

import { SiteControlLabel } from "@ohm/contracts";

// #region Types

/** The bodies the panel renders from its live Site Controls answer. */
export interface SiteControlPageBodies {
    readonly moreActions: Snippet;
    readonly connection: Snippet;
    readonly extensions: Snippet;
    readonly blocking: Snippet;
    readonly permissions: Snippet;
    readonly siteData: Snippet;
    readonly downloads: Snippet;
}

// #endregion

/** Pairs the core's Site Controls destinations with their desktop presentation. */
export class SiteControlPageView {
    // #region Static Variables

    private static readonly all = [
        new SiteControlPageView(SiteControlLabel.moreActions, "moreActions", true),
        new SiteControlPageView(SiteControlLabel.connection, "connection"),
        new SiteControlPageView(SiteControlLabel.extensions, "extensions"),
        new SiteControlPageView(SiteControlLabel.blocking, "blocking"),
        new SiteControlPageView(SiteControlLabel.permissions, "permissions"),
        new SiteControlPageView(SiteControlLabel.siteData, "siteData"),
        new SiteControlPageView(SiteControlLabel.downloads, "downloads"),
    ];

    // #endregion

    // #region Variables

    public readonly label: SiteControlLabel;
    public readonly canEdit: boolean;
    public readonly scrolls: boolean;
    private readonly body: keyof SiteControlPageBodies;

    // #endregion

    // #region Constructors

    private constructor(label: SiteControlLabel, body: keyof SiteControlPageBodies, canEdit = false) {
        this.label = label;
        this.body = body;
        this.canEdit = canEdit;
        this.scrolls = !canEdit;
    }

    // #endregion

    // #region Actions - Presentation

    public static of(label: SiteControlLabel): SiteControlPageView | null {
        return SiteControlPageView.all.find((page) => page.label === label) ?? null;
    }

    public view(bodies: SiteControlPageBodies): Snippet {
        return bodies[this.body];
    }

    // #endregion
}
