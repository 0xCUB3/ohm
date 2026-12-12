import { untrack } from "svelte";

import {
    type AddressDisplay,
    type AddressLines,
    type BlockedPopupNotice,
    type PageState,
    PreparedCopiedLink,
    type SiteConnectionReading,
    type SpaceState,
    type TabState,
} from "@ohm/contracts";

import type { Session } from "../../Session";
import { SpaceAccess } from "../../spaces/SpaceAccess";
import { WindowClipboard } from "../../WindowClipboard";
import { BlockedPopups, type PagePopupNotice } from "../BlockedPopups";
import { WindowPrompts } from "../prompts/WindowPrompts.svelte";
import { ReaderModeControl } from "../ReaderMode/ReaderModeControl";
import { SiteControlsPopover, type SiteControlsPopoverSource } from "../SiteControl/SiteControlsPopover.svelte";
import { WindowCommands } from "../WindowCommands";
import { PageAddressLoads } from "./PageAddressLoads.svelte";

/** Reactive inputs supplied to the sidebar or card address bar. */
export interface PageAddressSource {
    readonly space: SpaceState;
    readonly page: PageState | null;
    readonly tab: TabState | undefined;
    readonly focused: boolean;
    readonly activate: (() => void) | undefined;
}

/** The live site security and Site Controls trigger state handed to `AddressField`. */
export interface AddressSiteSummary {
    readonly connection: SiteConnectionReading | null;
    readonly reviewCertificate: () => void;
    readonly open: boolean;
    readonly notice: BlockedPopupNotice | null;
    /** Whether a permission request waits in Site Controls, which the trigger marks. */
    readonly waiting: boolean;
    readonly controls: SiteControlsPopover;
}

/**
 * Coordinates the address field's locked-Space redaction, core connection
 * reading, blocked-popup notice, and `SiteControlsPopover` lifecycle.
 */
export class PageAddressModel implements SiteControlsPopoverSource {
    // #region Variables

    private readonly session: Session;
    private readonly source: PageAddressSource;
    private readonly loads: PageAddressLoads | undefined;

    /** The popover controller preparing Site Controls answers and certificate review. */
    public readonly popover: SiteControlsPopover;

    /** The Reader command belongs to the live, unlocked address this field shows. */
    public readonly reader = $derived.by(() => {
        const page = this.source.page;
        const context = WindowCommands.of(this.session)?.context;
        return page && context && !this.shownLocked ? new ReaderModeControl(this.session, context, page.id) : null;
    });

    /** Whether the Space this address belongs to is currently locked. */
    public readonly shownLocked = $derived.by(() => {
        this.session.coreVersion;
        return SpaceAccess.shared.isLocked(this.session.core, this.source.space);
    });

    /** The live or error-document page eligible for Site Controls, or null when locked. */
    public readonly siteControlPage = $derived.by<PageState | null>(() => {
        const page = this.source.page;
        return !this.shownLocked && (page?.live.url || page?.siteControlDocument?.isErrorPage) ? page : null;
    });

    /** The address field's action for a deferred password candidate. */
    public readonly savePassword = $derived.by(() => {
        if (!this.source.focused || this.shownLocked) return null;
        return WindowPrompts.of(this.session)?.login.reofferForPage(this.source.page?.id ?? null) ?? null;
    });

    /** Whether Site Controls may currently open for this address field, memoized for the popover effect. */
    private readonly canOpenSiteControls = $derived.by(() => this.source.focused && Boolean(this.siteControlPage));

    /** The page exposed to `SiteControlsPopover` (`SiteControlsPopoverSource.page`). */
    public get page(): PageState | null {
        return this.siteControlPage;
    }

    /** Whether `SiteControlsPopover` may open (`SiteControlsPopoverSource.canOpen`). */
    public get canOpen(): boolean {
        return this.canOpenSiteControls;
    }

