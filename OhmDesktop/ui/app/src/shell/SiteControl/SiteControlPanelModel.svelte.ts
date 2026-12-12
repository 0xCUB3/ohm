import { tick, untrack } from "svelte";

import {
    DesignLayout,
    type PageState,
    type SiteControlActionReading,
    SiteControlLabel,
    type SiteControlPageLink,
    type SiteControls,
    type SiteControlsContent,
    SiteControlSlotMenu,
    type SiteControlSpaceMenu,
    type SiteControlsPermissionMenu,
    type SiteControlTarget,
    type SpaceState,
    type TabState,
} from "@ohm/contracts";
import { motion } from "@ohm/design";

import type { PresenceOptions } from "../../animation/MotionTypes";
import { Timed } from "../../animation/Timed";
import { CoreAnswer } from "../../core/CoreAnswer.svelte";
import { SpecialKey } from "../../core/SpecialKey";
import type { Session } from "../../Session";
import type { PagePopupNotice } from "../BlockedPopups";
import type { CoreMenuPresenter } from "../ContextMenu/CoreMenuPresenter";
import { PopoverEdge } from "../pickers/PopoverEdge";
import { PopoverModel } from "../pickers/PopoverModel.svelte";
import type { PopoverArrow } from "../pickers/PopoverSide";
import type { WaitingPermission } from "../prompts/WaitingPermission";
import type { ReaderModeControl } from "../ReaderMode/ReaderModeControl";
import { SurfaceFocus } from "../SurfaceFocus";
import { AcceptedSiteAction } from "./AcceptedSiteAction";
import { SiteControlActionStrip } from "./SiteControlActionStrip.svelte";
import { SiteControlPageView } from "./SiteControlPageView";
import { SiteControlPanelActions } from "./SiteControlPanelActions";
import type { SiteControlsPopover } from "./SiteControlsPopover.svelte";

// #region Types

/** The window and the site its address field is presenting. */
export interface SiteControlPanelSource {
    readonly session: Session;
    readonly menus: CoreMenuPresenter;
    readonly space: SpaceState;
    readonly page: PageState;
    readonly tab: TabState | undefined;
    readonly reader: ReaderModeControl | null;
    readonly notice: PagePopupNotice | null;
    readonly popover: SiteControlsPopover;
}

// #endregion

/** Presents the prepared document's controls, aligned and focused under the address field. */
export class SiteControlPanelModel {
    // #region Variables

    /** The live inputs for this presentation. */
    private readonly source: SiteControlPanelSource;

    /** The prepared answer and its subsequent core refreshes. */
    private readonly answer: CoreAnswer<SiteControls>;

    /** The actions performed when someone uses the prepared controls. */
    public readonly actions: SiteControlPanelActions;
    public readonly strip: SiteControlActionStrip;

    /** The panel used to align its arrow and receive focus. */
    public element = $state<HTMLDivElement>();

    public readonly preferredWidth = DesignLayout.siteControlsWidth.points;

    /** The arrow on the panel's measured attachment edge. */
    public arrow = $state.raw<PopoverArrow | null>(null);

    /** The panel's left edge in its address area's coordinates. */
    public leftOffset = $state<string>();

    /** The panel's top edge in its address area's coordinates. */
    public topOffset = $state<string>();

    public rootHeight = $state(0);
    public page = $state.raw<SiteControlPageView | null>(null);
    private invoker = $state<string | null>(null);
    public editing = $state(false);

    public get pageLink(): SiteControlPageLink | null {
        const nav = this.content?.navigation;
        const page = this.page;
        if (!nav || !page) return null;
        return (
            [nav.connection, nav.extensions, nav.blocking?.link, ...nav.rootPages].find(
                (link) => link?.title === page.label,
            ) ?? null
        );
    }

    public get editLabel(): string {
        return (this.editing ? SiteControlLabel.done : SiteControlLabel.editTopActions).text;
    }

    public get editSymbol(): string {
        return this.editing ? "checkmark" : "pencil";
    }

    public get connectionName(): string {
        const content = this.content;
        if (!content) return "";
        return content.host ? `${content.connection.title}, ${content.host}` : content.connection.title;
    }

    public get extensionPageKey(): string {
        const { page } = this.source;
        return `${this.content?.target.documents}|${page.live.url ?? ""}|${page.live.title}`;
    }

    private readonly showsQr = $derived.by(() => !!this.source.popover.qrLink);

