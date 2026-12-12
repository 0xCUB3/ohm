import { untrack } from "svelte";

import {
    type CommandContext,
    type CopiedLink,
    type ExtensionAction,
    PageExtensions,
    type SiteConnectionReading,
    SiteControls,
    type SiteControlsContent,
    ToastNotice,
} from "@ohm/contracts";
import { CoreFailure, CoreRejection } from "@ohm/core-client";

import { PointerPress } from "../../core/PointerPress";
import { PreparedAnswer } from "../../core/PreparedAnswer";
import { SpecialKey } from "../../core/SpecialKey";
import type { Session } from "../../Session";
import { WindowNotices } from "../../WindowNotices";
import type { WaitingPermission } from "../prompts/WaitingPermission";
import { WindowPrompts } from "../prompts/WindowPrompts.svelte";
import { WindowCommands } from "../WindowCommands";
import { AcceptedSiteAction } from "./AcceptedSiteAction";
import { SiteCertificate, type SiteCertificateSource } from "./SiteCertificate.svelte";
import { type QrCodeRequest, SiteControlsRequests } from "./SiteControlsRequests.svelte";

// #region Types

/** The page and focus the address field currently presents. */
export interface SiteControlsPopoverSource extends SiteCertificateSource {
    readonly canOpen: boolean;
}

// #endregion

/**
 * Prepares Site Controls before showing it and keeps the address lock on the
 * same classifier. A permission request the page makes opens it on its own,
 * waiting under its header, as the Mac's `BrowserSiteControlButton` opens
 * its popover for one (lines 57-64, 71-78); opened that way it leaves the
 * keyboard where it was, so no key meant for the page reaches the request,
 * and it closes again once the request is answered unless the person opened
 * it (lines 58-60, 65-67).
 */
export class SiteControlsPopover {
    // #region Variables

    private readonly session: Session;
    private readonly source: SiteControlsPopoverSource;
    private readonly pageId: string | null;
    private generation: number;
    private opening: boolean;
    /** The waiting request Site Controls last opened for, or null. */
    private request: string | null;
    /** Whether the open Site Controls were opened for a request rather than by the person. */
    private openedForRequest: boolean;

    /** The trigger's gesture and the visible request at its start. */
    private readonly triggerPress = new PointerPress();
    private triggerRequest: string | null = null;

    /** The shared native certificate handle. */
    public readonly certificate: SiteCertificate;

    /** The platform's page-action slot for the prepared first frame. */
    public preparedExtensions: readonly ExtensionAction[];

    /** The prepared first frame, only present while the popover is open. */
    public prepared: PreparedAnswer<SiteControls> | null;

    /** The link the panel shows as a QR code in place of its controls, or null on its first page. */
    private qr = $state.raw<QrCodeRequest | null>(null);

    public get qrLink(): CopiedLink | null {
        void this.session.coreVersion;
        const qr = this.qr;
        return qr && new AcceptedSiteAction(this.session.core, qr.target).isCurrent ? qr.link : null;
    }

    /** The permission request waiting on the address field's page, which the panel shows under its header. */
    public get waiting(): WaitingPermission | null {
        const pageId = this.pageId;
        return pageId ? (WindowPrompts.of(this.session)?.permissionOn(pageId) ?? null) : null;
    }

    /** Uses the published reading for the platform's current certificate fact. */
    public get reading(): SiteConnectionReading | null {
        const document = this.source.page?.siteControlDocument;
        if (!document) return null;
        return this.certificate.hasCertificate ? document.withCertificate : document.withoutCertificate;
    }

    // #endregion

    // #region Constructors

    /** Follows the address field's current page. */
    public constructor(session: Session, source: SiteControlsPopoverSource) {
        this.session = session;
        this.source = source;
        this.generation = 0;
        this.opening = false;
        this.request = null;
        this.openedForRequest = false;
        this.pageId = $derived(this.source.page?.id ?? null);
        this.preparedExtensions = [];
        this.prepared = $state.raw(null);
        this.certificate = new SiteCertificate(session, source);
        $effect(() => {
            void this.pageId;
            void this.source.canOpen;
            untrack(() => this.close());
        });
        $effect(() => {
            const request = this.waiting?.promptId ?? null;
            const canOpen = this.source.canOpen;
            untrack(() => this.follow(request, canOpen));
        });
        const requests = SiteControlsRequests.of(session);
        $effect(() => {
            void requests.qrCode;
            const pageId = this.pageId;
            const canOpen = this.source.canOpen;
            untrack(() => this.openQrCode(requests, pageId, canOpen));
        });
    }