    /** The blocked-popup notice for `siteControlPage`, if any. */
    public readonly popupNotice = $derived.by<PagePopupNotice | null>(() => {
        const page = this.siteControlPage;
        return page ? BlockedPopups.shared.notice(this.session.core, page.id) : null;
    });

    /** The formatted address lines displayed in the address field, or null when locked. */
    public get displayAddress(): AddressLines | null {
        if (this.shownLocked) return null;
        return this.source.page?.live.displayAddress ?? this.source.tab?.displayAddress ?? null;
    }

    /** The address's path where the device's address display shows one, else null (`AddressDisplay.showsPath`). */
    public get displayRoute(): string | null {
        return this.addressDisplay.showsPath ? (this.displayAddress?.route ?? null) : null;
    }

    /** Whether the path stands beside the site on one line rather than under it (`AddressDisplay.stacksPath`). */
    public get inlinesRoute(): boolean {
        return !this.addressDisplay.stacksPath;
    }

    private get addressDisplay(): AddressDisplay {
        return this.session.appearance.current.address.display;
    }

    /** The address this field shows, including a pending or failed navigation. */
    private get copyableUrl(): string | null {
        const page = this.source.page;
        if (
            !this.session.appearance.current.address.showsCopyUrlButton ||
            this.shownLocked ||
            page?.spaceId !== this.source.space.id
        ) {
            return null;
        }
        return this.address || null;
    }

    public get offersCopyUrl(): boolean {
        return Boolean(this.copyableUrl);
    }

    /** The raw address string for accessibility and swap detection. */
    public get address(): string {
        if (this.shownLocked) return "";
        const live = this.source.page?.live;
        return live?.address ?? live?.url ?? this.source.tab?.url ?? "";
    }

    /** Whether the address reads as secure. */
    public get secure(): boolean {
        if (this.shownLocked) return false;
        const live = this.source.page?.live;
        if (live) return live.security.isSecure;
        return (this.source.tab?.url ?? "").toLowerCase().startsWith("https:");
    }

    /** Whether the shown page is currently loading. */
    public get loading(): boolean {
        return !this.shownLocked && Boolean(this.source.page?.live.isLoading);
    }

    /** The length of the address fill, as a fraction of the field. */
    public get progress(): number {
        const page = this.source.page;
        return page && !this.shownLocked ? (this.loads?.fill(page) ?? 0) : 0;
    }

    /** Whether the Site Controls popover should be rendered now. */
    public get showsSiteControlPanel(): boolean {
        return Boolean(this.siteControlPage && this.popover.prepared);
    }

    /** The live site connection reading and Site Controls trigger details, or null. */
    public get addressSite(): AddressSiteSummary | null {
        if (!this.siteControlPage) return null;
        return {
            connection: this.popover.reading,
            reviewCertificate: () => this.popover.certificate.review(),
            open: Boolean(this.popover.prepared),
            notice: this.popupNotice?.presentation ?? null,
            waiting: this.popover.waiting !== null,
            controls: this.popover,
        };
    }

    // #endregion

    // #region Constructors

    /** Creates the address model and binds `SiteControlsPopover` to its memoized page and openability. */
    public constructor(session: Session, source: PageAddressSource) {
        this.session = session;
        this.source = source;
        this.loads = PageAddressLoads.withinWindow();
        this.popover = untrack(() => new SiteControlsPopover(session, this));
    }

    // #endregion

    // #region Actions - Controls

    public reofferPassword(): void {
        if (this.savePassword) WindowPrompts.of(this.session)?.login.choose(this.savePassword.handle);
    }

    public async copyUrl(): Promise<void> {
        const url = this.copyableUrl;
        if (!url) return;
        const link = await this.session.core.query(PreparedCopiedLink({ url, title: null }));
        new WindowClipboard(this.session.shell).copyLinks([link]);
    }

    /** Activates the address bar via its caller-provided override or by opening the location palette. */
    public activateAddress(): void {
        if (this.source.activate) {
            this.source.activate();
            return;
        }
        WindowCommands.of(this.session)?.palette.openLocation(null);
    }

    // #endregion
}
