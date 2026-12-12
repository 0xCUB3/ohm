import {
    type AddressCompletion,
    type CommandPageFacts,
    type CommitPalettePick,
    type Intent,
    isQueryRefreshedBy,
    type PaletteAcceptMove,
    type PaletteCommandMove,
    type PaletteCommitMove,
    type PaletteCopyMove,
    type PaletteFrame,
    type PaletteKeyChoice,
    PaletteLabel,
    PaletteMatches,
    type PaletteMove,
    type PaletteMovePerformer,
    type PaletteNarrowing,
    type PaletteNativeOpenMove,
    type PaletteNextMove,
    type PaletteOrigin,
    type PaletteProviderChip,
    PaletteProviderFilter,
    type PaletteProviderMove,
    type PaletteRankedGroup,
    type PaletteRankedRow,
    type PaletteRemoteReply,
    type PaletteScope,
    PaletteScopeFilter,
    type PaletteScopeMove,
    type PaletteSettingsMove,
    type PaletteSpaceMove,
    PaletteUnfiltered,
    performPaletteMove,
    type RememberPalettePick,
    type SearchProvider,
    type SettingsDestination,
    type ShortcutCommand,
    type ShortcutModifiers,
} from "@ohm/contracts";
import { CoreRejection } from "@ohm/core-client";

import type { Session } from "../Session";
import { SpaceAccess } from "../spaces/SpaceAccess";
import { CompletionEditing, type CompletionInsertion } from "./CompletionEditing";
import { PaletteSuggestionFetch } from "./PaletteSuggestionFetch";

// #region Types

/** Window services used by the core's palette moves. */
export interface PaletteHost {
    /** The connection owning the palette's origin. */
    readonly session: Session;
    /** The exact projected mask for the modifiers held at this instant. */
    readonly held: ShortcutModifiers;
    /** The live command state of the page this palette speaks for. */
    readonly pageFacts?: CommandPageFacts | null;
    /** Whether the model still has the source its answer speaks for. */
    hasOrigin(model: PaletteInteraction): boolean;
    /** Whether the given model may act now. */
    canAct(model: PaletteInteraction): boolean;
    /** Puts the model away when it is the window overlay. */
    dismissModel(model: PaletteInteraction): void;
    /** Runs a command through the window and reports acceptance. */
    runCommand(command: ShortcutCommand): Promise<boolean>;
    /** Requests the Settings page through the window and reports acceptance. */
    openSettings(destination: SettingsDestination): boolean;
    /** Copies a literal answer through the window clipboard. */
    copy(text: string): void;
    /** Commits once at the pager handoff. */
    showSpace(move: PaletteSpaceMove): Promise<boolean>;
    /** Opens an address where only the window can, such as a Quick Window, and reports acceptance. */
    openNatively(move: PaletteNativeOpenMove): Promise<boolean>;
}

/** A native field that owns the DOM range and keyboard focus. */
export interface PaletteField {
    /** Applies the edit and reports the resulting native state. */
    applyCompletion(insertion: CompletionInsertion): void;
    /** Replaces the value and reports its native selection. */
    replaceText(text: string): void;
}

interface PaletteRank {
    readonly revision: number;
    readonly question: PaletteMatches;
}

interface PaletteKeyPress {
    /** The first rank requested for the edit at keydown. */
    readonly revision: number;
    /** The source's access when the key was pressed. */
    readonly access: PaletteSourceAccess;
    /** The move as pressed, including its original modifiers. */
    readonly perform: (model: PaletteInteraction) => void;
}

interface PaletteSourceAccess {
    /** Whether the source belongs to private browsing. */
    readonly isPrivate: boolean;
    /** Whether the source Space requires unlocking. */
    readonly isLocked: boolean;
}

// #endregion

/** Holds one palette's edit, typed frame and current selection, as BrowserCommandPaletteModel does on the Mac. */
export class PaletteInteraction implements PaletteMovePerformer {
    // #region Variables

