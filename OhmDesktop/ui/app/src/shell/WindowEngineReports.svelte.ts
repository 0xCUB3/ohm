import { untrack } from "svelte";

import {
    type ContentMessagePosted,
    EnginePresentationResponder,
    type PageCaptured,
    type PageNavigationCommitted,
    type PeekRequested,
    readEnginePresentation,
    WireReader,
} from "@ohm/contracts";
import type { ShellLinkBounds } from "@ohm/core-client";

import { ExtensionStore } from "../ExtensionStore";
import type { Session } from "../Session";
import { PageStills } from "../spaces/PageStills";
import type { TabPictures } from "../switcher/TabPictures";
import { BlockedPopups } from "./BlockedPopups";
import { DeveloperCaptures } from "./DeveloperTools/DeveloperCaptures";
import { DeveloperTools } from "./DeveloperTools/DeveloperTools";
import { PageCosmetics } from "./ElementBlocking/PageCosmetics.svelte";
import { PageExports } from "./PageExports";
import { PeekPaintMessage } from "./PeekPaintMessage";
import { PageAddressLoads } from "./Sidebar/PageAddressLoads.svelte";
import { PageMediaSessions } from "./TabStatus/PageMediaSessions.svelte";
import { PageTabSharing } from "./TabStatus/PageTabSharing.svelte";
import type { WindowFindPages } from "./WindowFindPages.svelte";
import type { WindowLinkHover } from "./WindowLinkHover.svelte";
import type { WindowPeek } from "./WindowPeek.svelte";
import { WindowWebNotifications } from "./WindowWebNotifications.svelte";

// #region Types

/** The window whose shell and workspace supply these reports. */
interface EngineReportSource {
    readonly session: Session;
}

// #endregion

/** Routes shell page reports and applies saved pop-up permissions to the current documents. */
export class WindowEngineReports extends EnginePresentationResponder<ShellLinkBounds | null> {
    // #region Variables

    /** The window's find bars, which receive each presentation. */
    private readonly pageFinds: WindowFindPages;

    /** The window's per-page link hover preview state. */
    private readonly linkHover: WindowLinkHover;

    /** Owns the window's Peek and its readiness. */
    private readonly windowPeek: WindowPeek;

    /** Receives completed stills for the window's tabs. */
    private readonly pictures: TabPictures;

    /** Receives page load and first-paint reports for chrome. */
    private readonly addressLoads: PageAddressLoads;
    private readonly notifications: WindowWebNotifications;

    /** What else follows every report: the window's failed pages and engine bars. */
    private readonly followers: readonly EnginePresentationResponder[];

    // #endregion

    // #region Constructors

    /** Listens for the window's shell reports and follows its documents' pop-up decisions. */
    public constructor(
        source: EngineReportSource,
        pageFinds: WindowFindPages,
        linkHover: WindowLinkHover,
        windowPeek: WindowPeek,
        pictures: TabPictures,
        followers: readonly EnginePresentationResponder[],
    ) {
        super();
        this.pageFinds = pageFinds;
        this.linkHover = linkHover;
        this.windowPeek = windowPeek;
        this.pictures = pictures;
        this.followers = followers;
        this.addressLoads = new PageAddressLoads();
        this.notifications = new WindowWebNotifications(source.session);
        $effect(() => {
            const session = source.session;
            return session.engine?.peekSnapshot?.attach(session, this);
        });
        $effect(() => {
            const shell = source.session.shell;
            if (!shell) return;
            shell.onPresentation = (bytes, bounds) => this.present(source.session, bytes, bounds);
            return () => {
                shell.onPresentation = undefined;
            };
        });
        $effect(() => {
            const model = source.session.state;
            const live = [...model.pages.values()].filter((page) => page.phase.holdsEnginePage);
            untrack(() => {
                const { session } = source;
                if (!session.shell) return;
                const pages = live.filter((candidate) => candidate.workspaceId === session.workspaceId);
                BlockedPopups.shared.synchronizePages(session.core, pages, model.sitePermissionRevision);
                PageMediaSessions.shared.follow(session.core, session.workspaceId, live);
            });
        });
    }

    // #endregion

    // #region Actions - Presenting

    /** Fans out one decoded shell report in the window's presentation order. */
    private present(session: Session, bytes: Uint8Array, bounds: ShellLinkBounds | null): void {
        const presentation = readEnginePresentation(new WireReader(bytes));
        this.pageFinds.presented(presentation);
        this.linkHover.presented(presentation);
        this.respond(presentation, bounds);
        this.addressLoads.respond(presentation);
        this.notifications.respond(presentation);
        PageExports.shared.respond(presentation);
        DeveloperTools.of(session).respond(presentation);
        PageCosmetics.of(session)?.respond(presentation);
        for (const follower of this.followers) follower.respond(presentation);
        // The host sends page reports to each shell. Observe media only for
        // the pages this workspace owns, so private metadata stays there.
        if (
            "pageId" in presentation &&
            session.core.state.pages.get(presentation.pageId)?.workspaceId === session.workspaceId
        )
            PageMediaSessions.shared.respond(presentation, session.core);
        PageTabSharing.shared.respond(presentation);
        ExtensionStore.shared.presented(session, presentation);
        void BlockedPopups.shared.respond(presentation, session);
    }

    /** Marks a committed Peek navigation. */
    public override pageNavigationCommitted(report: PageNavigationCommitted): void {
        this.windowPeek.committed(report.pageId);
    }

    /** Marks a Peek as painted when its isolated main frame acknowledges first paint. */
    public override contentMessagePosted(report: ContentMessagePosted): void {
        if (PeekPaintMessage.firstContentfulPaint.matches(report)) this.windowPeek.painted(report.pageId);
    }

    /** Presents a request to open a link over its source card. */
    public override peekRequested(report: PeekRequested, bounds: ShellLinkBounds | null = null): void {
        this.windowPeek.requested(report, bounds);
    }

    /** Gives a captured still to both picture stores. */
    public override pageCaptured(report: PageCaptured): void {
        DeveloperCaptures.shared.pageCaptured(report);
        this.pictures.received(report);
        PageStills.shared.received(report);
    }

    // #endregion
}
