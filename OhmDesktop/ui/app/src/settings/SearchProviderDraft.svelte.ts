import {
    type BrandColor,
    type BuiltInSearchProvider,
    type CustomSearchProvider,
    type Intent,
    SaveSearchProvider,
    type SearchProvider,
    SearchProviderKind,
    SearchProviderPreview,
    SetSearchShortcuts,
    SettingsLabel,
    SetupLabel,
} from "@ohm/contracts";
import { CoreRejection } from "@ohm/core-client";

import { WindowAppearance } from "../appearance/WindowAppearance.svelte";
import type { Session } from "../Session";
import { FolderColorPalette } from "../shell/pickers/FolderColorPalette";
import { SearchProviderRefusal } from "./SearchProviderRefusal";

// #region Types

/** A draft's fields as it opens. */
interface SearchProviderFields {
    readonly id: string;
    readonly builtIn: BuiltInSearchProvider | null;
    readonly isNew: boolean;
    readonly kind: SearchProviderKind;
    readonly name: string;
    readonly shortcuts: string;
    readonly template: string;
    readonly suggestions: string;
    readonly color: BrandColor;
    readonly choseColor: boolean;
}

// #endregion

/**
 * A search provider as its editor holds it before the core checks it, as the
 * Mac's BrowserSearchProviderDraft and BrowserSearchProviderEditor: a
 * built-in, whose shortcuts alone the person may change, or one the person
 * adds or added, with every field as text, the shortcuts as one line, and
 * whether the person chose its color. The core checks every field when the
 * person saves, and the editor shows what it refused.
 */
export class SearchProviderDraft {
    // #region Static Variables

    /** How the shortcuts field separates shortcuts. */
    private static readonly separator = ",";

    // #endregion

    // #region Variables

    private readonly session: Session;
    private previewRequest = 0;

    /** The provider's identity: its own for one the person added, a fresh one for a new or built-in provider. */
    public readonly id: string;

    /** The built-in being edited, or null for a provider the person adds or added. */
    public readonly builtIn: BuiltInSearchProvider | null;

    /** Whether the person is adding the provider now. */
    public readonly isNew: boolean;

    public kind = $state(SearchProviderKind.engine);
    public name = $state("");
    public shortcuts = $state("");
    public template = $state("");
    public suggestions = $state("");
    public color = $state.raw<BrandColor>(FolderColorPalette.folderDefault);
    public choseColor = $state(false);

    /** What the core refused the last save for, or null. */
    public errorMessage = $state<string | null>(null);
    public isSaving = $state(false);

    /** The provider the person adds or added as the device would search with it, as the core answers it. */
    public preview = $state.raw<SearchProvider | null>(null);

    /** The editor's title: the built-in's name, or whether a provider is added or edited. */
    public get title(): string {
        if (this.builtIn) return this.builtIn.title;
        return this.isNew ? SettingsLabel.addProvider.text : SettingsLabel.editProvider.text;
    }

    /** The shortcuts as the person typed them, one by one. */
    public get shortcutList(): readonly string[] {
        return this.shortcuts
            .split(SearchProviderDraft.separator)
            .map((shortcut) => shortcut.trim())
            .filter((shortcut) => shortcut.length > 0);
    }

    /** Whether a built-in's shortcuts are the ones it ships with. */
    public get usesBuiltInShortcuts(): boolean {
        const builtIn = this.builtIn;
        if (!builtIn) return false;
        const list = this.shortcutList;
        return (
            list.length === builtIn.shortcuts.length && list.every((shortcut, at) => shortcut === builtIn.shortcuts[at])
        );
    }

    /** The built-in's shortcuts, as the field's placeholder shows them. */
    public get builtInShortcuts(): string {
        return this.builtIn?.shortcuts.join(`${SearchProviderDraft.separator} `) ?? "";
    }

    /** The color as the color well's hex value. */
    public get colorHex(): string {
        return WindowAppearance.hexColor(this.color);
    }

    /** The provider the person adds or added, as the core would check it. */
    public get custom(): CustomSearchProvider {
        return {
            id: this.id,
            name: this.name,
            searchUrlTemplate: this.template,
            suggestionUrlTemplate: this.suggestions.length === 0 ? null : this.suggestions,
            kind: this.kind,
            shortcuts: this.shortcutList,
            color: this.choseColor ? this.color : null,
        };
    }

    // #endregion

    // #region Constructors

