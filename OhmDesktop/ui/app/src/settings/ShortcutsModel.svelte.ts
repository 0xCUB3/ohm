import {
    CheckShortcutAssignment,
    type KeyCombination,
    ResetShortcuts,
    SettingsConfirmedCommit,
    SettingsLabel,
    type ShortcutAssignmentAccepted,
    type ShortcutAssignmentRejected,
    type ShortcutAssignmentVisitor,
    type ShortcutBinding,
    type ShortcutCommand,
    ShortcutRowMenu,
    type ShortcutsChanged,
    ShortcutSection,
    TextFormat,
    UnassignShortcut,
    visitShortcutAssignment,
} from "@ohm/contracts";
import { CoreRejection } from "@ohm/core-client";

import { KeyboardKey } from "../core/KeyboardKey";
import { KeyCapture } from "../core/KeyCapture.svelte";
import { ShortcutKeys } from "../core/ShortcutKeys";
import type { Session } from "../Session";
import type { CoreMenuPresenter } from "../shell/ContextMenu/CoreMenuPresenter";
import type { SettingsCommits } from "./SettingsCommits";

// #region Types

/** One section of keyboard commands currently shown under Shortcuts. */
export interface ShortcutSectionGroup {
    readonly section: ShortcutSection;
    readonly bindings: readonly ShortcutBinding[];
}

// #endregion

/**
 * The keyboard shortcuts editor: search, Reset All, grouped key recorders and
 * row actions menus, as the Mac's BrowserShortcutSettingsView presents them
 * (`SettingsSurface.shortcuts`).
 */
export class ShortcutsModel implements ShortcutAssignmentVisitor<void> {
    // #region Static Variables

    /** Timing for the validation warning fade, matching Motion's gentle ease. */
    public static readonly warningFade = { duration: 0.3, ease: [0.25, 0.1, 0.35, 1] } as const;
    private static readonly emptyGlyph = "—";
    private static readonly textFormat = TextFormat.shared;

    // #endregion

    // #region Variables

    private readonly session: Session;
    private readonly menus: CoreMenuPresenter;
    private readonly commits: SettingsCommits;
    private recordingCommand = $state.raw<ShortcutCommand | null>(null);
    private releaseCapture: (() => void) | null = null;

    /** Placeholder and accessibility label for the search field. */
    public readonly searchPlaceholder = SettingsLabel.searchShortcuts.text;

    /** Title of the Reset All button. */
    public readonly resetAllTitle = SettingsLabel.resetAllEllipsis.text;

    /** Badge shown beside a customized shortcut recorder. */
    public readonly customBadge = SettingsLabel.customShortcut.text;

    /** Guidance footnote shown beneath all shortcut sections. */
    public readonly guidance = SettingsLabel.shortcutGuidance.text;

    /** Tooltip for each shortcut recorder button. */
    public readonly recorderHelp = SettingsLabel.shortcutRecorderHelp.text;

    /** Tooltip for each shortcut row's actions menu button. */
    public readonly actionsHelp = SettingsLabel.shortcutActions.text;

    /** Current search filter text. */
    public search = $state("");

    /** Validation warning shown beneath the controls, or null when clear. */
    public warning = $state<string | null>(null);

    /** Whether any shortcut has been customized, enabling Reset All. */
    public get canResetAll(): boolean {
        return Boolean(this.shortcuts?.isCustomized);
    }

    /** Command groups matching the current search filter, in catalog section order. */
    public get groups(): readonly ShortcutSectionGroup[] {
        const bindings = this.filteredBindings;
        const result: ShortcutSectionGroup[] = [];
        for (const section of ShortcutSection.all) {
            const rows = bindings.filter((binding) => binding.command.section === section);
            if (rows.length > 0) result.push({ section, bindings: rows });
        }
        return result;
    }

    /** Empty-search notice when no command matches `search`, else null. */
    public get emptyNotice(): string | null {
        if (this.groups.length > 0) return null;
        return ShortcutsModel.textFormat.format(SettingsLabel.noResultsForQuery.text, [this.search]);
    }

    private get shortcuts(): ShortcutsChanged | null {
        return this.session.state.shortcuts;
    }

    private get filteredBindings(): readonly ShortcutBinding[] {
        const bindings = this.shortcuts?.bindings ?? [];
        const query = this.search.trim().toLowerCase();
        if (!query) return bindings;
        return bindings.filter(
            (binding) =>
                binding.command.title.toLowerCase().includes(query) ||
                (binding.command.searchTerms ?? "").toLowerCase().includes(query) ||
                Boolean(binding.keys && new ShortcutKeys(binding.keys).text.toLowerCase().includes(query)),
        );
    }

    // #endregion

    // #region Constructors