    private readonly host: PaletteHost;
    private readonly editor: CompletionEditing;
    private readonly suggestions: PaletteSuggestionFetch;
    private readonly stop: () => void;
    private readonly interactive: boolean;
    private frame = $state.raw<PaletteFrame | null>(null);
    private ranked = $state.raw<readonly PaletteRankedRow[]>([]);
    private edit = $state(0);
    private editRevision = $state(0);
    private shownRevision = $state<number | null>(null);
    private chosen = $state<string | null>(null);
    private enteredProvider = $state.raw<SearchProvider | null>(null);
    private enteredScope = $state.raw<PaletteScope | null>(null);
    private field = $state.raw<PaletteField | null>(null);
    private narrowing: PaletteNarrowing;
    private requested: PaletteMatches | null;
    /** The latest row key waiting for its edit's first rank. */
    private heldKey: PaletteKeyPress | null;
    private rankInFlight: boolean;
    private refreshPending: boolean;
    private pendingRank: PaletteRank | null;
    private closed: boolean;
    private installingEntry: boolean;
    private committing: boolean;
    private revision: number;
    /** What the field held as the palette opened, which Paste and Go is offered beside. */
    private readonly openedWith: string;
    /** The clipboard's text as the palette opened, where Paste and Go offers it. */
    private pasteboard: string | null;

    /** The origin frozen when this palette was created. */
    public readonly origin: PaletteOrigin;

    /** The native editor's most recent committed text. */
    public text = $state("");

    /** Changes only when keyboard movement may need to scroll the list. */
    public keyboardRevision = $state(0);

    /** The frame's ordered groups. */
    public get groups(): readonly PaletteRankedGroup[] {
        return this.frame?.groups ?? [];
    }

    /** Rows in keyboard order. */
    public get rows(): readonly PaletteRankedRow[] {
        return this.ranked;
    }

    /** The highlighted row in the drawn frame. */
    public get selectedId(): string | null {
        return this.chosen;
    }

    /** Whether the drawn frame answers the current edit. */
    public get hasCurrentFrame(): boolean {
        return this.shownRevision === this.editRevision;
    }

    /** The offered chips in their core order. */
    public get chips(): readonly PaletteProviderChip[] {
        if (this.enteredProvider || this.enteredScope) return [];
        return this.frame?.providerChips ?? [];
    }

    /** The provider the field is currently searching. */
    public get provider(): SearchProvider | null {
        return this.enteredProvider;
    }

    /** The scope to which the field is narrowed. */
    public get scope(): PaletteScope | null {
        return this.enteredScope;
    }

    /** The field's current words, retaining the latest narrowing during a request. */
    public fieldText = $state.raw<PaletteFrame["field"]>({
        placeholder: PaletteLabel.placeholder.text,
        leaveSearchTitle: null,
        leaveSearchLabel: null,
    });

    /** Whether the field is empty or still holds what it opened with, so Paste and Go may show. */
    private get offersPasteboard(): boolean {
        return this.text.length === 0 || this.text === this.openedWith;
    }

    /** The completion continued to the present edit. */
    public get completion(): AddressCompletion | null {
        void this.edit;
        return this.editor.completion(this.text);
    }

    /** The Tab glyph that accompanies the drawn frame's provider chips. */
    public get tabWithoutCompletion(): PaletteMove | null {
        return this.frame?.tab.withoutCompletion ?? null;
    }

    /** The frame's choice for the caret and the presently visible completion. */
    public get tab(): PaletteMove | null {
        void this.edit;
        if (!this.hasCurrentFrame || !this.frame) return null;
        if (!this.editor.isAtEnd) return this.frame.tab.awayFromEnd;
        return this.completion ? this.frame.tab.withCompletion : this.frame.tab.withoutCompletion;
    }

    // #endregion

    // #region Constructors