    // #endregion

    // #region Actions - Presenting

    /** Captures the visible request when a primary press starts on the trigger. */
    public beginToggle(event: PointerEvent): void {
        if (!event.isPrimary || event.button !== 0) return;
        this.triggerRequest = this.visibleRequest();
        this.triggerPress.begin(event);
    }

    /** A release on the trigger can act only on the request that was visible at the press. */
    public finishToggle(event: PointerEvent): void {
        if (this.triggerPress.end(event)) this.toggle(this.triggerRequest);
    }

    /** A fresh activation key can act on the request visible at keydown. */
    public toggleFromKey(event: KeyboardEvent): void {
        if (!SpecialKey.returnKey.matches(event) && !SpecialKey.space.matches(event)) return;
        event.preventDefault();
        if (!event.repeat && !event.isComposing) this.toggle(this.visibleRequest());
    }

    /** An activation without a recorded press can still open Site Controls. */
    public toggleFromActivation(event: MouseEvent): void {
        if (event.detail === 0) this.toggle(null);
    }

    /** Opens after a coherent core answer or closes the surface this gesture saw. */
    private toggle(request: string | null): void {
        if (this.prepared || this.opening) {
            this.dismiss(request);
            return;
        }
        if (!this.source.canOpen) return;
        void this.prepare(++this.generation);
    }

    /**
     * Follows the request waiting on the page, `request`: a new one opens Site
     * Controls where they can open, and one answered closes what it opened.
     */
    private follow(request: string | null, canOpen: boolean): void {
        if (!request) {
            if (this.openedForRequest) this.close();
            this.request = null;
            return;
        }
        if (!canOpen || request === this.request) return;
        this.request = request;
        if (this.prepared || this.opening) return;
        this.openedForRequest = true;
        void this.prepare(++this.generation);
    }

    /**
     * Takes a QR code the window was asked to show for this page, opening
     * Site Controls on it as the Mac's `takeSiteControlsRequest(for:)` does.
     */
    private openQrCode(requests: SiteControlsRequests, pageId: string | null, canOpen: boolean): void {
        if (!pageId || !canOpen) return;
        const qr = requests.takeQrCode(pageId);
        if (!qr || !new AcceptedSiteAction(this.session.core, qr.target).isCurrent) return;
        this.qr = qr;
        this.openedForRequest = false;
        if (this.prepared || this.opening) return;
        void this.prepare(++this.generation);
    }

    /** Goes back from the QR code to the panel's controls. */
    public showControls(): void {
        this.qr = null;
    }

    /** The request drawn in the current panel, if one has reached the screen. */
    private visibleRequest(): string | null {
        const request = this.waiting?.promptId;
        const rendered = document.querySelector<HTMLElement>(".site-control-panel [data-prompt-id]");
        return this.prepared && rendered?.dataset.promptId === request ? (request ?? null) : null;
    }

    /** Puts the panel away only if its current request was visible when the gesture began. */
    private dismiss(request: string | null): void {
        if (this.qrLink && request === null) {
            this.close();
            return;
        }
        const waiting = this.waiting;
        if (waiting && waiting.promptId !== request) return;
        if (this.source.canOpen && waiting && this.session.core.state.prompts.has(waiting.promptId)) waiting.dismiss();
        this.close();
    }

    /** A fresh Escape puts Site Controls away where a menu is not taking the keyboard. */
    public keyDown(event: KeyboardEvent, menuOpen: boolean): void {
        if (
            event.defaultPrevented ||
            !SpecialKey.escape.matches(event) ||
            event.repeat ||
            event.isComposing ||
            menuOpen
        )
            return;
        event.preventDefault();
        event.stopPropagation();
        this.dismiss(this.visibleRequest());
    }