    private constructor(session: Session, fields: SearchProviderFields) {
        this.session = session;
        this.id = fields.id;
        this.builtIn = fields.builtIn;
        this.isNew = fields.isNew;
        this.kind = fields.kind;
        this.name = fields.name;
        this.shortcuts = fields.shortcuts;
        this.template = fields.template;
        this.suggestions = fields.suggestions;
        this.color = fields.color;
        this.choseColor = fields.choseColor;
        this.refreshPreview();
    }

    // #endregion

    // #region Actions - Opening

    /** A new provider with nothing filled in. */
    public static adding(session: Session): SearchProviderDraft {
        return new SearchProviderDraft(session, {
            id: crypto.randomUUID(),
            builtIn: null,
            isNew: true,
            kind: SearchProviderKind.engine,
            name: "",
            shortcuts: "",
            template: "",
            suggestions: "",
            color: FolderColorPalette.folderDefault,
            choseColor: false,
        });
    }

    /** `provider` as its editor opens it, with what the person typed for one they added. */
    public static editing(session: Session, provider: SearchProvider): SearchProviderDraft {
        const joined = (shortcuts: readonly string[]): string => shortcuts.join(`${SearchProviderDraft.separator} `);
        const custom = session.state.search?.catalog.custom.find((candidate) => candidate.id === provider.customId);
        if (custom)
            return new SearchProviderDraft(session, {
                id: custom.id,
                builtIn: null,
                isNew: false,
                kind: custom.kind,
                name: custom.name,
                shortcuts: joined(custom.shortcuts),
                template: custom.searchUrlTemplate,
                suggestions: custom.suggestionUrlTemplate ?? "",
                color: custom.color ?? provider.color,
                choseColor: custom.color !== null,
            });
        return new SearchProviderDraft(session, {
            id: crypto.randomUUID(),
            builtIn: provider.builtIn,
            isNew: false,
            kind: provider.kind,
            name: provider.title,
            shortcuts: joined(provider.shortcuts),
            template: provider.searchTemplate,
            suggestions: provider.suggestionTemplate ?? "",
            color: provider.color,
            choseColor: true,
        });
    }

    // #endregion

    // #region Actions - Editing

    /** Takes what the person typed in one of the provider's fields, which the preview follows. */
    public edited(): void {
        this.refreshPreview();
    }

    /** Takes the kind the person chose for the provider. */
    public chooseKind(kind: SearchProviderKind): void {
        this.kind = kind;
        this.refreshPreview();
    }

    /** Takes the color the person picked in the well, `hex` as `#rrggbb`. */
    public pickColor(hex: string): void {
        const color = WindowAppearance.parseHexColor(hex);
        if (!color) return;
        this.color = color;
        this.choseColor = true;
        this.refreshPreview();
    }

    /** Gives a built-in back the shortcuts it ships with. */
    public useBuiltInShortcuts(): void {
        this.shortcuts = this.builtInShortcuts;
    }

    /** Asks the core how the device would search with the provider as typed, for the editor to show. */
    private refreshPreview(): void {
        if (this.builtIn) return;
        const request = ++this.previewRequest;
        void this.session.core
            .query(SearchProviderPreview({ provider: this.custom }))
            .then((preview) => {
                if (request === this.previewRequest) this.preview = preview;
            })
            .catch(() => {
                if (request === this.previewRequest) this.preview = null;
            });
    }

    // #endregion

    // #region Actions - Saving

    /** Sends the provider to the core, answering whether it kept it; a refusal shows in the editor. */
    public async save(): Promise<boolean> {
        if (this.isSaving) return false;
        this.isSaving = true;
        try {
            await this.session.core.send(this.saving());
            this.errorMessage = null;
            return true;
        } catch (error: unknown) {
            this.errorMessage =
                error instanceof CoreRejection
                    ? SearchProviderRefusal.shared.message(error.rejection)
                    : SetupLabel.unexplained.text;
            return false;
        } finally {
            this.isSaving = false;
        }
    }

    /** Keeps the editor open if Escape arrives while the core is saving it. */
    public cancel(event: Event): void {
        if (this.isSaving) event.preventDefault();
    }

    private saving(): Intent {
        const builtIn = this.builtIn;
        if (!builtIn) return SaveSearchProvider({ provider: this.custom });
        return SetSearchShortcuts({
            provider: builtIn,
            shortcuts: this.usesBuiltInShortcuts ? null : this.shortcutList,
        });
    }

    // #endregion
}