    /** Starts ranking while the host lays out the field. */
    public constructor(host: PaletteHost, origin: PaletteOrigin, text: string, interactive: boolean) {
        this.host = host;
        this.origin = origin;
        this.text = text;
        this.interactive = interactive;
        this.editor = new CompletionEditing();
        this.narrowing = PaletteUnfiltered();
        this.requested = null;
        this.heldKey = null;
        this.rankInFlight = false;
        this.refreshPending = false;
        this.pendingRank = null;
        this.closed = false;
        this.installingEntry = false;
        this.committing = false;
        this.revision = 0;
        this.openedWith = text;
        this.pasteboard = null;
        this.suggestions = new PaletteSuggestionFetch(host.session.shell, host.session.core, this);
        this.stop = host.session.core.state.subscribe((changes) => {
            const key = this.heldKey;
            if (key && !this.keepsKeySource(key)) this.dropKey();
            const asked = this.requested;
            if (asked && changes.some((change) => isQueryRefreshedBy(asked, change))) {
                const belongs = this.revision;
                queueMicrotask(() => {
                    if (!this.isCurrent(belongs) || this.committing || this.pendingRank) return;
                    this.refreshPending = true;
                    this.rankNext();
                });
            }
        });
        this.ask();
    }

    // #endregion

    // #region Actions - Editing

    /** Binds the field that makes and reports DOM edits. */
    public attach(field: PaletteField | null): void {
        this.field = field;
    }

    /** Updates native facts and starts ranking each committed edit once. */
    public update(text: string, start: number, end: number, composing: boolean): void {
        const couldPropose = this.editor.canPropose(this.text);
        this.editor.update(text, start, end, composing);
        this.edit += 1;
        if (composing || this.installingEntry) return;
        if (text !== this.text) {
            this.chosen = this.ranked[0]?.id ?? null;
            this.text = text;
            this.ask();
            return;
        }
        if (couldPropose !== this.editor.canPropose(text)) this.ask();
    }

    /**
     * Takes the clipboard's text as the palette opened, `text`, which the core
     * offers as Paste and Go while the field is empty or still holds what it
     * opened with, as the Mac's palette offers the pasteboard it read.
     */
    public offerPasteboard(text: string | null): void {
        if (this.closed || !text) return;
        this.pasteboard = text;
        if (!this.offersPasteboard) return;
        if (this.heldKey) {
            this.refreshPending = true;
            return;
        }
        this.ask();
    }

    /** Hides the offer for the current edit. */
    public rejectCompletion(): void {
        if (this.closed) return;
        this.editor.reject();
        this.edit += 1;
    }

    /** Accepts the visible completion without waiting for the next frame. */
    public acceptCompletion(): boolean {
        const completion = this.completion;
        if (!completion || !this.field) return false;
        this.editor.reject();
        this.field.applyCompletion(this.editor.insertion(completion));
        this.rejectCompletion();
        return true;
    }

    /** Leaves narrowing and preserves the field's text. */
    public leaveScope(): boolean {
        if (!this.provider && !this.scope) return false;
        this.enteredProvider = null;
        this.enteredScope = null;
        this.fieldText = { placeholder: PaletteLabel.placeholder.text, leaveSearchTitle: null, leaveSearchLabel: null };
        this.replace(PaletteUnfiltered(), this.text);
        return true;
    }

    private replace(narrowing: PaletteNarrowing, text: string): void {
        this.narrowing = narrowing;
        if (text !== this.text) this.chosen = this.ranked[0]?.id ?? null;
        this.text = text;
        this.editor.offer(null);
        this.rejectCompletion();
        this.installingEntry = true;
        this.field?.replaceText(text);
        this.installingEntry = false;
        this.ask();
    }

    // #endregion

    // #region Actions - Lifetime

    /** Whether the answer belongs to the open interaction and its exact edit revision. */
    public isCurrent(revision: number): boolean {
        return !this.closed && this.revision === revision && this.host.hasOrigin(this);
    }

    /** Releases pending work when the palette is discarded. */
    public close(): void {
        this.closed = true;
        this.stop();
        this.dropKey();
        this.pendingRank = null;
        this.refreshPending = false;
        this.shownRevision = null;
        this.revision += 1;
    }

    /** Dismisses the window overlay. The embedded field stays in place. */
    public dismiss(): void {
        this.host.dismissModel(this);
    }

    private canPerform(): boolean {
        return (
            this.interactive && !this.closed && !this.committing && !this.editor.isComposing && this.host.canAct(this)
        );
    }