    /** Outside clicks dismiss the request visible at the press, once released outside the panel. */
    public clickAway(event: PointerEvent, menuOpen: boolean): void {
        const target = event.target;
        if (!event.isPrimary || event.button !== 0 || menuOpen || !(target instanceof Element)) return;
        if (target.closest(".site-control-panel, .site-control-trigger, .current-tabs-clear, .space-header-actions"))
            return;
        if (
            target.closest(
                ".tab-row:not(.selected), .pinned-tile:not(.selected), .row-close, [data-space], .page-column:not(.focused), .window-control.close",
            )
        ) {
            this.close();
            return;
        }
        const request = this.visibleRequest();
        const generation = this.generation;
        const tracking = new AbortController();
        const options = { capture: true, signal: tracking.signal };
        window.addEventListener("pointerdown", () => tracking.abort(), options);
        window.addEventListener("blur", () => tracking.abort(), { signal: tracking.signal });
        window.addEventListener(
            "pointercancel",
            (cancellation) => {
                if (cancellation.pointerId === event.pointerId) tracking.abort();
            },
            options,
        );
        window.addEventListener(
            "pointerup",
            (release) => {
                if (release.pointerId !== event.pointerId) return;
                tracking.abort();
                const hit = document.elementFromPoint(release.clientX, release.clientY);
                if (
                    release.button === 0 &&
                    this.generation === generation &&
                    hit &&
                    target.contains(hit) &&
                    !hit.closest(".site-control-panel, .site-control-trigger")
                )
                    this.dismiss(request);
            },
            options,
        );
    }

    /** Discards the pending or displayed answer. */
    public close(): void {
        this.generation++;
        this.opening = false;
        this.openedForRequest = false;
        this.prepared = null;
        this.preparedExtensions = [];
        this.qr = null;
    }

    /** The address field's page as the window's existing page commands see it. */
    public context(pageId: string): CommandContext | null {
        return WindowCommands.of(this.session)?.context.forPage(pageId) ?? null;
    }

    /** The query the open surface keeps current while it is mounted. */
    public question(): SiteControls | null {
        return this.pageId
            ? SiteControls({
                  windowId: this.session.windowId,
                  pageId: this.pageId,
                  hasCertificate: this.certificate.hasCertificate,
                  pageFacts: this.context(this.pageId)?.pageFacts ?? null,
              })
            : null;
    }

    /** Confirms a held answer is still for a page this window shows. */
    public canShow(content: SiteControlsContent): boolean {
        void this.session.coreVersion;
        return (
            this.source.canOpen &&
            content.target.pageId === this.pageId &&
            new AcceptedSiteAction(this.session.core, content.target).isCurrent
        );
    }

    /** Retries an invalidated preparation while the same open is still pending. */
    private async prepare(generation: number): Promise<void> {
        this.opening = true;
        try {
            while (this.generation === generation) {
                const question = this.question();
                if (!question) return;
                const prepared = await PreparedAnswer.ask(this.session.core, question);
                if (this.generation !== generation) return;
                if (prepared.isStale || question.hasCertificate !== this.certificate.hasCertificate) continue;
                if (!this.canShow(prepared.answer)) return;
                const version = this.session.core.state.version;
                const extensions = await this.extensionActions(prepared.answer);
                if (this.generation !== generation) return;
                if (
                    this.session.core.state.version !== version ||
                    question.hasCertificate !== this.certificate.hasCertificate
                )
                    continue;
                if (this.canShow(prepared.answer)) {
                    this.preparedExtensions = extensions;
                    this.prepared = prepared;
                }
                return;
            }
        } catch (error) {
            if (this.generation !== generation) return;
            this.close();
            if (!(error instanceof CoreRejection)) WindowNotices.shared.postFailure(ToastNotice.unavailable.text);
        } finally {
            if (this.generation === generation) {
                this.opening = false;
                if (!this.prepared) this.qr = null;
            }
        }
    }

    /** Prepares the platform's page-action slot where the answer offers it. */
    private async extensionActions(content: SiteControlsContent): Promise<readonly ExtensionAction[]> {
        if (!this.session.shell || !content.showsExtensions) return [];
        try {
            const answer = await this.session.core.request(PageExtensions({ pageId: content.target.pageId }));
            return answer.actions;
        } catch (error) {
            if (!(error instanceof CoreFailure)) throw error;
            return [];
        }
    }

    // #endregion
}