    public get showsSubpage(): boolean {
        return !!this.pageLink || this.showsQr;
    }

    public get pageHeight(): string | undefined {
        return this.showsSubpage && this.rootHeight ? `${this.rootHeight}px` : undefined;
    }

    public get presence(): PresenceOptions {
        return PopoverModel.presence;
    }

    public get rootPresence(): PresenceOptions {
        return this.pagePresence(-1);
    }

    public get subpagePresence(): PresenceOptions {
        return this.pagePresence(1);
    }

    /** The prepared content, while it still describes the published document. */
    public readonly content = $derived.by<SiteControlsContent | null>(() => {
        if (this.answer.refusal) return null;
        const content = this.answer.current;
        return content && this.source.popover.canShow(content) ? content : null;
    });

    /** The most urgent waiting item appears just under the header, as in SiteControlsWaitingItem. */
    public readonly waiting = $derived.by<WaitingPermission | null>(() => this.source.popover.waiting);

    /** A page's blocked-pop-up notice is shown when no request is waiting. */
    public readonly shownNotice = $derived.by<PagePopupNotice | null>(() => (this.waiting ? null : this.source.notice));

    /** Whether the shell offers the prepared extension actions. */
    public get showsExtensions(): boolean {
        return Boolean(this.source.session.shell && this.content?.showsExtensions);
    }

    // #endregion

    // #region Constructors

    /** Holds the popover's first answer and binds the panel's DOM effects to its lifetime. */
    public constructor(source: SiteControlPanelSource) {
        this.source = source;
        const { session, popover } = source;
        this.answer = new CoreAnswer(session, () => popover.question(), popover.prepared);
        this.actions = new SiteControlPanelActions(session, popover);
        this.strip = new SiteControlActionStrip(session, this);
        $effect(() => this.align());
        $effect(() => this.listen());
        $effect(() => () => this.strip.cancel());
        $effect(() => {
            if (this.showsQr) void this.focus(".subpage [data-site-back]");
        });
        $effect(() => {
            if (popover.waiting?.promptId) untrack(() => this.showWaitingRequest());
        });
    }

    // #endregion

    // #region Actions - Presentation

    public pageTitle(link: SiteControlPageLink): string {
        return this.editing ? SiteControlLabel.editActions.text : link.title.text;
    }

    public manageExtensions(expanded: boolean): void {
        if (expanded) {
            this.actions.manage();
            return;
        }
        const link = this.content?.navigation.extensions;
        if (link) this.open(link);
    }

    /** Opens a page on the navigation spring, remembering the root control for Back. */
    public open(link: SiteControlPageLink, editing = false): void {
        const page = SiteControlPageView.of(link.title);
        if (!page) return;
        this.strip.cancel();
        this.strip.select(0);
        this.invoker = editing ? SiteControlLabel.editActions.name : link.title.name;
        this.editing = editing;
        this.page = page;
        void this.focus(editing ? "[data-site-slot]" : "[data-site-back]");
    }

    public activateSlot(
        event: MouseEvent,
        index: number,
        item: SiteControlActionReading | null,
        target: SiteControlTarget,
    ): void {
        if (!this.strip.activates(event)) return;
        if (this.editing) {
            if (index <= (this.content?.actions.length ?? 0)) this.strip.select(index);
            return;
        }
        if (item) this.actions.press(item, target);
    }

    /** Shows the tile menu, whose replacement and movement choices run in the core. */
    public openSlotMenu(
        event: MouseEvent & { currentTarget: HTMLButtonElement },
        slot: number,
        item: SiteControlActionReading,
        target: SiteControlTarget,
    ): void {
        event.preventDefault();
        const scope = new AcceptedSiteAction(this.source.session.core, target);
        const anchor = event.currentTarget;
        this.source.menus
            .showBelow(anchor, SiteControlSlotMenu({ target, slot, expected: item.action }), 0, true, {
                get isCurrent() {
                    return scope.isCurrent;
                },
                didChoose: (choice) => {
                    if (!("edit" in choice) || !choice.edit.opensEditor) return;
                    this.editActions();
                    this.strip.select(slot);
                },
            })
            .catch(() => undefined);
    }

    /** Done returns to the list without discarding any saved choices. */
    public toggleEditing(): void {
        if (this.editing) {
            this.strip.cancel();
            this.strip.select(0);
            this.editing = false;
            return;
        }
        this.editActions();
    }