    /** Reads the palette's source access only while a key is being held. */
    private getSourceAccess(): PaletteSourceAccess | null {
        const { core, workspaceId, windowId } = this.host.session;
        if (core.state.windows.get(windowId)?.workspaceId !== workspaceId) return null;
        const workspace = core.state.workspaces.get(workspaceId);
        const space = workspace?.spaces.get(this.origin.spaceId);
        return workspace && space
            ? { isPrivate: workspace.kind.isPrivate, isLocked: SpaceAccess.shared.isLocked(core, space) }
            : null;
    }

    /** Cancels a waiting key when its tab, Space or access changes. */
    private keepsKeySource(key: PaletteKeyPress): boolean {
        const access = this.getSourceAccess();
        return (
            access?.isPrivate === key.access.isPrivate &&
            access.isLocked === key.access.isLocked &&
            this.host.canAct(this)
        );
    }

    private question(remote: PaletteRemoteReply | null = null): PaletteMatches {
        return PaletteMatches({
            origin: this.origin,
            text: this.text,
            narrowing: this.narrowing,
            allowsCompletion: this.editor.canPropose(this.text),
            pasteboard: this.offersPasteboard ? this.pasteboard : null,
            remote,
            pageFacts: this.host.pageFacts ?? null,
        });
    }

    /** Requests a new edit after a text, completion permission or narrowing change. */
    private ask(): void {
        if (this.closed) return;
        this.refreshPending = false;
        this.dropKey();
        this.queueRank();
        this.editRevision = this.revision;
        this.rankNext();
    }

    private queueRank(): void {
        const question = this.question();
        this.requested = question;
        this.pendingRank = { revision: ++this.revision, question };
    }

    private rankNext(): void {
        if (this.closed || this.rankInFlight) return;
        // History and page updates can refresh the same edit. Give it its first
        // frame before sending the refresh so opening takes only one answer.
        if (!this.pendingRank && this.refreshPending && !this.heldKey) {
            this.refreshPending = false;
            this.queueRank();
        }
        const rank = this.pendingRank;
        if (!rank) return;
        this.pendingRank = null;
        this.rankInFlight = true;
        void this.answer(rank).finally(() => {
            this.rankInFlight = false;
            this.rankNext();
        });
    }

    /** Installs the current rank or clears it when the core refuses the question. */
    private async answer(rank: PaletteRank): Promise<void> {
        const { question, revision } = rank;
        try {
            const frame = await this.host.session.core.query(question);
            if (!this.isCurrent(revision)) return;
            this.install(frame, revision);
            if (frame.suggestionAddress && this.interactive && !this.refreshPending && this.isCurrent(revision)) {
                const effective = this.requested ?? question;
                void this.merge(effective, frame.suggestionAddress, revision);
            }
        } catch (error: unknown) {
            if (!(error instanceof CoreRejection)) throw error;
            if (!this.isCurrent(revision)) return;
            if (this.heldKey?.revision === revision) this.dropKey();
            this.frame = null;
            this.ranked = [];
            this.chosen = null;
            this.shownRevision = null;
            this.editor.offer(null);
            this.edit += 1;
            const providerName = this.enteredProvider?.name;
            const enabled = this.host.session.core.state.search?.enabled;
            if (providerName && enabled && !enabled.some((provider) => provider.name === providerName))
                this.leaveScope();
        }
    }

    private async merge(question: PaletteMatches, address: string, revision: number): Promise<void> {
        try {
            const remote = await this.suggestions.reply(address, revision);
            if (!remote || !this.isCurrent(revision)) return;
            const merged = await this.host.session.core.query({ ...question, remote });
            if (!this.isCurrent(revision)) return;
            const selected = this.chosen;
            this.frame = merged;
            this.ranked = merged.groups.flatMap((group) => group.rows);
            this.chosen = this.ranked.some((row) => row.id === selected) ? selected : null;
        } catch (error: unknown) {
            if (!(error instanceof CoreRejection)) throw error;
        }
    }