    /** Creates the shortcuts editor model for `session`, opening row menus on `menus` and committing via `commits`. */
    public constructor(session: Session, menus: CoreMenuPresenter, commits: SettingsCommits) {
        this.session = session;
        this.menus = menus;
        this.commits = commits;
        $effect(() => () => this.endCapture());
    }

    // #endregion

    // #region Actions - Reading

    /** Whether `command`'s recorder is currently armed for a new key chord. */
    public isRecording(command: ShortcutCommand): boolean {
        return this.recordingCommand === command;
    }

    /** Text shown inside `binding`'s recorder button. */
    public recorderText(binding: ShortcutBinding): string {
        if (this.isRecording(binding.command)) return SettingsLabel.typeShortcut.text;
        return binding.keys ? new ShortcutKeys(binding.keys).text : ShortcutsModel.emptyGlyph;
    }

    /** Accessibility label for `command`'s recorder button. */
    public recorderLabel(command: ShortcutCommand): string {
        return ShortcutsModel.textFormat.format(SettingsLabel.shortcutForCommand.text, [command.title]);
    }

    /** Accessibility label for `command`'s actions menu button. */
    public actionsLabel(command: ShortcutCommand): string {
        return ShortcutsModel.textFormat.format(SettingsLabel.shortcutActionsForCommand.text, [command.title]);
    }

    // #endregion

    // #region Actions - Editing

    /** Updates the search query. */
    public setSearch(value: string): void {
        this.search = value;
    }

    /** Arms or disarms `command`'s recorder, capturing window keys while armed. */
    public toggleRecord(command: ShortcutCommand, button: HTMLButtonElement): void {
        this.warning = null;
        if (this.recordingCommand === command) {
            this.endCapture();
            return;
        }
        this.endCapture();
        this.recordingCommand = command;
        button.focus();
        this.releaseCapture = KeyCapture.shared.begin();
    }

    /** Disarms `command`'s recorder when focus leaves it. */
    public stopRecording(command: ShortcutCommand): void {
        if (this.recordingCommand !== command) return;
        this.endCapture();
    }

    /** Handles a key press while `command`'s recorder is armed. */
    public onRecorderKeyDown(command: ShortcutCommand, event: KeyboardEvent): void {
        if (this.recordingCommand !== command) return;
        event.preventDefault();
        event.stopPropagation();
        const plain = !event.ctrlKey && !event.altKey && !event.shiftKey && !event.metaKey;
        if (plain && KeyboardKey.escape.matches(event)) {
            this.endCapture();
            return;
        }
        if (plain && (KeyboardKey.backspace.matches(event) || KeyboardKey.delete.matches(event))) {
            this.endCapture();
            this.clear(command);
            return;
        }
        const keys = ShortcutKeys.pressed(event);
        if (!keys) return;
        this.endCapture();
        void this.assign(command, keys);
    }

    /** Asks for confirmation before resetting every Ohm shortcut to its default. */
    public requestResetAll(): void {
        this.commits.commit(
            SettingsConfirmedCommit({
                title: SettingsLabel.resetAllShortcutsQuestion.text,
                message: SettingsLabel.resetAllShortcutsMessage.text,
                confirmTitle: SettingsLabel.resetOhmShortcuts.text,
                isDestructive: true,
                intent: ResetShortcuts(),
            }),
        );
    }

    /** Opens `command`'s shortcut context menu at the pointer location. */
    public openContextMenu(command: ShortcutCommand, event: MouseEvent): void {
        this.menus.openAt(event, ShortcutRowMenu({ command }));
    }

    /** Opens `command`'s shortcut actions menu anchored below `target`. */
    public openActionsMenu(command: ShortcutCommand, target: HTMLElement): void {
        this.menus.openBelow(target, ShortcutRowMenu({ command }));
    }

    public shortcutAssignmentAccepted(accepted: ShortcutAssignmentAccepted): void {
        this.warning = null;
        this.commits.commit(accepted.commit);
    }

    public shortcutAssignmentRejected(rejected: ShortcutAssignmentRejected): void {
        this.warning = rejected.message;
    }

    private async assign(command: ShortcutCommand, keys: KeyCombination): Promise<void> {
        const result = await this.session.core.query(
            CheckShortcutAssignment({ command, keys, keysTitle: new ShortcutKeys(keys).text }),
        );
        visitShortcutAssignment(result, this);
    }

    private clear(command: ShortcutCommand): void {
        void this.session.core.send(UnassignShortcut({ command })).catch((error: unknown) => {
            if (!(error instanceof CoreRejection)) throw error;
        });
    }

    private endCapture(): void {
        this.recordingCommand = null;
        this.releaseCapture?.();
        this.releaseCapture = null;
    }

    // #endregion
}
