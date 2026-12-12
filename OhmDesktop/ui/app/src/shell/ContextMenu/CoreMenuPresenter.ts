import {
    type AnswerOfQuery,
    ChooseMenuEntry,
    type CommandContext,
    type InterfaceLayoutDirection,
    type MenuAnswer,
    type MenuChoice,
    type MenuRow,
    type Query,
} from "@ohm/contracts";
import { CoreRejection } from "@ohm/core-client";

import type { Session } from "../../Session";
import { CoreMenuLines } from "./CoreMenuLines";
import type { MenuLayer, MenuPoint } from "./MenuLayer.svelte";
import type { MenuLine } from "./MenuLine";

// #region Types

/** One of the core's questions whose answer is a menu, such as `TabContextMenu`. */
export type MenuQuestion = {
    [Kind in Query["$kind"]]: AnswerOfQuery<Extract<Query, { readonly $kind: Kind }>> extends MenuAnswer
        ? Extract<Query, { readonly $kind: Kind }>
        : never;
}[Query["$kind"]];

/** Whether a captured context may still send a choice. */
export interface MenuChoiceScope {
    readonly isCurrent: boolean;
    didChoose?(choice: MenuChoice): void;
}

/** What a choice is sent with: the window's context as the command runs (`WindowCommandContext`). */
export interface MenuCommandContext {
    current(): CommandContext;
}

// #endregion

/**
 * Presents a menu the core answers, as the Mac's menus present the core's
 * rows: it asks the core the question, shows the rows on the window's menu
 * layer, and when the person chooses a row, sends the core that row's choice
 * in one `ChooseMenuEntry`, with the window's context. What a choice does,
 * whether a refusal is announced and what the sidebar selects afterwards
 * are the core's; work only the window can do comes back to the window's
 * performer by itself.
 */
export class CoreMenuPresenter {
    // #region Variables

    private readonly session: Session;
    private readonly context: MenuCommandContext;
    private readonly lines: CoreMenuLines;

    /** The window's menu layer, which a menu the window builds from what it holds, such as a Settings row's options, opens on. */
    public readonly layer: MenuLayer;

    /** Whether one of the window's menus shows, which keeps a floating sidebar out and the window's keys away. */
    public get showsMenu(): boolean {
        return this.layer.isOpen;
    }

    /** Which way the window reads, which a menu that steps left and right asks with. */
    public get layoutDirection(): InterfaceLayoutDirection {
        return this.context.current().layoutDirection;
    }

    // #endregion

    // #region Constructors

    public constructor(session: Session, context: MenuCommandContext, layer: MenuLayer) {
        this.session = session;
        this.context = context;
        this.layer = layer;
        this.lines = new CoreMenuLines(this);
    }

    // #endregion

    // #region Actions - Presenting

    /**
     * Asks the core `question` and shows its rows at `point`, with the keys
     * starting on row `highlighted`, or on none; answers once the menu has gone.
     */
    public async open(
        point: MenuPoint,
        question: MenuQuestion,
        scope?: MenuChoiceScope,
        highlighted = -1,
    ): Promise<void> {
        if (scope && !scope.isCurrent) return;
        const menu = await this.session.core.query(question);
        if (scope && !scope.isCurrent) return;
        const lines = scope ? new CoreMenuLines(this, scope) : this.lines;
        await this.layer.present(point, lines.of(menu.rows), highlighted);
    }

    /**
     * The lines that show `rows`, which the core answered as part of a menu
     * the window puts together with rows of another's, as a page's context
     * menu holds its engine's; choosing one sends its choice as `open`'s do.
     */
    public linesOf(rows: readonly MenuRow[]): MenuLine[] {
        return this.lines.of(rows);
    }

    /** Shows the menu `question` answers where `event`, a right click, happened, in place of the system's. */
    public openAt(event: MouseEvent, question: MenuQuestion): void {
        event.preventDefault();
        event.stopPropagation();
        const label = event.currentTarget instanceof Element ? this.anchorLabel(event.currentTarget) : undefined;
        void this.open({ clientX: event.clientX, clientY: event.clientY, label }, question);
    }

    /** Shows the menu `question` answers below `anchor`, a button that opens it, `gap` pixels under its edge. */
    public openBelow(anchor: Element, question: MenuQuestion, gap = 0, scope?: MenuChoiceScope): void {
        const bounds = anchor.getBoundingClientRect();
        void this.open(
            { clientX: bounds.left, clientY: bounds.bottom + gap, label: this.anchorLabel(anchor) },
            question,
            scope,
        );
    }

    /**
     * Shows the menu `question` answers below `anchor`, `gap` pixels under its
     * edge, with the keys starting on its first row when `highlightsFirst`, as
     * a menu opened from the keyboard does; answers once the menu has gone.
     */
    public showBelow(
        anchor: Element,
        question: MenuQuestion,
        gap = 0,
        highlightsFirst = false,
        scope?: MenuChoiceScope,
    ): Promise<void> {
        const bounds = anchor.getBoundingClientRect();
        return this.open(
            { clientX: bounds.left, clientY: bounds.bottom + gap, label: this.anchorLabel(anchor) },
            question,
            scope,
            highlightsFirst ? 0 : -1,
        );
    }

    private anchorLabel(anchor: Element): string | undefined {
        return anchor.getAttribute("aria-label") ?? anchor.textContent?.trim() ?? undefined;
    }

    // #endregion

    // #region Actions - Choosing

    /**
     * Sends the core `choice`, a row's, with the window's context. The core
     * announces a refusal the person should hear about, so a refusal that
     * reaches here means the row had nothing to do.
     */
    public choose(choice: MenuChoice): void {
        void this.session.core
            .send(ChooseMenuEntry({ choice, context: this.context.current() }))
            .catch((error: unknown) => {
                if (!(error instanceof CoreRejection)) throw error;
            });
    }

    // #endregion
}