    /** Publishes the rank and consumes the key for that edit's first answer. */
    private install(frame: PaletteFrame, revision: number): void {
        const selected = this.hasCurrentFrame ? this.chosen : null;
        this.frame = frame;
        this.ranked = frame.groups.flatMap((group) => group.rows);
        this.chosen = this.ranked.some((row) => row.id === selected) ? selected : (this.ranked[0]?.id ?? null);
        this.shownRevision = this.editRevision;
        this.fieldText = frame.field;
        this.editor.offer(frame.continuation);
        this.edit += 1;
        if (frame.entry && this.interactive) {
            this.installingEntry = true;
            performPaletteMove(frame.entry, this);
            this.installingEntry = false;
            this.requested = this.question();
        }
        const key = this.heldKey;
        if (key?.revision !== revision) return;
        this.dropKey();
        if (this.isCurrent(revision) && this.keepsKeySource(key)) key.perform(this);
    }

    // #endregion

    // #region Actions - Selection

    /** Steps the current frame's rows and scrolls the selected row into view. */
    public step(offset: number, byGroup = false): void {
        const rows = this.rows;
        if (!this.canPerform()) return;
        this.rejectCompletion();
        if (!this.hasCurrentFrame || rows.length === 0) return;
        if (byGroup) {
            const groups = this.groups;
            const index = groups.findIndex((group) => group.rows.some((row) => row.id === this.chosen));
            this.chosen = groups[(index + offset + groups.length) % groups.length]?.rows[0]?.id ?? null;
        } else {
            const index = rows.findIndex((row) => row.id === this.chosen);
            this.chosen = rows[(index + offset + rows.length) % rows.length]?.id ?? null;
        }
        this.keyboardRevision += 1;
    }

    /** Selects only a row object from the current frame. */
    public hover(row: PaletteRankedRow): void {
        if (!this.canPerform()) return;
        this.rejectCompletion();
        if (!this.hasCurrentFrame || !this.rows.includes(row)) return;
        this.chosen = row.id;
    }

    /** Chooses the row's exact modifier mask, or falls back to its primary move. */
    public choice(row: PaletteRankedRow, mask: ShortcutModifiers = this.host.held): PaletteKeyChoice {
        return row.alternates.find((choice) => choice.modifiers === mask) ?? row.primary;
    }

    /** Activates the row only while it belongs to the current frame. */
    public activate(row: PaletteRankedRow, mask?: ShortcutModifiers): void {
        if (!this.rows.includes(row)) return;
        this.perform(this.choice(row, mask).move);
    }

    /** Runs a current frame move. */
    public perform(move: PaletteMove): void {
        if (this.hasCurrentFrame && this.canPerform()) performPaletteMove(move, this);
    }

    /** Queues Tab or runs the current frame's offer. */
    public pressTab(): void {
        this.whenReady((model) => {
            if (model.tab) model.perform(model.tab);
        });
    }

    /** Queues Return using the modifier keys at keydown. */
    public pressReturn(mask: ShortcutModifiers): void {
        this.whenReady((model) => {
            const row = model.rows.find((item) => item.id === model.selectedId) ?? model.rows[0];
            if (row) model.activate(row, mask);
        });
    }

    /** Queues a step if ranking the current text, without changing a previous result. */
    public pressDown(): void {
        this.whenReady((model) => model.step(1));
    }

    /** Forgets the current row when the core provided a forget operation. */
    public forget(): boolean {
        const intent = this.rows.find((row) => row.id === this.chosen)?.forget;
        if (!intent || !this.hasCurrentFrame || !this.canPerform()) return false;
        const current = this.revision;
        void this.commit(intent).then((accepted) => {
            if (accepted && this.isCurrent(current)) this.ask();
        });
        return true;
    }

    /** Holds the latest key until the edit's first answer installs. */
    private whenReady(perform: PaletteKeyPress["perform"]): void {
        if (!this.canPerform()) return;
        if (this.hasCurrentFrame) {
            perform(this);
            return;
        }
        const access = this.getSourceAccess();
        if (access) this.heldKey = { revision: this.editRevision, access, perform };
    }