    /** The editor opens from the root or from More Actions. */
    public editActions(): void {
        const link = this.content?.navigation.actionList.link;
        if (link && this.page?.canEdit) {
            this.editing = true;
            void this.focus("[data-site-slot]");
            return;
        }
        if (link) this.open(link, true);
    }

    /** Goes back to the previous page, restoring its invoking control. */
    public back(): void {
        this.strip.cancel();
        if (this.source.popover.qrLink) {
            this.source.popover.showControls();
            void this.focus("[data-site-slot]");
            return;
        }
        this.page = null;
        this.editing = false;
        void this.focus(this.invoker ? `[data-site-page="${this.invoker}"]` : "", true);
    }

    /** Shows the core's Space destinations beneath the header chip. */
    public openSpaceMenu(anchor: HTMLElement, question: SiteControlSpaceMenu): void {
        const scope = new AcceptedSiteAction(this.source.session.core, question.target);
        const { popover } = this.source;
        void this.source.menus.showBelow(anchor, question, 0, true, {
            get isCurrent() {
                return scope.isCurrent;
            },
            didChoose: () => popover.close(),
        });
    }

    /** A new permission request returns to the root where the person can answer it. */
    private showWaitingRequest(): void {
        if (!this.showsSubpage) return;
        this.strip.cancel();
        this.source.popover.showControls();
        this.page = null;
        this.editing = false;
        void this.focus("");
    }

    private async focus(selector: string, reveal = false): Promise<void> {
        await tick();
        const element = this.element;
        if (!element) return;
        const target = selector
            ? [...element.querySelectorAll<HTMLElement>(selector)].find((candidate) => !candidate.closest("[inert]"))
            : null;
        (target ?? element).focus({ preventScroll: !target || !reveal });
    }

    /** Opens the prepared row's menu for as long as that document can receive the choice. */
    public openPermissionMenu(anchor: HTMLElement, menu: SiteControlsPermissionMenu): void {
        const scope = new AcceptedSiteAction(this.source.session.core, menu.target);
        this.source.menus.openBelow(anchor, menu, 0, scope);
    }

    /** Slides the root and subpage past each other at the width of the current panel. */
    private pagePresence(direction: number): PresenceOptions {
        return {
            pose: {
                opacity: 0,
                x: Timed.reducesMotion() ? 0 : direction * (this.element?.offsetWidth ?? this.preferredWidth),
            },
            timing: motion.navigation,
        };
    }

    /** Positions the flyout while its address area is mounted and sized. */
    private align(): (() => void) | undefined {
        const element = this.element;
        const area = element?.offsetParent;
        const trigger = area?.querySelector(".site-control-trigger");
        if (!element || !area || !trigger) return;
        const place = (): void => this.place(element, area, trigger);
        place();
        const observer = new ResizeObserver(place);
        observer.observe(area);
        observer.observe(element);
        window.addEventListener("resize", place);
        return () => {
            observer.disconnect();
            window.removeEventListener("resize", place);
        };
    }

    /** Uses the popover's top attachment first and picks another edge when it would clip. */
    private place(element: HTMLElement, area: Element, trigger: Element): void {
        const areaBounds = area.getBoundingClientRect();
        const { top, left, side, along } = PopoverEdge.bottom.place(trigger.getBoundingClientRect(), element);
        this.leftOffset = `${left - areaBounds.left}px`;
        this.topOffset = `${top - areaBounds.top}px`;
        this.arrow = side && along !== undefined ? side.arrow(along, element.offsetWidth) : null;
    }

    /** Routes outside presses and Escape to the popover while it is mounted. */
    private listen(): () => void {
        const { popover, menus } = this.source;
        const away = (event: PointerEvent): void => {
            if (this.element && !this.element.inert) popover.clickAway(event, menus.showsMenu);
        };
        const escape = (event: KeyboardEvent): void => {
            const panel = this.element;
            if (!panel || panel.inert || !SurfaceFocus.isFront(panel) || event.defaultPrevented) return;
            if (!menus.showsMenu && this.strip.cancelFromKey(event)) return;
            if (this.showsSubpage && !menus.showsMenu && SpecialKey.escape.matches(event) && !event.repeat) {
                event.preventDefault();
                this.back();
                return;
            }
            popover.keyDown(event, menus.showsMenu);
        };
        window.addEventListener("pointerdown", away, true);
        window.addEventListener("keydown", escape);
        return () => {
            window.removeEventListener("pointerdown", away, true);
            window.removeEventListener("keydown", escape);
        };
    }

    // #endregion
}