    /** Releases a held key without performing it. */
    private dropKey(): void {
        this.heldKey = null;
    }

    // #endregion

    // #region Actions - Moves

    /** Accepts the field's current continuation. */
    public paletteAcceptMove(_move: PaletteAcceptMove): void {
        this.acceptCompletion();
    }

    /** Runs the window command and learns only after acceptance. */
    public paletteCommandMove(move: PaletteCommandMove): void {
        void this.runCommand(move);
    }

    private async runCommand(move: PaletteCommandMove): Promise<void> {
        this.committing = true;
        try {
            if (!(await this.host.runCommand(move.command))) return;
            this.dismiss();
            await this.remember(move.remember);
        } finally {
            this.committing = false;
        }
    }

    /** Commits the row through the core and dismisses on acceptance. */
    public paletteCommitMove(move: PaletteCommitMove): void {
        void this.commitAndDismiss(move.commit);
    }

    /** Copies the core's literal answer. */
    public paletteCopyMove(move: PaletteCopyMove): void {
        this.host.copy(move.text);
        this.dismiss();
    }

    /** Opens the address where the window opens it natively, and remembers the pick once it has. */
    public paletteNativeOpenMove(move: PaletteNativeOpenMove): void {
        void this.openNatively(move);
    }

    private async openNatively(move: PaletteNativeOpenMove): Promise<void> {
        this.committing = true;
        try {
            if (!(await this.host.openNatively(move))) return;
            this.dismiss();
            await this.remember(move.remember);
        } finally {
            this.committing = false;
        }
    }

    /** Advances selection within the frame. */
    public paletteNextMove(_move: PaletteNextMove): void {
        this.step(1);
    }

    /** Enters the provider and leaves the text the move carries. */
    public paletteProviderMove(move: PaletteProviderMove): void {
        this.enteredProvider = move.provider;
        this.enteredScope = null;
        this.fieldText = move.field;
        this.narrowFromMove(PaletteProviderFilter({ name: move.provider.name }), move.text);
    }

    /** Enters the scope and leaves the text the move carries. */
    public paletteScopeMove(move: PaletteScopeMove): void {
        this.enteredScope = move.scope;
        this.enteredProvider = null;
        this.fieldText = move.field;
        this.narrowFromMove(PaletteScopeFilter({ scope: move.scope }), move.text);
    }

    /** Opens the named Settings page through its presenter. */
    public paletteSettingsMove(move: PaletteSettingsMove): void {
        if (this.host.openSettings(move.destination)) {
            this.dismiss();
            void this.remember(move.remember);
        }
    }

    /** Slides to a Space and sends the core's commit at handoff. */
    public paletteSpaceMove(move: PaletteSpaceMove): void {
        this.committing = true;
        void this.host
            .showSpace(move)
            .then((accepted) => {
                if (accepted) this.dismiss();
            })
            .finally(() => {
                this.committing = false;
            });
    }

    /** Applies explicit narrowing or a scope or provider entered by the answer itself. */
    private narrowFromMove(narrowing: PaletteNarrowing, text: string): void {
        if (!this.installingEntry) {
            this.replace(narrowing, text);
            return;
        }
        this.dropKey();
        this.narrowing = narrowing;
        this.text = text;
        this.editor.offer(null);
        this.rejectCompletion();
        this.field?.replaceText(text);
    }

    private async commitAndDismiss(intent: CommitPalettePick): Promise<void> {
        if (await this.commit(intent)) this.dismiss();
    }

    private async commit(intent: Intent): Promise<boolean> {
        this.committing = true;
        try {
            await this.host.session.core.send(intent);
            return true;
        } catch (error: unknown) {
            if (!(error instanceof CoreRejection)) throw error;
            return false;
        } finally {
            this.committing = false;
        }
    }

    private async remember(intent: RememberPalettePick | null): Promise<void> {
        if (!intent) return;
        const revision = this.revision;
        const accepted = await this.commit(intent);
        if (accepted && this.isCurrent(revision)) this.ask();
    }

    // #endregion
}
